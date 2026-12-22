import Foundation
import MatrixRustSDK
import Testing

@testable import MactrixApp

extension MediaSessionTests {
  @Test func liveWaveformMovesAtTheSameSpeedAcrossRefreshRates() {
    var fast = RecordingWaveform()
    var slow = RecordingWaveform()
    for _ in 0..<60 { slow.advance(by: 1.0 / 60, input: 0.8, width: 640) }
    for _ in 0..<120 { fast.advance(by: 1.0 / 120, input: 0.8, width: 640) }
    for waveform in [fast, slow] {
      let distance = CGFloat(waveform.history.count) * RecordingWaveform.spacing + waveform.offset
      #expect(abs(distance - 60) < 0.001)
      #expect(waveform.level > 0.79)
    }
    #expect(abs(fast.level - slow.level) < 0.0001)
    fast.advance(by: 3600, input: 0, width: 40)
    #expect(fast.history.count <= 11)
    #expect(fast.level < 0.01)
  }

  @Test func startingTheMicrophonePausesPlaybackAndDiscardDuringPreparationCleansUp() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).m4a")
    defer { try? FileManager.default.removeItem(at: url) }
    try MediaFixtures.writeAudio(to: url)
    let playback = MediaPlayback()
    playback.source = .local(url)
    playback.play()
    try await MediaFixtures.waitFor { playback.state == .playing }
    var file: URL?
    var rates: [Float?] = []
    let session = VoiceRecordingSession(
      requestAccess: { true },
      makeRecorder: { output in
        file = output
        try FileManager.default.copyItem(at: url, to: output)
        // Sample both sides of the pause in one turn, before the clip can end by itself.
        rates.append(playback.player?.rate)
        return StubRecorder(output) { rates.append(playback.player?.rate) }
      })
    session.start()
    try await MediaFixtures.waitFor { rates.count == 2 }
    #expect(rates == [1, 0])
    let output = try #require(file)
    session.stop()
    session.discard()
    #expect(!FileManager.default.fileExists(atPath: output.path))
    #expect(!session.isActive)
  }

  @Test func onlyOneChatCanUseTheMicrophoneAtATime() async throws {
    let first = VoiceRecordingSession(requestAccess: { true }, makeRecorder: { StubRecorder($0) })
    let second = VoiceRecordingSession(requestAccess: { true }, makeRecorder: { StubRecorder($0) })
    var error: VoiceRecordingSession.RecordingError?
    second.onError = { error = $0 as? VoiceRecordingSession.RecordingError }
    first.start()
    second.start()
    #expect(error == .alreadyRecording)
    #expect(!second.isActive)
    first.discard()
    second.start()
    try await MediaFixtures.waitFor { if case .recording = second.phase { true } else { false } }
    second.discard()
  }

  @Test func permissionDeniedDoesNotCreateRecorder() async throws {
    let session = VoiceRecordingSession(
      requestAccess: { false },
      makeRecorder: { url in
        Issue.record("Tried to start recording without permission")
        return StubRecorder(url)
      })
    var error: VoiceRecordingSession.RecordingError?
    session.onError = { error = $0 as? VoiceRecordingSession.RecordingError }
    session.start()
    try await MediaFixtures.waitFor { !session.isActive }
    #expect(error == .permissionDenied)
  }

  @Test func aLateGrantCannotRestartADiscardedRecording() async throws {
    var pending: CheckedContinuation<Bool, Never>?
    var asked = false
    var recorders = 0
    let session = VoiceRecordingSession(
      requestAccess: {
        if asked { return true }
        asked = true
        return await withCheckedContinuation { pending = $0 }
      },
      makeRecorder: { url in
        recorders += 1
        return StubRecorder(url)
      })
    session.start()
    try await MediaFixtures.waitFor { pending != nil }
    session.discard()
    // The new request finishes after the late grant, so both have run once it records.
    pending?.resume(returning: true)
    session.start()
    try await MediaFixtures.waitFor { if case .recording = session.phase { true } else { false } }
    #expect(recorders == 1)
    session.discard()
  }

  @Test(arguments: [false, true])
  func discardOrInterruptionRemovesTheFile(interrupt: Bool) async throws {
    var recorder: StubRecorder?
    var failure: VoiceRecordingSession.RecordingError?
    let session = VoiceRecordingSession(
      requestAccess: { true },
      makeRecorder: { url in
        let stub = StubRecorder(url)
        try Data([1]).write(to: url)
        recorder = stub
        return stub
      })
    session.onError = { failure = $0 as? VoiceRecordingSession.RecordingError }
    session.start()
    session.start()
    try await MediaFixtures.waitFor { recorder?.isRecording == true }
    let active = try #require(recorder)
    if interrupt {
      // Unplugging the microphone stops the recorder without telling the session.
      active.isRecording = false
      try await MediaFixtures.waitFor { failure != nil }
      #expect(failure == .interrupted)
    } else {
      session.discard()
      #expect(!active.isRecording)
      #expect(failure == nil)
    }
    #expect(!session.isActive)
    #expect(!FileManager.default.fileExists(atPath: active.url.path))
  }

  @Test func invalidRecordingIsNotOfferedForSending() async throws {
    let session = VoiceRecordingSession(
      requestAccess: { true },
      makeRecorder: { url in
        try Data().write(to: url)
        return StubRecorder(url)
      })
    var failure: VoiceRecordingSession.RecordingError?
    session.onError = { failure = $0 as? VoiceRecordingSession.RecordingError }
    session.start()
    try await MediaFixtures.waitFor { if case .recording = session.phase { true } else { false } }
    session.stop()
    try await MediaFixtures.waitFor { !session.isActive }
    #expect(failure == .tooShort)
  }

  @Test func voiceSubmissionHasDurationWaveformAndReplyAndCanRetry() async throws {
    let session = VoiceRecordingSession(
      requestAccess: { true },
      makeRecorder: { url in
        try MediaFixtures.writeAudio(to: url)
        return StubRecorder(url)
      })
    let composer = ChatComposerState()
    composer.restoreReply(eventId: "$original")
    session.start()
    try await MediaFixtures.waitFor { if case .recording = session.phase { true } else { false } }
    session.stop()
    try await MediaFixtures.waitFor { if case .review = session.phase { true } else { false } }

    let url = try await sendWithRetry(session, composer: composer)
    session.discard()
    #expect(!FileManager.default.fileExists(atPath: url.path))
  }

  /// Returns once nothing here retains the message, so the caller can check its cleanup.
  private func sendWithRetry(_ session: VoiceRecordingSession, composer: ChatComposerState)
    async throws -> URL
  {
    guard case .review(let message) = session.phase else { throw CocoaError(.fileReadUnknown) }
    let url = message.attachment.sourceURL
    let snapshot = composer.captureSubmission(
      content: ComposerTextContent(markdown: "", mentionedUserIDs: []), voiceMessage: message)
    #expect(!message.waveform.isEmpty)
    #expect(message.waveform.allSatisfy { $0 == 0.5 })
    var failure: Error?
    let failing = StubTimeline { _, _ in throw CocoaError(.fileReadUnknown) }
    await composer.submit(timeline: failing, snapshot: snapshot) { failure = $0 }?.value
    #expect(failure is CocoaError)
    #expect(composer.reply?.eventId == "$original")
    #expect(FileManager.default.fileExists(atPath: url.path))

    let success = StubTimeline { params, kind in
      guard case .voice(let info, let waveform) = kind else {
        Issue.record("Expected the Matrix voice message kind")
        throw CocoaError(.featureUnsupported)
      }
      #expect(info.mimetype == "audio/mp4")
      #expect(abs((info.duration ?? 0) - 2) < 0.1)
      #expect(info.size == message.attachment.byteCount.map(UInt64.init))
      #expect(params.source == .file(filename: url.path))
      #expect(params.inReplyTo == "$original")
      #expect(params.caption == nil)
      #expect(waveform == message.waveform)
      return StubJoin(noHandle: .init())
    }
    await composer.submit(timeline: success, snapshot: snapshot) { failure = $0 }?.value
    #expect(failure == nil)
    #expect(composer.reply == nil)
    return url
  }

  @Test func meterAndWaveformHandleSilenceClippingAndLongMessages() {
    #expect(AudioWaveform.level(decibels: -.infinity) == 0)
    #expect(AudioWaveform.level(decibels: -160) == 0)
    #expect(AudioWaveform.level(decibels: 10) == 1)
    #expect(AudioWaveform.received([0, 512, 1024, 65535]) == [0, 0.5, 1, 1])
    var samples = Array(repeating: Float(0), count: 1001)
    samples[500] = 0.7
    samples[1000] = 1
    let peaks = AudioWaveform.peaks(samples)
    #expect(peaks.count == 100)
    #expect(peaks[50] == 0.7)
    #expect(peaks.last == 1)
    #expect(MediaDuration.text(.infinity) == "–:––")
    #expect(MediaDuration.text(61.9) == "1:01")
    #expect(MediaDuration.text(3605) == "1:00:05")
    #expect(MediaDuration.length(1.977) == "0:02")
    #expect(MediaDuration.length(0.1) == "0:01")
  }
}

@MainActor
final class StubRecorder: VoiceRecorder {
  let url: URL
  var isRecording = false
  let currentTime: TimeInterval = 2
  private let onRecord: () -> Void

  init(_ url: URL, onRecord: @escaping () -> Void = {}) {
    self.url = url
    self.onRecord = onRecord
  }
  func record() -> Bool {
    onRecord()
    isRecording = true
    return true
  }
  func updateMeters() {}
  func averagePower(forChannel channelNumber: Int) -> Float { -30 }
  func stop() { isRecording = false }
}

private final class StubTimeline: Timeline, @unchecked Sendable {
  let onSend: @Sendable (UploadParameters, AttachmentKind) throws -> SendAttachmentJoinHandle

  init(
    onSend:
      @escaping @Sendable (UploadParameters, AttachmentKind) throws -> SendAttachmentJoinHandle
  ) {
    self.onSend = onSend
    super.init(noHandle: .init())
  }
  required init(unsafeFromHandle handle: UInt64) { fatalError() }
  override func sendAttachment(params: UploadParameters, attachment: AttachmentKind) throws
    -> SendAttachmentJoinHandle
  {
    try onSend(params, attachment)
  }
}

private final class StubJoin: SendAttachmentJoinHandle, @unchecked Sendable {
  override func join() async throws {}
}
