import AppKit
import MatrixRustSDK
import Testing

@testable import MactrixApp
@testable import MatrixIntegration

@MainActor @Suite(.serialized)
struct ThreadPaginationTests {
  @Test func pagesWithOnlyEditsAreSkipped() async throws {
    let sdk = FakeTimeline { sdk in
      switch sdk.requests {
      case 1: sdk.send([.append(values: [message("$reply")])])
      case 2: sdk.send([.set(index: 0, value: message("$reply"))])
      case 5: sdk.send([.pushFront(value: message("$older"))])
      default: break
      }
      return false
    }
    let thread = try await openThread(sdk)
    await thread.fetchOlderMessages()
    try await waitUntil { thread.eventIDs == ["$reply"] }

    await thread.fetchOlderMessages()
    try await waitUntil { thread.eventIDs == ["$older", "$reply"] }
    #expect(!thread.hitTimelineStart)
    #expect(!thread.fetchingOlderMessages)
  }

  @Test func pagesThatNeverShowAnythingStopLoading() async throws {
    // Reports the start eventually, so that an unbounded loop fails instead of hanging.
    let sdk = FakeTimeline { $0.requests >= 100 }
    let thread = try await openThread(sdk)
    await thread.fetchOlderMessages()
    #expect(sdk.requests > 1)
    #expect(!thread.hitTimelineStart)
    #expect(!thread.fetchingOlderMessages)
  }

  @Test func cancellingStopsAfterTheCurrentPage() async throws {
    var fetch: Task<Void, Never>?
    let sdk = FakeTimeline { sdk in
      fetch?.cancel()
      return sdk.requests >= 100
    }
    let thread = try await openThread(sdk)
    fetch = Task { await thread.fetchOlderMessages() }
    await fetch?.value
    #expect(sdk.requests == 1)
    #expect(thread.paginationErrorMessage == nil)
    #expect(!thread.fetchingOlderMessages)
  }

  /// A thread too short to scroll must load its history by itself, also after a gap in the sync
  /// made the SDK unload everything but the newest events.
  @Test func aShortThreadLoadsUpToItsRootAgainAfterTheSDKUnloadsIt() async throws {
    let sdk = FakeTimeline { sdk in
      sdk.send([.pushFront(value: message("$root"))])
      return true
    }
    sdk.initialItems = [message("$reply")]
    let thread = try await openThread(sdk)
    let controller = TimelineViewController(
      windowState: WindowState(), timeline: thread, composer: ChatComposerState())
    defer { controller.tearDown() }
    controller.view.frame = NSRect(x: 0, y: 0, width: 340, height: 600)
    controller.view.layoutSubtreeIfNeeded()
    try await waitUntil { thread.eventIDs == ["$root", "$reply"] && thread.hitTimelineStart }
    #expect(sdk.requests == 1)

    sdk.send([.clear, .append(values: [message("$reply")])])
    try await waitUntil { sdk.requests == 2 }
    try await waitUntil { thread.eventIDs == ["$root", "$reply"] && thread.hitTimelineStart }
  }
}

@MainActor
private func openThread(_ sdkTimeline: FakeTimeline) async throws -> LiveTimeline {
  let suite = "ThreadPaginationTests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let client = try await MatrixClient(
    storeID: "thread-pagination-tests", storePassphrase: "", client: FakeClient(noHandle: .init()),
    accountStore: AccountStore(keychain: FakeKeychain(), defaults: defaults))
  let room = LiveRoom(matrixRoom: FakeRoom(timeline: sdkTimeline), matrixClient: client)
  let thread = LiveTimeline(room: room, focusThread: "$root")
  try await waitUntil {
    thread.isConfigured && thread.timelineItems.count == sdkTimeline.initialItems.count
  }
  return thread
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
  let deadline = ContinuousClock.now.advanced(by: .seconds(5))
  while !condition() {
    guard ContinuousClock.now < deadline else { throw TimedOut() }
    try await Task.sleep(for: .milliseconds(1))
  }
}

extension LiveTimeline {
  fileprivate var eventIDs: [String] {
    timelineItems.compactMap { $0.asEvent()?.eventOrTransactionId.id }
  }
}

private func message(_ id: String) -> TimelineItem { FakeTimelineItem(id: id) }

private struct TimedOut: Error {}
private struct Unavailable: Error {}

// These fakes never cross the FFI boundary. They override only what opening a thread calls.
private final class FakeTimeline: Timeline, @unchecked Sendable {
  @MainActor var initialItems: [TimelineItem] = []
  @MainActor private(set) var requests = 0
  @MainActor private var listener: TimelineListener?
  private let page: @MainActor (FakeTimeline) -> Bool

  /// `page` answers each request, and returns whether it reached the start of the thread.
  init(page: @escaping @MainActor (FakeTimeline) -> Bool) {
    self.page = page
    super.init(noHandle: .init())
  }
  required init(unsafeFromHandle handle: UInt64) { fatalError("Fixtures must not use handles") }

  @MainActor func send(_ diff: [TimelineDiff]) { listener?.onUpdate(diff: diff) }

  @MainActor private func listen(_ listener: TimelineListener) {
    self.listener = listener
    if !initialItems.isEmpty { send([.reset(values: initialItems)]) }
  }

  @MainActor private func nextPage() -> Bool {
    requests += 1
    return page(self)
  }

  override func addListener(listener: TimelineListener) async -> TaskHandle {
    await listen(listener)
    return FakeTaskHandle(noHandle: .init())
  }
  override func paginateBackwards(numEvents: UInt16) async throws -> Bool { await nextPage() }
}

private final class FakeTimelineItem: TimelineItem, @unchecked Sendable {
  private let event: EventTimelineItem

  init(id: String) {
    let content = MsgLikeContent(
      kind: .message(
        content: .init(
          msgType: .text(content: .init(body: id, formatted: nil)), body: id, isEdited: false,
          mentions: nil)),
      inReplyTo: nil, threadRoot: nil, threadSummary: nil)
    event = EventTimelineItem(
      isRemote: true, eventOrTransactionId: .eventId(eventId: id), sender: "@alice:example.org",
      senderProfile: .unavailable, forwarder: nil, forwarderProfile: nil,
      isOwn: false, isEditable: false, content: .msgLike(content: content), reactions: [],
      eventTypeRaw: nil, timestamp: 1, localSendState: nil, editSendState: nil,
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

private final class FakeRoom: Room, @unchecked Sendable {
  private let sdkTimeline: Timeline

  init(timeline: Timeline) {
    sdkTimeline = timeline
    super.init(noHandle: .init())
  }
  required init(unsafeFromHandle handle: UInt64) { fatalError("Fixtures must not use handles") }

  override func id() -> String { "!room:example.org" }
  override func roomInfo() async throws -> RoomInfo { throw Unavailable() }
  override func membersNoSync() async throws -> RoomMembersIterator { throw Unavailable() }
  override func subscribeToRoomInfoUpdates(listener: RoomInfoListener) -> TaskHandle {
    FakeTaskHandle(noHandle: .init())
  }
  override func subscribeToTypingNotifications(listener: TypingNotificationsListener) -> TaskHandle
  { FakeTaskHandle(noHandle: .init()) }
  override func timelineWithConfiguration(configuration: TimelineConfiguration) async throws
    -> Timeline
  { sdkTimeline }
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

private final class FakeTaskHandle: TaskHandle, @unchecked Sendable {
  override func cancel() {}
}
