import AppKit
import MatrixRustSDK
import Testing
import UniformTypeIdentifiers

@testable import MactrixApp

@MainActor
struct MediaAttachmentTests {
  @Test func gallerySendsOnceAndKeepsItsFilesUntilASuccessfulRetry() async throws {
    let video = try ComposerAttachmentImporter.makeTemporaryURL(filename: "movie.mp4")
    let audio = try ComposerAttachmentImporter.makeTemporaryURL(filename: "music.m4a")
    let urls = [video, audio]
    func filesExist() -> [Bool] { urls.map { FileManager.default.fileExists(atPath: $0.path) } }
    defer { for url in urls { try? ComposerAttachmentImporter.removeTemporaryFile(at: url) } }
    try await MediaFixtures.writePortraitVideo(to: video)
    try MediaFixtures.writeAudio(to: audio)
    var composer: ChatComposerState! = ChatComposerState()
    for url in urls {
      composer.addAttachments([
        try await ComposerAttachmentImporter.importFile(
          at: url, storageOwnership: .appOwnedTemporaryFile)
      ])
    }
    composer.text = "gallery"
    let snapshot = composer.captureSubmission(
      content: ComposerTextContent(markdown: composer.text, mentionedUserIDs: []))

    let first = GalleryTimeline(noHandle: .init())
    var failure: Error?
    let send = try #require(composer.submit(timeline: first, snapshot: snapshot) { failure = $0 })
    // The task hasn't run yet, but another Return must already be ignored.
    #expect(composer.isSending)
    let duplicate = composer.submit(timeline: first, snapshot: snapshot) { _ in }
    #expect(duplicate == nil)
    try await MediaFixtures.waitFor { first.handle.joined }
    first.handle.result = .failure(CocoaError(.fileReadUnknown))
    await send.value
    #expect(failure is CocoaError)
    #expect(!composer.isSending)
    #expect(composer.text == "gallery")
    #expect(composer.attachments.map(\.sourceURL) == urls)
    #expect(filesExist() == [true, true])

    let retry = GalleryTimeline(noHandle: .init())
    let resend = try #require(composer.submit(timeline: retry, snapshot: snapshot) { failure = $0 })
    try await MediaFixtures.waitFor { retry.handle.joined }
    // Leaving the room releases the view's composer while the SDK still reads its files.
    weak let released = composer
    composer = nil
    #expect(filesExist() == [true, true])
    #expect(released?.isSending == true)
    retry.handle.result = .success(())
    await resend.value
    #expect(failure == nil)
    #expect(filesExist() == [false, false])
  }

  @Test func mixedDropKeepsReadableFilesAndReportsMissingOnes() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).m4a")
    defer { try? FileManager.default.removeItem(at: url) }
    try MediaFixtures.writeAudio(to: url)
    let missing = url.appendingPathExtension("missing")
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.writeObjects([url as NSURL, missing as NSURL])

    let inputs = ComposerAttachmentInputAdapter.inputs(from: board)
    try #require(inputs.count == 2)
    let audio = try await ComposerAttachmentImporter.importInput(inputs[0])
    defer { try? ComposerAttachmentImporter.cleanupTemporaryAttachment(audio) }
    #expect(audio.kind == .audio)
    await #expect(throws: ComposerAttachmentImporter.ImportError.self) {
      try await ComposerAttachmentImporter.importInput(inputs[1])
    }
  }

  @Test func recordingMeterSurvivesComposerRefreshAndReleasesOnDetach() throws {
    weak var meter: RecordingWaveformView?
    try autoreleasepool {
      let frame = NSRect(x: 0, y: 0, width: 820, height: 40)
      let window = NSWindow(
        contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      defer { window.close() }
      let bar = ComposerInputBar(frame: frame)
      window.contentView = bar
      bar.update(
        phase: .recording(StubRecorder(.temporaryDirectory)), canSend: false, enabled: true,
        busy: false)
      let levels = try #require(bar.subviews.compactMap { $0 as? RecordingWaveformView }.first)
      meter = levels
      bar.updateLevel(time: 1.1, level: 0.5)
      bar.update(
        phase: .recording(StubRecorder(.temporaryDirectory)), canSend: false, enabled: true,
        busy: false)
      #expect(!levels.isHidden)
      #expect(levels.inputLevel == 0.5)
      bar.update(phase: .idle, canSend: false, enabled: true, busy: false)
      #expect(levels.isHidden)
      #expect(levels.inputLevel == 0)
      bar.update(
        phase: .recording(StubRecorder(.temporaryDirectory)), canSend: false, enabled: true,
        busy: false)
      window.contentView = nil
    }
    #expect(meter == nil)
  }

  @Test func voicePreviewKeepsTheTimeVisibleAtEveryWidth() throws {
    let composer = ChatComposerContainer()
    let preview = composer.inputBar.preview
    let slider = try #require(preview.subviews.compactMap { $0 as? WaveformSlider }.first)
    for (width, duration, time) in [
      (820.0, 5.0, "0:05"), (250, 3605, "1:00:05"), (1240, 3605, "1:00:05"),
    ] {
      let message = MediaFixtures.voiceMessage(duration: duration)
      composer.inputBar.update(phase: .review(message), canSend: false, enabled: true, busy: false)
      composer.frame = NSRect(x: 0, y: 0, width: width, height: composer.height(for: width))
      composer.layoutSubtreeIfNeeded()

      let label = try #require(
        preview.subviews.compactMap { $0 as? NSTextField }.first { !$0.isHidden })
      #expect(label.stringValue == time)
      #expect(label.frame.width >= ceil(label.intrinsicContentSize.width))
      #expect(preview.bounds.contains(label.frame))
      #expect(slider.frame.width > 0)
      #expect(slider.frame.maxX <= label.frame.minX)
    }
  }

  @Test func discardAndSendShortcutsFollowTheRecordingPhase() throws {
    let bar = ComposerInputBar()
    var actions: [String] = []
    bar.onDiscard = { actions.append("discard") }
    bar.onSubmit = { actions.append("send") }
    func press(_ characters: String, keyCode: UInt16) throws -> [String] {
      actions = []
      bar.keyDown(
        with: try #require(
          NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode)))
      return actions
    }
    let recording = VoiceRecordingSession.Phase.recording(StubRecorder(.temporaryDirectory))
    let review = VoiceRecordingSession.Phase.review(MediaFixtures.voiceMessage())
    for (phase, busy, escape, enter) in [
      (.idle, false, [], []),
      (recording, false, ["discard"], []),
      (review, false, ["discard"], ["send"]),
      (review, true, [], []),
    ] as [(VoiceRecordingSession.Phase, Bool, [String], [String])] {
      bar.update(phase: phase, canSend: false, enabled: true, busy: busy)
      #expect(try press("\u{1b}", keyCode: 53) == escape)
      #expect(try press("\r", keyCode: 36) == enter)
    }
  }

  @Test func closingComposerReleasesOwnedMediaAndLeavesTheOriginalIntact() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).m4a")
    defer { try? FileManager.default.removeItem(at: url) }
    try MediaFixtures.writeAudio(to: url)
    let clip = try await ComposerAttachmentImporter.importInput(.file(url))
    var composer: ChatComposerState? = ChatComposerState()
    composer?.addAttachments([clip])
    #expect(FileManager.default.fileExists(atPath: clip.sourceURL.path))
    composer = nil
    try await MediaFixtures.waitFor { !FileManager.default.fileExists(atPath: clip.sourceURL.path) }
    #expect(FileManager.default.fileExists(atPath: url.path))
  }

  @Test func voiceLabelsAndCodecParametersProduceUsableDownloadNames() throws {
    let source = try MediaSource.fromUrl(url: "mxc://example.org/voice")
    for (mime, ext) in [("audio/ogg", "ogg"), ("audio/webm", "webm"), ("audio/mp4", "m4a")] {
      var voice = AudioMessageContent(
        filename: "../Voice message", caption: nil, formattedCaption: nil, source: source,
        info: AudioInfo(duration: nil, size: nil, mimetype: " \(mime.uppercased()); codecs=opus"),
        audio: nil, voice: UnstableVoiceContent())
      let attachment = MessageDownloadAttachment(voice)
      #expect(attachment.mimeType == mime)
      #expect(attachment.suggestedFilename == "Voice message.\(ext)")
      voice.filename = "voice.bin"
      #expect(MessageDownloadAttachment(voice).suggestedFilename == "voice.\(ext)")
      voice.filename = "voice.\(ext)"
      #expect(MessageDownloadAttachment(voice).suggestedFilename == voice.filename)
    }
  }

  @Test func droppedVideoSurvivesProviderFileRemoval() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
    defer { try? FileManager.default.removeItem(at: url) }
    try await MediaFixtures.writePortraitVideo(to: url)
    let bytes = try Data(contentsOf: url)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.writeObjects([url as NSURL])
    let inputs = ComposerAttachmentInputAdapter.inputs(from: board)
    try FileManager.default.removeItem(at: url)
    let movie = try await ComposerAttachmentImporter.importInput(#require(inputs.first))
    defer { try? ComposerAttachmentImporter.cleanupTemporaryAttachment(movie) }
    #expect(movie.kind == .video)
    #expect(movie.filename == url.lastPathComponent)
    #expect(try Data(contentsOf: movie.sourceURL) == bytes)
    let second = try await ComposerAttachmentImporter.importData(bytes, filename: movie.filename)
    defer { try? ComposerAttachmentImporter.cleanupTemporaryAttachment(second) }
    #expect(movie.deduplicationIdentity == second.deduplicationIdentity)
  }

  @Test func webMTrackTypesDistinguishVoiceClipsFromMovies() async throws {
    // Unknown-length Segment, 2,000 ticks (float32), then one or two tracks.
    var header: [UInt8] = [
      0x1A, 0x45, 0xDF, 0xA3, 0x87, 0x42, 0x82, 0x84, 0x77, 0x65, 0x62, 0x6D,
      0x18, 0x53, 0x80, 0x67, 0xFF,
    ]
    // A one-byte unknown size must not truncate the Segment at 127 bytes.
    header += [0xEC, 0x40, 0x80] + Array(repeating: 0, count: 128)
    header += [
      0x15, 0x49, 0xA9, 0x66, 0x87, 0x44, 0x89, 0x84, 0x44, 0xFA, 0x00, 0x00,
      0x16, 0x54, 0xAE, 0x6B,
    ]
    let audio: [UInt8] = [0xAE, 0x83, 0x83, 0x81, 2]
    let video: [UInt8] = [0xAE, 0x8B, 0x83, 0x81, 1, 0xE0, 0x86, 0xB0, 0x81, 160, 0xBA, 0x81, 96]
    for tracks in [audio, audio + video] {
      let data = Data(header + [0x80 | UInt8(tracks.count)] + tracks)
      let clip = try await ComposerAttachmentImporter.importData(data, filename: "sound.webm")
      defer { try? ComposerAttachmentImporter.cleanupTemporaryAttachment(clip) }
      #expect(clip.kind == (tracks == audio ? .audio : .video))
      #expect(clip.mimeType == (tracks == audio ? "audio/webm" : "video/webm"))
      #expect(clip.duration == 2)
      #expect(clip.pixelWidth == (tracks == audio ? nil : 160))
      #expect(clip.pixelHeight == (tracks == audio ? nil : 96))
      try data.dropLast().write(to: clip.sourceURL)
      #expect(WebMMetadata(url: clip.sourceURL) == nil)
    }
  }

  @Test func pastedAudioKeepsOriginalEncodingAndRestoresFromDraft() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).m4a")
    defer { try? FileManager.default.removeItem(at: url) }
    try MediaFixtures.writeAudio(to: url)
    let bytes = try Data(contentsOf: url)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setData(bytes, forType: .init(UTType.mpeg4Audio.identifier))
    #expect(ComposerAttachmentInputAdapter.canImportAttachments(from: board))
    let inputs = ComposerAttachmentInputAdapter.inputs(from: board)
    let clip = try await ComposerAttachmentImporter.importInput(#require(inputs.first))
    defer { try? ComposerAttachmentImporter.cleanupTemporaryAttachment(clip) }
    #expect(clip.kind == .audio)
    #expect(try Data(contentsOf: clip.sourceURL) == bytes)
    guard case .audio(let info, _) = clip.draftAttachment else {
      Issue.record("Expected an audio draft")
      return
    }
    let restored = try await ComposerAttachment.restoreDraftAttachment(
      .audio(audioInfo: info, source: .data(bytes: bytes, filename: clip.filename)))
    defer { try? ComposerAttachmentImporter.cleanupTemporaryAttachment(restored) }
    #expect(restored.kind == .audio)
    #expect(restored.mimeType == clip.mimeType)
    #expect(restored.duration == clip.duration)
    #expect(restored.deduplicationIdentity == clip.deduplicationIdentity)
  }

  @Test func chosenAudioKeepsItsBytesCaptionAndReply() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).m4a")
    defer { try? FileManager.default.removeItem(at: url) }
    try MediaFixtures.writeAudio(to: url)
    let attachment = try await ComposerAttachmentImporter.importInput(.file(url))
    defer { try? ComposerAttachmentImporter.cleanupTemporaryAttachment(attachment) }
    #expect(attachment.kind == .audio)
    #expect(attachment.sourceURL != url)
    #expect(try Data(contentsOf: attachment.sourceURL) == Data(contentsOf: url))
    #expect(abs((attachment.duration ?? 0) - 2) < 0.1)
    let upload = try await ComposerMediaPreparation.prepare(
      attachment: attachment, caption: "Listen", replyID: "$original")
    guard case .audio(let info) = upload.media else {
      Issue.record("Expected audio attachment")
      return
    }
    #expect(info.duration == attachment.duration)
    #expect(info.mimetype == "audio/mp4")
    #expect(upload.parameters.caption == "Listen")
    #expect(upload.parameters.inReplyTo == "$original")
  }

  @Test func audioOnlyMP4IsNotSentAsAVideo() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).m4a")
    defer { try? FileManager.default.removeItem(at: url) }
    try MediaFixtures.writeAudio(to: url)
    let audioOnly = try await ComposerAttachmentImporter.importData(
      Data(contentsOf: url), filename: "clip.mp4")
    defer { try? ComposerAttachmentImporter.cleanupTemporaryAttachment(audioOnly) }
    #expect(audioOnly.kind == .audio)
    #expect(audioOnly.mimeType == "audio/mp4")
  }

  @Test func pastedPortraitMovieIncludesUprightJPEGInSingleAndGalleryUploads() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
    defer { try? FileManager.default.removeItem(at: url) }
    try await MediaFixtures.writePortraitVideo(to: url)
    let movieData = try Data(contentsOf: url)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let item = NSPasteboardItem()
    // A readable poster listed first would win if the movie weren't preferred.
    let poster = try #require(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
        bitsPerPixel: 0)?.representation(using: .png, properties: [:]))
    item.setData(poster, forType: .png)
    item.setData(movieData, forType: .init(UTType.mpeg4Movie.identifier))
    board.writeObjects([item])
    #expect(ComposerAttachmentInputAdapter.canImportAttachments(from: board))
    let inputs = ComposerAttachmentInputAdapter.inputs(from: board)
    let attachment = try await ComposerAttachmentImporter.importInput(#require(inputs.first))
    defer { try? ComposerAttachmentImporter.cleanupTemporaryAttachment(attachment) }
    #expect(attachment.kind == .video)
    #expect(attachment.mimeType == "video/mp4")
    #expect(attachment.pixelWidth == 96)
    #expect(attachment.pixelHeight == 160)
    #expect(abs((attachment.duration ?? 0) - 2) < 0.1)
    #expect(try Data(contentsOf: attachment.sourceURL) == movieData)

    let upload = try await ComposerMediaPreparation.prepare(
      attachment: attachment, caption: "", replyID: nil)
    guard case .video(let info, .data(let jpeg, let name)) = upload.media else {
      Issue.record("Expected a video with an uploaded thumbnail")
      return
    }
    #expect(name.hasSuffix(".jpg"))
    let thumbnailImage = try #require(NSBitmapImageRep(data: jpeg))
    let top = try #require(thumbnailImage.colorAt(x: 48, y: 20)?.brightnessComponent)
    let bottom = try #require(thumbnailImage.colorAt(x: 48, y: 140)?.brightnessComponent)
    #expect(top > bottom + 0.5)
    #expect(info.thumbnailInfo?.mimetype == "image/jpeg")
    #expect(info.thumbnailInfo?.size == UInt64(jpeg.count))
    #expect(info.thumbnailInfo?.width == 96)
    #expect(info.thumbnailInfo?.height == 160)
    #expect(info.width == 96)
    #expect(info.height == 160)
    #expect(info.size == UInt64(movieData.count))
    guard
      case .video(let galleryInfo, _, _, _, _, .data(let thumbnail, _)) =
        try upload.asGalleryItemInfo
    else {
      Issue.record("Expected a video gallery item with its thumbnail")
      return
    }
    #expect(galleryInfo.thumbnailInfo == info.thumbnailInfo)
    #expect(thumbnail == jpeg)
  }

  @Test func reusedAudioRowReplacesTheVoiceTitleWaveformAndDuration() throws {
    let source = try MediaSource.fromUrl(url: "mxc://example.org/clip")
    let audio = AudioMessageContent(
      filename: "clip.m4a", caption: nil, formattedCaption: nil, source: source,
      info: AudioInfo(duration: 1, size: 12, mimetype: "audio/mp4"), audio: nil, voice: nil)
    var voice = audio
    voice.voice = UnstableVoiceContent()
    voice.audio = UnstableAudioDetailsContent(duration: 4, waveform: [0, 256, 512, 1024])
    voice.caption = String(repeating: "A voice caption. ", count: 8)
    let content = MsgLikeContent(
      kind: .message(
        content: MessageContent(
          msgType: .audio(content: voice), body: voice.filename,
          isEdited: false, mentions: nil)), inReplyTo: nil, threadRoot: nil, threadSummary: nil)
    #expect(MessageContentKind(content: content) == .audio)
    let view = MessageAudioContentView()
    #expect(view.height(for: audio, width: 200) == AudioPlayerView.rowHeight)
    #expect(view.height(for: content, width: 160) > view.height(for: content, width: 400))
    view.configure(content: content, matrixClient: nil)
    let player = try #require(view.subviews.compactMap { $0 as? AudioPlayerView }.first)
    let slider = try #require(player.subviews.compactMap { $0 as? WaveformSlider }.first)
    #expect(slider.samples == [0, 0.25, 0.5, 1])
    let labels = player.subviews.compactMap { $0 as? NSTextField }
    #expect(labels.map(\.stringValue) == [String(localized: "Voice message"), "0:04"])
    view.configure(audio: audio, matrixClient: nil)
    #expect(slider.samples.isEmpty)
    #expect(labels.map(\.stringValue) == ["clip.m4a", "0:01"])
  }

  @Test func composerFitsAtMinimumRoomWidthAndSwitchesActions() throws {
    let composer = ChatComposerContainer()
    let bar = composer.inputBar
    var actions: [String] = []
    bar.onAttach = { actions.append("attach") }
    bar.onRecord = { actions.append("record") }
    bar.onStop = { actions.append("stop") }
    bar.onDiscard = { actions.append("discard") }
    bar.onSubmit = { actions.append("submit") }
    let buttons = bar.subviews.compactMap { $0 as? NSButton }
    try #require(buttons.count == 2)
    bar.update(phase: .idle, canSend: false, enabled: true, busy: false)
    composer.frame = NSRect(x: 0, y: 0, width: 250, height: composer.height(for: 250))
    composer.layoutSubtreeIfNeeded()
    #expect(bar.editor.frame.width > 100)
    #expect(!bar.editor.frame.intersects(buttons[0].frame))
    #expect(!bar.editor.frame.intersects(buttons[1].frame))
    buttons[0].performClick(nil)
    buttons[1].performClick(nil)
    bar.update(
      phase: .recording(StubRecorder(.temporaryDirectory)), canSend: false, enabled: true,
      busy: false)
    #expect(bar.editor.isHidden)
    buttons[1].performClick(nil)
    buttons[0].performClick(nil)
    bar.update(phase: .idle, canSend: true, enabled: true, busy: false)
    buttons[1].performClick(nil)
    #expect(actions == ["attach", "record", "stop", "discard", "submit"])
    bar.update(phase: .idle, canSend: true, enabled: true, busy: true)
    #expect(!buttons[0].isEnabled)
    #expect(!buttons[1].isEnabled)
  }
}

private final class GalleryTimeline: Timeline, @unchecked Sendable {
  let handle = GalleryJoin(noHandle: .init())

  override func sendGallery(params: GalleryUploadParameters, itemInfos: [GalleryItemInfo]) throws
    -> SendGalleryJoinHandle
  {
    #expect(params.caption == "gallery")
    try #require(itemInfos.count == 2)
    guard case .video = itemInfos[0], case .audio = itemInfos[1] else {
      Issue.record("Expected gallery in selection order")
      throw CocoaError(.fileReadUnknown)
    }
    return handle
  }
}

private final class GalleryJoin: SendGalleryJoinHandle, @unchecked Sendable {
  @MainActor private(set) var joined = false
  @MainActor var result: Result<Void, CocoaError>?

  override func join() async throws { try await waitForResult() }

  @MainActor private func waitForResult() async throws {
    joined = true
    try await MediaFixtures.waitFor { self.result != nil }
    try result?.get()
  }
}
