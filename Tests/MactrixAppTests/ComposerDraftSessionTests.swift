import Foundation
import MatrixRustSDK
import Testing

@testable import MactrixApp

@MainActor
struct ComposerDraftSessionTests {
  private func suspendedSend(_ composer: ChatComposerState, voice: RecordedVoiceMessage? = nil)
    throws -> (Task<Void, Never>, () -> Void)
  {
    let timeline = SuspendedTimeline(noHandle: .init())
    let snapshot = composer.captureSubmission(
      content: ComposerTextContent(markdown: composer.text, mentionedUserIDs: []),
      voiceMessage: voice)
    let send = try #require(
      composer.submit(timeline: timeline, snapshot: snapshot) { #expect($0 == nil) })
    return (send, { timeline.gate.finish() })
  }

  @Test func aSendFinishingInAnotherWindowDoesNotEraseANewerDraft() async throws {
    let room = DraftRoom(noHandle: .init())
    let (first, session) = room.openComposer()
    let (second, other) = room.openComposer()
    try await MediaFixtures.waitFor { first.isDraftLoaded && second.isDraftLoaded }
    first.text = "sending"
    session.synchronize(timeline: room.timeline)
    try await MediaFixtures.waitFor { !first.hasUnsavedDraft }
    let (send, finish) = try suspendedSend(first)
    defer { finish() }
    session.sending(send)

    second.text = "later"
    other.synchronize(timeline: room.timeline)
    finish()
    await send.value
    session.synchronize(timeline: room.timeline)
    let (reopened, _) = room.openComposer()
    try await MediaFixtures.waitFor { reopened.isDraftLoaded }
    #expect(first.text.isEmpty)
    #expect(reopened.text == "later")
    #expect(room.draft?.plainText == "later")
  }

  @Test func aDebouncedMediaDraftCannotReplaceANewerEditInAnotherWindow() async throws {
    let room = DraftRoom(noHandle: .init())
    let (first, session) = room.openComposer()
    let (second, other) = room.openComposer()
    try await MediaFixtures.waitFor { first.isDraftLoaded && second.isDraftLoaded }
    let attachment = try await ComposerAttachmentImporter.importData(
      Data([1, 2]), filename: "earlier.bin")
    first.addAttachments([attachment])
    first.text = "earlier"
    session.synchronize(timeline: room.timeline)
    second.text = "later"
    other.synchronize(timeline: room.timeline)
    try await MediaFixtures.waitFor { !first.hasUnsavedDraft && !second.hasUnsavedDraft }
    #expect(room.draft?.plainText == "later")
    #expect(room.draft?.attachments.isEmpty == true)
  }

  @Test func cancelledLoadDoesNotPublishAPartialDraft() async throws {
    let room = DraftRoom(noHandle: .init())
    let source = UploadSource.data(bytes: Data([1, 2]), filename: "clip.m4a")
    room.draft = ComposerDraft(
      plainText: "caption", htmlText: nil, draftType: .newMessage,
      attachments: [
        .audio(audioInfo: AudioInfo(duration: 1, size: 2, mimetype: "audio/mp4"), source: source)
      ])
    room.delayNextOperation = true
    let (composer, session) = room.openComposer()
    try await MediaFixtures.waitFor { room.pending != nil }
    session.tearDown()
    let (reopened, _) = room.openComposer()
    room.resume()
    try await MediaFixtures.waitFor { reopened.isDraftLoaded }
    #expect(!composer.isDraftLoaded)
    #expect(composer.text.isEmpty)
    #expect(composer.attachments.isEmpty)
    #expect(reopened.attachments.count == 1)
    #expect(reopened.text == "caption")
    #expect(room.writes.isEmpty)
  }

  @Test func replyChosenDuringRestorationSurvivesReopening() async throws {
    let room = DraftRoom(noHandle: .init())
    room.draft = ComposerDraft(
      plainText: "caption", htmlText: nil, draftType: .reply(eventId: "$old"), attachments: [])
    room.delayNextOperation = true
    let (composer, session) = room.openComposer()
    try await MediaFixtures.waitFor { room.pending != nil }
    composer.restoreReply(eventId: "$new")
    room.resume()
    try await MediaFixtures.waitFor { composer.isDraftLoaded }
    #expect(composer.text == "caption")
    #expect(composer.reply?.eventId == "$new")
    #expect(composer.hasUnsavedDraft)
    session.tearDown()
    let (reopened, _) = room.openComposer()
    try await MediaFixtures.waitFor { reopened.isDraftLoaded }
    #expect(reopened.reply?.eventId == "$new")
    #expect(reopened.text == "caption")
    #expect(!reopened.hasUnsavedDraft)
  }

  @Test func pendingVoiceSendDoesNotBlockOrClearANewDraft() async throws {
    let room = DraftRoom(noHandle: .init())
    let (composer, session) = room.openComposer()
    try await MediaFixtures.waitFor { composer.isDraftLoaded }

    let url = try ComposerAttachmentImporter.makeTemporaryURL(filename: "voice.m4a")
    try MediaFixtures.writeAudio(to: url)
    let clip = try await ComposerAttachmentImporter.importFile(
      at: url, storageOwnership: .appOwnedTemporaryFile)
    let (send, finish) = try suspendedSend(
      composer, voice: RecordedVoiceMessage(attachment: clip, waveform: [0.3]))
    defer { finish() }
    session.sending(send)
    session.tearDown()

    let (reopened, next) = room.openComposer()
    try await MediaFixtures.waitFor { reopened.isDraftLoaded }
    reopened.text = "new message"
    next.tearDown()
    try await MediaFixtures.waitFor { !reopened.hasUnsavedDraft }
    finish()
    await send.value
    #expect(!composer.hasUnsavedDraft)
    #expect(room.writes == ["new message"])
    #expect(room.draft?.plainText == "new message")
  }

  @Test func aSlowWriteCannotRestoreAClearedDraft() async throws {
    let room = DraftRoom(noHandle: .init())
    let (composer, session) = room.openComposer()
    try await MediaFixtures.waitFor { composer.isDraftLoaded }

    room.delayNextOperation = true
    composer.text = "old caption"
    session.synchronize(timeline: room.timeline)
    try await MediaFixtures.waitFor { room.pending != nil }
    composer.text = ""
    session.tearDown()
    let (reopened, _) = room.openComposer()
    room.resume()
    try await MediaFixtures.waitFor { reopened.isDraftLoaded }
    #expect(room.writes == ["old caption", nil])
    #expect(reopened.text.isEmpty)
    #expect(!reopened.hasUnsavedDraft)
  }

  @Test func reopeningWaitsForSendButOtherThreadsAreIndependent() async throws {
    let room = DraftRoom(noHandle: .init())
    let (composer, session) = room.openComposer()
    try await MediaFixtures.waitFor { composer.isDraftLoaded }
    composer.text = "sending"
    session.synchronize(timeline: room.timeline)
    try await MediaFixtures.waitFor { !composer.hasUnsavedDraft }
    let (send, finish) = try suspendedSend(composer)
    defer { finish() }
    session.sending(send)
    session.tearDown()
    let (reopened, _) = room.openComposer()
    let (thread, _) = room.openComposer(threadRoot: "$thread")
    try await MediaFixtures.waitFor { thread.isDraftLoaded }
    #expect(!reopened.isDraftLoaded)
    finish()
    try await MediaFixtures.waitFor { reopened.isDraftLoaded }
    #expect(reopened.text.isEmpty)
    #expect(room.writes == ["sending", nil])
  }

  @Test func openingAndClosingAnUnmodifiedDraftDoesNotCopyItAgain() async throws {
    let room = DraftRoom(noHandle: .init())
    room.draft = ComposerDraft(
      plainText: "caption", htmlText: nil, draftType: .newMessage, attachments: [])
    let (composer, session) = room.openComposer()
    try await MediaFixtures.waitFor { composer.isDraftLoaded }
    session.synchronize(timeline: room.timeline)
    session.tearDown()
    // Draft operations run in order, so a stray write would finish before this load.
    let (reopened, _) = room.openComposer()
    try await MediaFixtures.waitFor { reopened.isDraftLoaded }
    #expect(reopened.text == "caption")
    #expect(room.writes.isEmpty)
  }
}

/// An in-flight SDK write can finish even when the caller's task is cancelled.
private final class DraftRoom: Room, @unchecked Sendable {
  private let identifier = UUID().uuidString
  let timeline = DraftTimeline(noHandle: .init())
  @MainActor var draft: ComposerDraft?
  @MainActor var writes: [String?] = []
  @MainActor var delayNextOperation = false
  @MainActor private(set) var pending: CheckedContinuation<Void, Never>?

  @MainActor func openComposer(threadRoot: String? = nil) -> (
    ChatComposerState, ComposerDraftSession
  ) {
    let composer = ChatComposerState()
    let session = ComposerDraftSession(room: self, threadRoot: threadRoot, composer: composer)
    session.synchronize(timeline: timeline)
    return (composer, session)
  }

  override func id() -> String { identifier }
  override func ownUserId() -> String { "@me:example.org" }
  override func typingNotice(isTyping: Bool) async throws {}
  override func loadComposerDraft(threadRoot: String?) async throws -> ComposerDraft? {
    guard threadRoot == nil else { return nil }
    await waitIfNeeded()
    return await draft
  }

  override func saveComposerDraft(draft: ComposerDraft, threadRoot: String?) async throws {
    await write(draft)
  }

  override func clearComposerDraft(threadRoot: String?) async throws {
    await write(nil)
  }

  @MainActor func resume() {
    pending?.resume()
    pending = nil
  }

  @MainActor private func waitIfNeeded() async {
    guard delayNextOperation else { return }
    delayNextOperation = false
    await withCheckedContinuation { pending = $0 }
  }

  @MainActor private func write(_ value: ComposerDraft?) async {
    await waitIfNeeded()
    draft = value
    writes.append(value?.plainText)
  }
}

private final class DraftTimeline: Timeline, @unchecked Sendable {
  override func getEventTimelineItemByEventId(eventId: String) async throws -> EventTimelineItem {
    throw CocoaError(.fileReadNoSuchFile)
  }
}

/// Holds a submission open until the test finishes its gate.
private final class SuspendedTimeline: Timeline, @unchecked Sendable {
  let (waiting, gate) = AsyncStream<Void>.makeStream()

  override func send(msg: RoomMessageEventContentWithoutRelation) async throws -> SendHandle {
    for await _ in waiting {}
    return SendHandle(noHandle: .init())
  }

  override func sendAttachment(params: UploadParameters, attachment: AttachmentKind) throws
    -> SendAttachmentJoinHandle
  { SuspendedJoin(waiting) }
}

private final class SuspendedJoin: SendAttachmentJoinHandle, @unchecked Sendable {
  private let waiting: AsyncStream<Void>

  init(_ waiting: AsyncStream<Void>) {
    self.waiting = waiting
    super.init(noHandle: .init())
  }

  required init(unsafeFromHandle handle: UInt64) { fatalError() }
  override func join() async throws { for await _ in waiting {} }
}
