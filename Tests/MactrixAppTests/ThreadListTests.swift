import AppKit
import MatrixRustSDK
import Testing

@testable import MactrixApp
@testable import MatrixIntegration

@MainActor
struct ThreadListTests {
  @Test func onlyRepliesByOthersAreUnread() async throws {
    let server = FakeServer()
    server.reply("$a1", in: "$a", at: 10)
    server.reply("$b1", in: "$b", at: 20)
    server.reply("$b2", in: "$b", at: 21, own: true)
    let list = LiveThreadList(room: server.room())

    await list.refresh()

    #expect(list.rootIDs == ["$b", "$a"])
    #expect(list.unreadIDs == ["$a"])
  }

  /// The room timeline only sends receipts for the main timeline, which don't cover threads.
  @Test func readingTheRoomDoesNotClearItsThreads() async throws {
    let server = FakeServer()
    server.reply("$a1", in: "$a", at: 10)
    server.mainEvents["$main"] = 50
    server.receipts[.init(.read, .main)] = "$main"
    let list = LiveThreadList(room: server.room())

    await list.refresh()

    #expect(list.unreadIDs == ["$a"])
  }

  /// Other clients may mark the whole room as read, or keep their receipts private. The receipt is
  /// newer than the root, whose time the SDK also claims for the replies.
  @Test(arguments: [
    ReceiptKey(.read, .thread(threadRootEventId: "$a")),
    ReceiptKey(.readPrivate, .thread(threadRootEventId: "$a")),
    ReceiptKey(.read, .unthreaded), ReceiptKey(.readPrivate, .unthreaded),
  ])
  func aReceiptClearsAThreadUntilALaterReply(key: ReceiptKey) async throws {
    let server = FakeServer()
    server.rootTimestamps["$a"] = 5
    server.reply("$a1", in: "$a", at: 10)
    server.mainEvents["$later"] = 15
    server.receipts[key] = "$later"
    let list = LiveThreadList(room: server.room())
    await list.refresh()
    #expect(list.threads.first?.latestEvent?.timestamp == 10)
    #expect(list.unreadIDs == [])

    server.reply("$a2", in: "$a", at: 30)
    await list.refresh()
    #expect(list.unreadIDs == ["$a"])
  }

  @Test func eventsThatCannotBeLoadedDoNotHideUnreadReplies() async throws {
    let server = FakeServer()
    server.reply("$a1", in: "$a", at: 10)
    server.receipts[.init(.read, .thread(threadRootEventId: "$a"))] = "$gone"
    server.receiptTimestamp = 12
    let list = LiveThreadList(room: server.room())
    await list.refresh()
    #expect(list.unreadIDs == [])

    server.unavailableEvents = ["$a2"]
    server.reply("$a2", in: "$a", at: 30)
    await list.refresh()
    #expect(list.unreadIDs == ["$a"])
  }

  /// The SDK's own live updates never add a thread, so the list has to ask the server again.
  @Test func refreshingAddsNewThreadsAndKeepsOlderPages() async throws {
    let server = FakeServer(pageSize: 2)
    for index in 1...4 {
      server.reply("$\(index)r", in: "$\(index)", at: UInt64(index))
    }
    let list = LiveThreadList(room: server.room())
    await list.refresh()
    #expect(list.hasMore)
    await list.loadMore()
    #expect(!list.hasMore)

    server.reply("$new1", in: "$new", at: 10)
    server.reply("$2s", in: "$2", at: 11)
    await list.refresh()

    #expect(list.rootIDs == ["$2", "$new", "$4", "$3", "$1"])
  }

  @Test func refreshingNeverLoadsMorePagesThanBefore() async throws {
    let server = FakeServer(pageSize: 2)
    let roots = (1...8).map { "$\($0)" }
    for root in roots { server.reply("\(root)r", in: root, at: 10) }
    let list = LiveThreadList(room: server.room())
    await list.refresh()
    #expect(server.requestedPages == 1)

    // Nothing in the list is still the same, as after a long time offline.
    for root in roots { server.reply("\(root)s", in: root, at: 20) }
    await list.refresh()
    #expect(server.requestedPages == 2)
    #expect(list.rootIDs == ["$8", "$7"])

    await list.loadMore()
    #expect(list.rootIDs == ["$8", "$7", "$6", "$5"])
    #expect(list.hasMore)
  }

  /// Servers may return short or empty pages without being at the end.
  @Test(arguments: [(0, ["$4", "$3", "$2", "$1"]), (1, ["$4"])])
  func refreshingGivesUpWhenPagesMakeTooLittleProgress(
    pageSize: Int, expected: [String]
  ) async throws {
    let server = FakeServer(pageSize: 4)
    let roots = (0...4).map { "$\($0)" }
    for root in roots { server.reply("\(root)r", in: root, at: 10) }
    let list = LiveThreadList(room: server.room())
    await list.refresh()
    #expect(server.requestedPages == 1)

    server.pageSize = pageSize
    for root in roots { server.reply("\(root)s", in: root, at: 20) }
    await list.refresh()

    #expect(server.requestedPages == 2)
    #expect(list.rootIDs == expected)
    #expect(list.hasMore)
    #expect(list.errorMessage == nil)
  }

  @Test func aChangeWhileLoadingAnOlderPageIsNotMissed() async throws {
    let server = FakeServer(pageSize: 1)
    server.reply("$a1", in: "$a", at: 10)
    server.reply("$b1", in: "$b", at: 20)
    let list = LiveThreadList(room: server.room())
    await list.refresh()

    server.beforeNextPageArrives = {
      server.reply("$new1", in: "$new", at: 30)
      await list.refresh()
    }
    await list.loadMore()

    try await wait { list.rootIDs == ["$new", "$b", "$a"] }
  }

  @Test func aNewReplyShowsUpWhileTheListIsObserved() async throws {
    let server = FakeServer()
    let list = LiveThreadList(
      room: server.room(), refreshDelay: .milliseconds(1), refreshInterval: .milliseconds(1))
    let observation = Task { await list.observe() }
    defer { observation.cancel() }
    try await wait { list.hasLoaded }

    server.reply("$a1", in: "$a", at: 10)
    server.sync()

    try await wait { list.unreadIDs == ["$a"] }
  }

  /// A thread can leave the list while it is still visible in the timeline. Its marker must neither
  /// disappear until the next sync, nor ignore a receipt that arrived in the same one.
  @Test(arguments: [false, true])
  func aVisibleThreadKeepsItsReadStateWhenItLeavesTheList(isRead: Bool) async throws {
    let server = FakeServer(pageSize: 1)
    server.reply("$a1", in: "$a", at: 10)
    let list = LiveThreadList(
      room: server.room(), refreshDelay: .milliseconds(1), refreshInterval: .seconds(60))
    list.show(["$a": server.summary(of: "$a")!])
    try await wait { list.unreadThreadIds == ["$a"] }
    let observation = Task { await list.observe() }
    defer { observation.cancel() }
    try await wait { list.rootIDs == ["$a"] }

    server.reply("$b1", in: "$b", at: 20)
    if isRead { server.receipts[.init(.read, .thread(threadRootEventId: "$a"))] = "$a1" }
    server.sync()
    try await wait { list.rootIDs == ["$b"] }

    #expect(list.unreadThreadIds == (isRead ? ["$b"] : ["$a", "$b"]))
    #expect(server.requestedPages == 2)
    #expect(server.loadedEvents.sorted() == ["$a1", "$b1"])
  }

  @Test func aBusyRoomAndASecondObserverDoNotCauseMoreRequests() async throws {
    let server = FakeServer()
    let list = LiveThreadList(
      room: server.room(), refreshDelay: .milliseconds(1), refreshInterval: .seconds(60))
    let timeline = Task { await list.observe() }
    defer { timeline.cancel() }
    try await wait { list.hasLoaded }
    server.sync()
    try await wait { server.requestedPages == 2 && !list.isLoading }

    let inspector = Task { await list.observe() }
    defer { inspector.cancel() }
    for _ in 0..<10 {
      server.sync()
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(server.requestedPages == 2)
  }

  @Test func scrollingPastThreadsOnlyLoadsTheOnesItStopsAt() async throws {
    let server = FakeServer()
    let roots = (0..<10).map { "$\($0)" }
    for root in roots { server.reply("\(root)r", in: root, at: 10) }
    let list = LiveThreadList(room: server.room(), refreshDelay: .milliseconds(200))

    for root in roots {
      list.show([root: server.summary(of: root)!])
      try await Task.sleep(for: .milliseconds(1))
    }

    try await wait { list.unreadThreadIds == ["$9"] }
    #expect(server.loadedEvents == ["$9r"])
  }

  @Test func aFailedLoadIsReportedAndCanBeRetried() async throws {
    let server = FakeServer()
    server.reply("$a1", in: "$a", at: 10)
    server.isOffline = true
    let list = LiveThreadList(room: server.room())
    await list.refresh()
    #expect(list.errorMessage != nil)
    #expect(list.unreadCount == nil)

    server.isOffline = false
    await list.refresh()
    #expect(list.errorMessage == nil)
    #expect(list.threads.count == 1)
  }

  @Test func theUnreadCountIsAMinimumUntilAllThreadsAreLoaded() async throws {
    let server = FakeServer(pageSize: 2)
    server.reply("$a1", in: "$a", at: 10)
    server.reply("$b1", in: "$b", at: 20)
    server.reply("$c1", in: "$c", at: 30, own: true)
    let list = LiveThreadList(room: server.room())
    #expect(list.unreadCount == nil)

    await list.refresh()
    #expect(list.unreadCount == .init(count: 1, isMinimum: true))

    await list.loadMore()
    #expect(list.unreadCount == .init(count: 2, isMinimum: false))
  }

  @Test func theToolbarSaysWhetherTheUnreadCountIsAMinimum() {
    let exact = ThreadsToolbarLabel(unread: .init(count: 3, isMinimum: false))
    #expect(exact.badge == "3")
    #expect(exact.title == "Show Threads, 3 unread")

    let minimum = ThreadsToolbarLabel(unread: .init(count: 3, isMinimum: true))
    #expect(minimum.badge == "3+")
    #expect(minimum.title == "Show Threads, at least 3 unread")

    for unread in [nil, UnreadThreadCount(count: 0, isMinimum: true)] {
      let label = ThreadsToolbarLabel(unread: unread)
      #expect(label.badge == nil)
      #expect(label.title == "Show Threads")
    }
  }

  /// Reactions to the root are part of the SDK's thread, but servers don't accept a thread's
  /// receipt on them.
  @Test func readingAThreadSendsAReceiptForTheNewestReplyByOthers() async throws {
    let server = FakeServer()
    server.reply("$a1", in: "$a", at: 10)
    server.reply("$b1", in: "$b", at: 10, own: true)
    server.latestSDKEvent["$a"] = "$reactionToRoot"
    let client = try await makeClient()
    let room = LiveRoom(matrixRoom: server.room(), matrixClient: client)
    await room.threads.refresh()
    #expect(room.threads.unreadIDs == ["$a"])

    try await server.openThread("$a", in: room).markAsRead()
    try await server.openThread("$b", in: room).markAsRead()

    #expect(server.receipts == [.init(.read, .thread(threadRootEventId: "$a")): "$a1"])
    // The list follows at once, without waiting for the receipt to come back through sync.
    #expect(room.threads.unreadIDs == [])
  }

  @Test func closingAThreadReturnsToTheListItWasOpenedFrom() async throws {
    let client = try await makeClient()
    let room = LiveRoom(matrixRoom: FakeServer().room(), matrixClient: client)
    let state = WindowState()
    state.selectedScreen = .joinedRoom(timeline: LiveTimeline(room: room))

    state.showRoomThreads()
    state.focusThread(rootEventId: "$a")
    #expect(state.returnToThreadList())
    #expect(state.inspectorContent == .roomThreads)

    state.showRoomPins()
    state.focusThread(rootEventId: "$a")
    #expect(!state.returnToThreadList())
  }

  /// Shows the real room timeline in a window that is never ordered in, without the inspector.
  @Test func theTimelineMarksUnreadThreadsWithoutMovingRows() async throws {
    // Only `$new` is on the page that gets loaded.
    let server = FakeServer(pageSize: 1)
    server.reply("$read1", in: "$read", at: 10)
    server.reply("$old1", in: "$old", at: 20)
    server.reply("$new1", in: "$new", at: 30)
    server.receipts[.init(.read, .thread(threadRootEventId: "$read"))] = "$read1"
    let roots = ["$read", "$old", "$new"]

    let client = try await makeClient()
    let room = LiveRoom(matrixRoom: server.room(), matrixClient: client)
    server.roomTimeline = roots
    let live = LiveTimeline(room: room)
    let controller = TimelineViewController(
      windowState: WindowState(), timeline: live, composer: ChatComposerState())
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 600), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentViewController = controller
    window.setContentSize(NSSize(width: 400, height: 600))
    defer {
      controller.tearDown()
      window.contentViewController = nil
      window.close()
    }
    try await wait { live.isConfigured && live.timelineItems.count == roots.count }
    // Nothing is left to load, so no spinner moves the rows later.
    await live.fetchOlderMessages()

    let table = controller.tableView
    func summaryView(of root: String) -> MessageThreadSummaryView? {
      window.layoutIfNeeded()
      guard let row = controller.timelineItems.firstIndex(where: { $0.id == "message:\(root)" })
      else { return nil }
      return table.view(atColumn: 0, row: row, makeIfNecessary: false)?.subviews
        .lazy.compactMap { $0 as? MessageThreadSummaryView }.first
    }
    func isMarked(_ root: String) -> Bool {
      summaryView(of: root)?.accessibilityLabel()?.hasPrefix("Unread") == true
    }
    try await wait { isMarked("$old") && isMarked("$new") }
    #expect(summaryView(of: "$read") != nil && !isMarked("$read"))
    #expect(room.threads.rootIDs == ["$new"])

    let view = summaryView(of: "$old")
    let rows = (0..<table.numberOfRows).map(table.rect(ofRow:))
    try await server.openThread("$old", in: room).markAsRead()
    try await wait { !isMarked("$old") }
    #expect(isMarked("$new"))
    #expect(summaryView(of: "$old") === view)
    #expect((0..<table.numberOfRows).map(table.rect(ofRow:)) == rows)
  }
}

@MainActor
private func wait(for condition: () -> Bool) async throws {
  let deadline = ContinuousClock.now.advanced(by: .seconds(5))
  while !condition() {
    guard ContinuousClock.now < deadline else { throw TimedOut() }
    try await Task.sleep(for: .milliseconds(1))
  }
}

extension LiveThreadList {
  fileprivate var rootIDs: [String] { threads.map(\.rootEvent.eventId) }
  fileprivate var unreadIDs: Set<String> {
    Set(threads(matching: .unread).map(\.rootEvent.eventId))
  }
}

@MainActor
private func makeClient() async throws -> MatrixClient {
  let suite = "ThreadListTests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  return try await MatrixClient(
    storeID: "thread-list-tests", storePassphrase: "", client: FakeClient(noHandle: .init()),
    accountStore: AccountStore(keychain: FakeKeychain(), defaults: defaults))
}

private struct TimedOut: Error {}
private struct Offline: Error {}
/// Tuwunel's `400 M_INVALID_PARAM: event_id is not related to the given thread_id`.
private struct EventNotInThread: Error {}

struct ReceiptKey: Hashable, Sendable {
  let type: ReceiptType
  let thread: ReceiptThread

  init(_ type: ReceiptType, _ thread: ReceiptThread) {
    self.type = type
    self.thread = thread
  }
}

/// The homeserver together with the receipts the SDK stored from its sync responses.
@MainActor
private final class FakeServer {
  struct Reply {
    let id: String
    let timestamp: Timestamp
    let isOwn: Bool
    let arrival: Int
  }

  var pageSize: Int
  private var arrivals = 0
  var rootTimestamps: [String: Timestamp] = [:]
  /// Events that neither the SDK's cache nor the server returns.
  var unavailableEvents: Set<String> = []
  private(set) var loadedEvents: [String] = []
  private(set) var requestedPages = 0
  var beforeNextPageArrives: (() async -> Void)?
  var threads: [String: [Reply]] = [:]
  /// The thread roots in the room timeline.
  var roomTimeline: [String] = []
  var mainEvents: [String: Timestamp] = [:]
  var receipts: [ReceiptKey: String] = [:]
  var receiptTimestamp: Timestamp?
  /// What the SDK considers the latest event of a thread, if that isn't its latest reply.
  var latestSDKEvent: [String: String] = [:]
  var isOffline = false
  var roomInfoListeners: [RoomInfoListener] = []

  init(pageSize: Int = 10) {
    self.pageSize = pageSize
  }

  func room() -> Room { FakeRoom(server: self) }

  func reply(_ id: String, in root: String, at timestamp: Timestamp, own: Bool = false) {
    arrivals += 1
    threads[root, default: []].append(
      Reply(id: id, timestamp: timestamp, isOwn: own, arrival: arrivals))
  }

  /// Every sync response with news for the room updates its `RoomInfo`.
  func sync() {
    for listener in roomInfoListeners { listener.call(roomInfo: .fixture) }
  }

  func loadEvent(_ eventId: String) -> Timestamp? {
    loadedEvents.append(eventId)
    return unavailableEvents.contains(eventId) ? nil : timestamp(of: eventId)
  }

  private func timestamp(of eventId: String) -> Timestamp? {
    mainEvents[eventId]
      ?? threads.values.joined().first { $0.id == eventId }?.timestamp
  }

  /// Threads whose latest reply arrived earlier than `before`, newest first. Like Tuwunel, this goes
  /// by when the server got the replies, whatever their timestamps say.
  func page(before: Int?) throws -> (items: [ThreadListItem], next: Int?) {
    requestedPages += 1
    // Ends a refresh that would never stop asking.
    if isOffline || requestedPages > 20 { throw Offline() }
    let sorted =
      threads
      .compactMap { root, replies in replies.last.map { (root, replies.count, $0) } }
      .filter { $0.2.arrival < before ?? .max }
      .sorted { $0.2.arrival > $1.2.arrival }
    let page = sorted.prefix(pageSize)
    let items = page.map { root, count, latest in
      // The SDK doesn't let a bundled reply be newer than its root, so it returns the root's time.
      let rootTimestamp = rootTimestamps[root] ?? 0
      return ThreadListItem(
        rootEvent: .fixture(root, timestamp: rootTimestamp, isOwn: false),
        latestEvent: .fixture(
          latest.id, timestamp: min(latest.timestamp, rootTimestamp), isOwn: latest.isOwn),
        numReplies: UInt32(count))
    }
    return (items, sorted.count > pageSize ? page.last?.2.arrival ?? before ?? .max : nil)
  }

  func sendReceipt(_ type: ReceiptType, thread root: String, eventId: String) throws {
    if isOffline { throw Offline() }
    guard threads[root]?.contains(where: { $0.id == eventId }) == true || eventId == root else {
      throw EventNotInThread()
    }
    receipts[.init(type, .thread(threadRootEventId: root))] = eventId
  }

  func summary(of root: String) -> ThreadSummary? {
    threads[root].map { replies in
      let latest = replies.last!
      return FakeThreadSummary(
        latest: latest.id, sender: latest.isOwn ? "@me:example.org" : "@alice:example.org",
        timestamp: min(latest.timestamp, rootTimestamps[root] ?? 0), count: replies.count)
    }
  }

  /// A thread root as the room timeline shows it.
  func rootItem(_ root: String) -> TimelineItem {
    FakeTimelineItem(
      id: root, timestamp: rootTimestamps[root] ?? 0, isOwn: false, summary: summary(of: root))
  }

  /// What the SDK's timeline of a thread, or of the room for an empty root, starts with.
  func timelineItems(of root: String) -> [TimelineItem] {
    guard !root.isEmpty else { return roomTimeline.map(rootItem) }
    return [FakeTimelineItem(id: root, timestamp: 0, isOwn: false)]
      + threads[root, default: []].map {
        FakeTimelineItem(id: $0.id, timestamp: $0.timestamp, isOwn: $0.isOwn)
      }
  }

  /// The timeline of a thread with all its replies, like the inspector shows it.
  func openThread(_ root: String, in room: LiveRoom) async throws -> LiveTimeline {
    let thread = LiveTimeline(room: room, focusThread: root)
    try await wait { thread.hitTimelineStart && !thread.timelineItems.isEmpty }
    return thread
  }
}

extension ThreadListItemEvent {
  fileprivate static func fixture(_ id: String, timestamp: Timestamp, isOwn: Bool) -> Self {
    .init(
      eventId: id, timestamp: timestamp, sender: isOwn ? "@me:example.org" : "@alice:example.org",
      senderProfile: .unavailable, isOwn: isOwn, content: nil)
  }
}

// These fakes never cross the FFI boundary; all methods used by the thread list are overridden.
private final class FakeRoom: Room, @unchecked Sendable {
  private let server: FakeServer

  init(server: FakeServer) {
    self.server = server
    super.init(noHandle: .init())
  }
  required init(unsafeFromHandle handle: UInt64) { fatalError("Fixtures must not use handles") }

  override func id() -> String { "!room:example.org" }
  override func ownUserId() -> String { "@me:example.org" }
  override func roomInfo() async throws -> RoomInfo { throw Offline() }
  override func members() async throws -> RoomMembersIterator { throw Offline() }
  override func membersNoSync() async throws -> RoomMembersIterator { throw Offline() }
  override func subscribeToRoomInfoUpdates(listener: RoomInfoListener) -> TaskHandle {
    MainActor.assumeIsolated { server.roomInfoListeners.append(listener) }
    return FakeTaskHandle(noHandle: .init())
  }
  override func subscribeToTypingNotifications(listener: TypingNotificationsListener) -> TaskHandle
  { FakeTaskHandle(noHandle: .init()) }
  override func timelineWithConfiguration(configuration: TimelineConfiguration) async throws
    -> Timeline
  {
    switch configuration.focus {
    case .thread(let root): return FakeTimeline(server: server, root: root)
    case .live: return FakeTimeline(server: server, root: "")
    default: throw Offline()
    }
  }
  override func threadListService() -> ThreadListService { FakeThreadListService(server: server) }
  override func loadUserReceipt(receiptType: ReceiptType, thread: ReceiptThread, userId: String)
    async throws -> UserReceipt?
  {
    await MainActor.run {
      server.receipts[.init(receiptType, thread)].map {
        UserReceipt(eventId: $0, receipt: .init(timestamp: server.receiptTimestamp))
      }
    }
  }
  override func loadOrFetchEvent(eventId: String) async throws -> MatrixRustSDK.TimelineEvent {
    guard let timestamp = await server.loadEvent(eventId) else { throw Offline() }
    return FakeEvent(timestamp: timestamp)
  }
}

private final class FakeEvent: MatrixRustSDK.TimelineEvent, @unchecked Sendable {
  private let value: Timestamp

  init(timestamp: Timestamp) {
    value = timestamp
    super.init(noHandle: .init())
  }
  required init(unsafeFromHandle handle: UInt64) { fatalError("Fixtures must not use handles") }

  override func timestamp() -> Timestamp { value }
}

private final class FakeThreadListService: ThreadListService, @unchecked Sendable {
  private let server: FakeServer
  @MainActor private var loaded: [ThreadListItem] = []
  @MainActor private var next: Int?
  @MainActor private var endReached = false

  init(server: FakeServer) {
    self.server = server
    super.init(noHandle: .init())
  }
  required init(unsafeFromHandle handle: UInt64) { fatalError("Fixtures must not use handles") }

  override func items() -> [ThreadListItem] { MainActor.assumeIsolated { loaded } }
  override func paginationState() -> ThreadListPaginationState {
    MainActor.assumeIsolated { .idle(endReached: endReached) }
  }
  override func paginate() async throws { try await loadPage() }

  @MainActor private func loadPage() async throws {
    guard !endReached else { return }
    let page = try server.page(before: next)
    let beforeArrival = server.beforeNextPageArrives
    server.beforeNextPageArrives = nil
    await beforeArrival?()
    loaded += page.items
    next = page.next
    endReached = page.next == nil
  }
}

private final class FakeTimeline: Timeline, @unchecked Sendable {
  private let server: FakeServer
  private let root: String

  init(server: FakeServer, root: String) {
    self.server = server
    self.root = root
    super.init(noHandle: .init())
  }
  required init(unsafeFromHandle handle: UInt64) { fatalError("Fixtures must not use handles") }

  override func addListener(listener: TimelineListener) async -> TaskHandle {
    listener.onUpdate(diff: [.reset(values: await server.timelineItems(of: root))])
    return FakeTaskHandle(noHandle: .init())
  }
  override func subscribeToBackPaginationStatus(listener: PaginationStatusListener) async throws
    -> TaskHandle
  { FakeTaskHandle(noHandle: .init()) }
  override func paginateBackwards(numEvents: UInt16) async throws -> Bool { true }
  /// Like the SDK, picks the latest event of the thread even if it isn't a reply.
  override func markAsRead(receiptType: ReceiptType) async throws {
    let latest = await MainActor.run {
      server.latestSDKEvent[root] ?? server.threads[root]?.last { !$0.isOwn }?.id ?? root
    }
    try await server.sendReceipt(receiptType, thread: root, eventId: latest)
  }
  override func sendReadReceipt(receiptType: ReceiptType, eventId: String) async throws {
    try await server.sendReceipt(receiptType, thread: root, eventId: eventId)
  }
}

private final class FakeTimelineItem: TimelineItem, @unchecked Sendable {
  private let event: EventTimelineItem

  init(id: String, timestamp: Timestamp, isOwn: Bool, summary: ThreadSummary? = nil) {
    let content = MsgLikeContent.text(id, threadSummary: summary)
    event = EventTimelineItem(
      isRemote: true, eventOrTransactionId: .eventId(eventId: id), sender: "@alice:example.org",
      senderProfile: .unavailable, forwarder: nil, forwarderProfile: nil,
      isOwn: isOwn, isEditable: false, content: .msgLike(content: content), reactions: [],
      eventTypeRaw: nil, timestamp: timestamp, localSendState: nil, editSendState: nil,
      redactionSendState: nil, redactionReason: nil, localCreatedAt: nil, readReceipts: [:],
      origin: nil, canBeRepliedTo: false,
      lazyProvider: LazyTimelineItemProvider(noHandle: .init()))
    super.init(noHandle: .init())
  }
  required init(unsafeFromHandle handle: UInt64) { fatalError("Fixtures must not use handles") }

  override func asEvent() -> EventTimelineItem? { event }
  override func asVirtual() -> VirtualTimelineItem? { nil }
  override func uniqueId() -> TimelineUniqueId { .init(id: event.eventOrTransactionId.id) }
}

extension MsgLikeContent {
  fileprivate static func text(_ body: String, threadSummary: ThreadSummary? = nil) -> Self {
    .init(
      kind: .message(
        content: .init(
          msgType: .text(content: .init(body: body, formatted: nil)), body: body, isEdited: false,
          mentions: nil)),
      inReplyTo: nil, threadRoot: nil, threadSummary: threadSummary)
  }
}

private final class FakeThreadSummary: ThreadSummary, @unchecked Sendable {
  private let latest: EmbeddedEventDetails
  private let count: Int

  init(latest id: String, sender: String, timestamp: Timestamp, count: Int) {
    latest = .ready(
      content: .msgLike(content: .text(id)), sender: sender, senderProfile: .unavailable,
      timestamp: timestamp, eventOrTransactionId: .eventId(eventId: id))
    self.count = count
    super.init(noHandle: .init())
  }
  required init(unsafeFromHandle handle: UInt64) { fatalError("Fixtures must not use handles") }

  override func latestEvent() -> EmbeddedEventDetails { latest }
  override func numReplies() -> UInt64 { UInt64(count) }
}

private final class FakeTaskHandle: TaskHandle, @unchecked Sendable {
  override func cancel() {}
}

private final class FakeClient: Client, @unchecked Sendable {
  override func userId() throws -> String { "@me:example.org" }
  override func rooms() -> [Room] { [] }
  override func setDelegate(delegate: ClientDelegate?) throws -> TaskHandle? { nil }
  override func spaceService() async -> SpaceService { FakeSpaceService(noHandle: .init()) }
  override func getNotificationSettings() async -> NotificationSettings {
    FakeNotificationSettings(noHandle: .init())
  }
}

private final class FakeNotificationSettings: NotificationSettings, @unchecked Sendable {
  override func setDelegate(delegate: NotificationSettingsDelegate?) {}
  override func getDefaultRoomNotificationMode(isEncrypted: Bool, isOneToOne: Bool) async
    -> MatrixRustSDK.RoomNotificationMode
  { .allMessages }
}

private final class FakeSpaceService: SpaceService, @unchecked Sendable {
  override func subscribeToTopLevelJoinedSpaces(listener: SpaceServiceJoinedSpacesListener) async
    -> TaskHandle
  { FakeTaskHandle(noHandle: .init()) }
  override func subscribeToSpaceFilters(listener: SpaceServiceSpaceFiltersListener) async
    -> TaskHandle
  { FakeTaskHandle(noHandle: .init()) }
  override func topLevelJoinedSpaces() async -> [SpaceRoom] { [] }
}

extension RoomInfo {
  fileprivate static var fixture: RoomInfo {
    RoomInfo(
      id: "!room:example.org", encryptionState: .notEncrypted, creators: nil, displayName: nil,
      rawName: nil, topic: nil, avatarUrl: nil, isDirect: false, isDm: false, isPublic: nil,
      isSpace: false, successorRoom: nil, isFavourite: false, isLowPriority: false,
      canonicalAlias: nil, alternativeAliases: [], membership: .joined, inviter: nil, heroes: [],
      activeMembersCount: 2, invitedMembersCount: 0, joinedMembersCount: 2,
      activeServiceMembersCount: 0, serviceMembers: [], highlightCount: 0, notificationCount: 0,
      cachedUserDefinedNotificationMode: nil, hasRoomCall: false, activeRoomCallParticipants: [],
      activeRoomCallConsensusIntent: .none, isMarkedUnread: false, numUnreadMessages: 0,
      numUnreadNotifications: 0, numUnreadMentions: 0, pinnedEventIds: [], joinRule: nil,
      historyVisibility: .shared, powerLevels: nil, roomVersion: nil, privilegedCreatorsRole: false)
  }
}
