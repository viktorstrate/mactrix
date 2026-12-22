import Foundation
import MatrixRustSDK
import OSLog

public enum ThreadListFilter: Hashable, Sendable, CaseIterable {
  case all
  case unread
}

/// How many of a room's threads have unread replies.
public struct UnreadThreadCount: Equatable, Sendable {
  public let count: Int
  /// Whether threads that aren't loaded could be unread too.
  public let isMinimum: Bool

  public init(count: Int, isMinimum: Bool) {
    self.count = count
    self.isMinimum = isMinimum
  }
}

/// The threads of a room by latest activity, and which of them have unread replies by others.
///
/// Read state comes from the user's read receipts, which the server syncs and the SDK stores, so it
/// survives restarts and follows other devices.
///
/// The SDK's `ThreadListService` updates threads it has loaded, but never adds new ones, and it
/// takes older replies loaded later for the latest ones. So this only uses it to load pages, and
/// asks for the newest page again whenever something happens in the room.
///
/// It also doesn't let the latest reply of a loaded thread be newer than the root, so the reply's
/// `timestamp` is the root's. This replaces it with the time from the reply itself, until the SDK
/// does: https://github.com/matrix-org/matrix-rust-sdk/issues/7200 (point 5).
///
/// The room timeline also shows roots of threads that are older than the loaded pages. Their latest
/// reply comes from the timeline, see `show(_:)`, and their read state from the same receipts.
@MainActor @Observable
public final class LiveThreadList {
  /// How far a receipt says the user has read.
  private struct ReadPosition {
    let eventId: String
    let timestamp: Timestamp
  }

  /// The latest reply of a thread, as far as it matters for the read state.
  private struct Reply: Equatable {
    let eventId: String
    let isOwn: Bool
  }

  /// The read state of a thread in the timeline. Only matters while it isn't in `threads`.
  private struct ShownThread {
    let latest: Reply
    let positions: [ReadPosition]
  }

  public private(set) var threads: [ThreadListItem] = []
  public private(set) var hasLoaded = false
  public private(set) var isLoading = false
  /// Whether the server has older threads.
  public private(set) var hasMore = false
  public private(set) var errorMessage: String?

  /// Receipts for single threads, by thread root.
  private var threadPositions: [String: [ReadPosition]] = [:]
  /// Receipts that cover the whole room.
  private var roomPositions: [ReadPosition] = []
  /// Receipts sent by this app, until sync returns them.
  private var sentPositions: [String: ReadPosition] = [:]
  /// Threads in the timeline whose read state was loaded, by thread root.
  private var shownThreads: [String: ShownThread] = [:]

  @ObservationIgnored private let room: MatrixRustSDK.Room
  @ObservationIgnored private let refreshDelay: Duration
  @ObservationIgnored private let refreshInterval: Duration
  /// Loads the pages after the ones in `threads`.
  @ObservationIgnored private var pager: ThreadListService?
  /// How many pages `threads` took to load.
  @ObservationIgnored private var pageCount = 0
  /// Whether a refresh was requested while something else was loading.
  @ObservationIgnored private var needsRefresh = false
  /// When events were really sent. Lacks events that couldn't be loaded.
  @ObservationIgnored private var eventTimestamps: [String: Timestamp] = [:]
  /// The latest replies of all threads in the visible part of the timeline, by thread root.
  @ObservationIgnored private var shownReplies: [String: Reply] = [:]
  /// Identifies the newest load of `shownThreads`, so an older one can't replace its result.
  @ObservationIgnored private var shownLoadID = 0
  @ObservationIgnored private var shownLoad: Task<Void, Never>?
  @ObservationIgnored private var observerCount = 0
  @ObservationIgnored private var observation: Task<Void, Never>?

  /// - Parameters:
  ///   - refreshDelay: How long to collect changes before loading anything for them.
  ///   - refreshInterval: How long to wait after a change in the room before handling the next one.
  ///     Every message and receipt in a busy room is a change, and each one asks the server.
  init(
    room: MatrixRustSDK.Room, refreshDelay: Duration = .milliseconds(500),
    refreshInterval: Duration = .seconds(5)
  ) {
    self.room = room
    self.refreshDelay = refreshDelay
    self.refreshInterval = refreshInterval
  }

  public func threads(matching filter: ThreadListFilter) -> [ThreadListItem] {
    switch filter {
    case .all: threads
    case .unread: threads.filter(isUnread)
    }
  }

  /// Whether the latest reply is by someone else and not covered by a receipt of the user.
  public func isUnread(_ thread: ThreadListItem) -> Bool {
    guard let latest = thread.latestEvent else { return false }
    let root = thread.rootEvent.eventId
    return isUnread(
      Reply(eventId: latest.eventId, isOwn: latest.isOwn), in: root,
      positions: roomPositions + threadPositions[root, default: []])
  }

  /// How many of the loaded threads are unread, or `nil` before any are loaded.
  ///
  /// Leaves out older threads that are only visible in the timeline. The count would change while
  /// scrolling, and the list doesn't show them.
  public var unreadCount: UnreadThreadCount? {
    guard hasLoaded else { return nil }
    return UnreadThreadCount(count: threads.count(where: isUnread), isMinimum: hasMore)
  }

  /// The roots of all unread threads that are in the list or visible in the timeline.
  public var unreadThreadIds: Set<String> {
    var unread = Set(threads.filter(isUnread).map(\.rootEvent.eventId))
    // The list asks the server for the latest reply, so it knows better than the timeline.
    let listed = Set(threads.map(\.rootEvent.eventId))
    for (root, thread) in shownThreads where !listed.contains(root) {
      if isUnread(thread.latest, in: root, positions: thread.positions) { unread.insert(root) }
    }
    return unread
  }

  private func isUnread(_ latest: Reply, in root: String, positions: [ReadPosition]) -> Bool {
    guard !latest.isOwn else { return false }
    var positions = positions
    if let sent = sentPositions[root] { positions.append(sent) }
    if positions.contains(where: { $0.eventId == latest.eventId }) { return false }
    // Receipts can also be on later events than the latest reply, such as edits and reactions.
    // Without the time of the reply that is unknown, and an unread reply must not go unnoticed.
    guard let sent = eventTimestamps[latest.eventId] else { return true }
    return !positions.contains { $0.timestamp > sent }
  }

  /// Loads the list and keeps it current until the task is cancelled.
  ///
  /// The timeline and the inspector can both do this. They share the requests for changes.
  public func observe() async {
    observerCount += 1
    defer {
      observerCount -= 1
      if observerCount == 0 {
        observation?.cancel()
        observation = nil
      }
    }
    if observation == nil {
      observation = Task { await followRoom() }
    } else if errorMessage != nil {
      await refresh()
    }
    // Never yields, and ends when the task is cancelled.
    let (cancellation, continuation) = AsyncStream.makeStream(of: Never.self)
    for await _ in cancellation {}
    continuation.finish()
  }

  private func followRoom() async {
    let changes = RoomChanges()
    let handle = room.subscribeToRoomInfoUpdates(listener: changes)
    defer { handle.cancel() }

    await refresh()
    for await _ in changes.stream {
      try? await Task.sleep(for: refreshDelay)
      guard !Task.isCancelled else { return }
      // Doesn't need the server, so don't let it wait for the list.
      await loadShownThreads()
      await refresh()
      try? await Task.sleep(for: refreshInterval)
    }
  }

  /// Sets which threads are visible in the timeline, by thread root.
  public func show(_ summaries: [String: ThreadSummary]) {
    let userId = room.ownUserId()
    let replies = summaries.compactMapValues { summary -> Reply? in
      guard case .ready(_, let sender, _, _, let id) = summary.latestEvent() else { return nil }
      return Reply(eventId: id.id, isOwn: sender == userId)
    }
    guard replies != shownReplies else { return }
    shownReplies = replies
    // Scrolling passes many threads, and each can need requests.
    shownLoad?.cancel()
    shownLoad = Task {
      try? await Task.sleep(for: refreshDelay)
      guard !Task.isCancelled else { return }
      await loadShownThreads()
    }
  }

  /// Loads the newest threads and the current read state.
  ///
  /// Never loads more threads or pages than before, however many changed and however short the
  /// pages are. The rest stays available through `loadMore()`.
  public func refresh() async {
    guard !isLoading else {
      needsRefresh = true
      return
    }
    guard !threads.isEmpty else {
      pager = nil
      pageCount = 0
      await loadMore()
      return
    }
    await load {
      let service = self.room.threadListService()
      var pages = 0
      while true {
        try Task.checkCancellation()
        try await service.paginate()
        pages += 1
        let newest = service.items()
        if service.reachedEnd {
          return Page(threads: newest, pager: service, pageCount: pages, hasMore: false)
        }
        // Everything after a thread that hasn't changed is already known.
        if let last = newest.last,
          let index = self.threads.firstIndex(where: { $0.isSameState(as: last) })
        {
          let known = Set(newest.map(\.rootEvent.eventId))
          let older = self.threads[(index + 1)...].filter { !known.contains($0.rootEvent.eventId) }
          return Page(
            threads: newest + older, pager: self.pager, pageCount: self.pageCount,
            hasMore: self.hasMore)
        }
        if newest.count >= self.threads.count || pages >= self.pageCount {
          // Threads between these and the known ones could be missing, so start over from here.
          // Without any, the known ones are still the best there is.
          return newest.isEmpty
            ? Page(
              threads: self.threads, pager: self.pager, pageCount: self.pageCount,
              hasMore: self.hasMore)
            : Page(threads: newest, pager: service, pageCount: pages, hasMore: true)
        }
      }
    }
  }

  /// Loads the next page of older threads.
  public func loadMore() async {
    await load {
      let service = self.pager ?? self.room.threadListService()
      let loadedCount = service.items().count
      try await service.paginate()
      // Threads with new replies moved to the front of the list since the previous page.
      let known = Set(self.threads.map(\.rootEvent.eventId))
      let older = service.items().dropFirst(loadedCount)
        .filter { !known.contains($0.rootEvent.eventId) }
      return Page(
        threads: self.threads + older, pager: service, pageCount: self.pageCount + 1,
        hasMore: !service.reachedEnd)
    }
  }

  /// Marks a thread as read before the receipt sent for it comes back through sync.
  func didRead(threadRootId: String, upTo eventId: String, timestamp: Timestamp) {
    sentPositions[threadRootId] = ReadPosition(eventId: eventId, timestamp: timestamp)
  }

  // MARK: Loading

  /// Loads the read state of the threads in the timeline.
  ///
  /// Includes the ones in the list, because the next refresh can push them out of it. Their events
  /// are mostly known already, and there are never more than fit in the visible part.
  private func loadShownThreads() async {
    shownLoadID += 1
    let loadID = shownLoadID
    let replies = shownReplies
    var loaded: [String: ShownThread] = [:]
    if !replies.isEmpty {
      await loadTimestamps(of: replies.values.map(\.eventId))
      let userId = room.ownUserId()
      let roomPositions = await readPositions(in: .unthreaded, userId: userId)
      for (root, latest) in replies {
        let positions =
          latest.isOwn
          ? [] : await readPositions(in: .thread(threadRootEventId: root), userId: userId)
        loaded[root] = ShownThread(latest: latest, positions: roomPositions + positions)
      }
    }
    guard loadID == shownLoadID, !Task.isCancelled else { return }
    shownThreads = loaded
  }

  private struct Page {
    let threads: [ThreadListItem]
    let pager: ThreadListService?
    let pageCount: Int
    let hasMore: Bool
  }

  private func load(_ loadPage: () async throws -> Page) async {
    guard !isLoading else { return }
    isLoading = true
    defer {
      isLoading = false
      if needsRefresh {
        needsRefresh = false
        // Not part of the current task, which may have been cancelled.
        Task { await refresh() }
      }
    }

    do {
      let page = try await loadPage()
      // Publish threads together with their read state, so read ones don't flash as unread.
      let loaded = await withReplyTimestamps(page.threads)
      await loadReadPositions(of: loaded)
      try Task.checkCancellation()
      threads = loaded
      pager = page.pager
      pageCount = page.pageCount
      hasMore = page.hasMore
      hasLoaded = true
      errorMessage = nil
    } catch is CancellationError {
      // The list was closed.
    } catch {
      guard !Task.isCancelled else { return }
      errorMessage = error.localizedDescription
      Logger.threadList.error("Failed to load threads: \(error)")
    }
  }

  /// Gives the latest replies the time they were sent at.
  private func withReplyTimestamps(_ threads: [ThreadListItem]) async -> [ThreadListItem] {
    await loadTimestamps(of: threads.compactMap(\.latestEvent?.eventId))
    return threads.map { thread in
      var thread = thread
      if let id = thread.latestEvent?.eventId, let timestamp = eventTimestamps[id] {
        thread.latestEvent?.timestamp = timestamp
      }
      return thread
    }
  }

  private func loadTimestamps(of eventIds: [String]) async {
    // Mostly from the SDK's cache, but a page of old threads can need a request for each.
    await withTaskGroup { group in
      for eventId in eventIds {
        group.addTask { _ = await self.sentTimestamp(of: eventId) }
      }
    }
  }

  private func loadReadPositions(of threads: [ThreadListItem]) async {
    let userId = room.ownUserId()
    let roomPositions = await readPositions(in: .unthreaded, userId: userId)
    var threadPositions: [String: [ReadPosition]] = [:]
    for thread in threads where thread.latestEvent?.isOwn == false {
      let root = thread.rootEvent.eventId
      threadPositions[root] = await readPositions(
        in: .thread(threadRootEventId: root), userId: userId)
    }
    guard !Task.isCancelled else { return }
    self.roomPositions = roomPositions
    self.threadPositions = threadPositions
  }

  private func readPositions(in thread: ReceiptThread, userId: String) async -> [ReadPosition] {
    var positions: [ReadPosition] = []
    for type in [ReceiptType.read, .readPrivate] {
      do {
        guard
          let receipt = try await room.loadUserReceipt(
            receiptType: type, thread: thread, userId: userId)
        else { continue }
        positions.append(
          ReadPosition(eventId: receipt.eventId, timestamp: await timestamp(of: receipt)))
      } catch {
        Logger.threadList.error("Failed to load a read receipt: \(error)")
      }
    }
    return positions
  }

  /// When the event of a receipt was sent, or if it can't be loaded, when the receipt was.
  private func timestamp(of receipt: UserReceipt) async -> Timestamp {
    await sentTimestamp(of: receipt.eventId) ?? receipt.receipt.timestamp ?? 0
  }

  private func sentTimestamp(of eventId: String) async -> Timestamp? {
    if let known = eventTimestamps[eventId] { return known }
    do {
      let timestamp = try await room.loadOrFetchEvent(eventId: eventId).timestamp()
      eventTimestamps[eventId] = timestamp
      return timestamp
    } catch {
      Logger.threadList.info("Failed to load the time of an event: \(error)")
      return nil
    }
  }
}

extension ThreadListService {
  fileprivate var reachedEnd: Bool { paginationState() == .idle(endReached: true) }
}

extension ThreadListItem {
  fileprivate func isSameState(as other: ThreadListItem) -> Bool {
    rootEvent.eventId == other.rootEvent.eventId
      && latestEvent?.eventId == other.latestEvent?.eventId
  }
}

/// Signals changes in a room. Changes that arrive while one is being handled count as one.
private final class RoomChanges: RoomInfoListener {
  let stream: AsyncStream<Void>
  private let continuation: AsyncStream<Void>.Continuation

  init() {
    (stream, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
  }

  // Every sync response with events or receipts for the room updates its info.
  func call(roomInfo: RoomInfo) {
    continuation.yield()
  }
}
