import AppKit
import MatrixRustSDK
import Testing

@testable import MactrixApp

// Playback and recording share one active audio session across windows.
@MainActor @Suite(.serialized)
struct MediaSessionTests {
  @Test func timelineUpdatesBeforeWindowAttachmentReleaseTheTable() async throws {
    weak var table: TimelineTableView?
    autoreleasepool {
      let view = TimelineTableView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
      view.addTableColumn(NSTableColumn())
      view.setCellProvider { _, _, _, _ in AudioPlayerView() }
      view.applyRowIDs(["voice"])
      view.applyRowIDs(["spinner", "voice"])
      view.layoutSubtreeIfNeeded()
      table = view
    }
    try await MediaFixtures.waitFor { table == nil }
  }

  @Test func unknownDurationShowsElapsedTimeWithoutEnablingSeeking() throws {
    let view = AudioPlayerView(frame: NSRect(x: 0, y: 0, width: 400, height: 40))
    view.configure(
      source: .local(URL(fileURLWithPath: "/tmp/voice.webm")), title: nil,
      duration: 10, waveform: [0.2])
    let slider = try #require(view.subviews.compactMap { $0 as? WaveformSlider }.first)
    let time = try #require(view.subviews.compactMap { $0 as? NSTextField }.first { !$0.isHidden })
    view.playback.onProgress?(1, nil)
    #expect(time.stringValue == "0:01")
    #expect(!slider.isEnabled)
    view.playback.onProgress?(2, 10)
    #expect(slider.isEnabled)
    #expect(slider.doubleValue == 0.2)
    view.playback.onProgress?(3, nil)
    #expect(!slider.isEnabled)
  }

  @Test func failedVoicePreviewShowsAnErrorAndKeepsRetryAvailable() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).m4a")
    defer { try? FileManager.default.removeItem(at: url) }
    try Data("invalid".utf8).write(to: url)
    let preview = AudioPlayerView(frame: NSRect(x: 0, y: 0, width: 400, height: 40))
    preview.configure(source: .local(url), title: nil, duration: 5, waveform: [0.2])
    preview.playback.play()
    try await MediaFixtures.waitFor { preview.playback.state == .failed }
    preview.layoutSubtreeIfNeeded()
    let label = try #require(
      preview.subviews.compactMap { $0 as? NSTextField }.first { !$0.isHidden })
    #expect(label.stringValue == String(localized: "Couldn’t play audio"))
    #expect(label.frame.width >= label.intrinsicContentSize.width)
    let slider = try #require(preview.subviews.compactMap { $0 as? WaveformSlider }.first)
    #expect(slider.isHidden)
    try MediaFixtures.writeAudio(to: url)
    let retry = try #require(preview.subviews.compactMap { $0 as? NSButton }.first)
    _ = retry.sendAction(retry.action, to: retry.target)
    try await MediaFixtures.waitFor { preview.playback.state == .playing && slider.isEnabled }
    #expect(!slider.isHidden)
    #expect(label.isHidden)
    preview.playback.reset()
  }

  @Test func retryingPlaybackReusesTheInFlightDownload() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).m4a")
    defer { try? FileManager.default.removeItem(at: url) }
    try MediaFixtures.writeAudio(to: url)
    let client = DelayedMediaClient(noHandle: .init())
    let playback = MediaPlayback()
    playback.source = try client.clip("clip")
    playback.play()
    try await MediaFixtures.waitFor { client.requests == 1 }
    playback.pause()
    #expect(playback.state == .idle)
    playback.play()
    #expect(playback.state == .loading)
    client.complete(with: url)
    try await MediaFixtures.waitFor { playback.state == .playing }
    #expect(client.requests == 1)
    #expect(client.handle != nil)
    playback.reset()
    try await MediaFixtures.waitFor { client.handle == nil }
  }

  @Test func oneClickStartsAudioDuringTimelinePagination() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).m4a")
    defer { try? FileManager.default.removeItem(at: url) }
    try MediaFixtures.writeAudio(to: url)
    let frame = NSRect(x: 0, y: 0, width: 500, height: 300)
    let window = NSWindow(
      contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let scroll = NSScrollView(frame: frame)
    window.contentView = scroll
    let table = TimelineTableView(frame: frame)
    table.addTableColumn(NSTableColumn())
    table.headerView = nil
    table.rowHeight = AudioPlayerView.rowHeight
    table.usesAutomaticRowHeights = false
    table.setCellProvider { table, _, _, id in
      guard id == "voice" else { return NSView() }
      let key = NSUserInterfaceItemIdentifier("audio")
      let view =
        table.makeView(withIdentifier: key, owner: nil) as? AudioPlayerView ?? AudioPlayerView()
      view.identifier = key
      view.configure(source: .local(url), title: "Voice", duration: 2, waveform: [0.5])
      return view
    }
    scroll.documentView = TimelineDocumentView(tableView: table, allowsBottomFollowing: true)
    func update(_ ids: [String]) {
      table.withBottomFollowing { table.applyRowIDs(ids) }
      scroll.layoutSubtreeIfNeeded()
    }
    update(["voice", "typing"])
    let view = try #require(
      table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? AudioPlayerView)
    let button = try #require(view.subviews.compactMap { $0 as? NSButton }.first)
    _ = button.sendAction(button.action, to: button.target)
    #expect(view.playback.state == .loading)

    update(["spinner", "voice", "typing"])
    #expect(view.playback.state == .loading)
    try await MediaFixtures.waitFor { view.playback.state == .playing }
    let player = try #require(view.playback.player)
    let history = (0..<100).map(String.init)
    update(history + ["voice", "reply", "typing"])
    table.reloadData(forRowIndexes: [history.count], columnIndexes: [0])
    let now = table.view(atColumn: 0, row: history.count, makeIfNecessary: true)
    #expect(now === view)
    #expect(view.playback.player === player)
    #expect(view.playback.state == .playing)

    update(history + ["reply", "typing"])
    try await MediaFixtures.waitFor { view.playback.state == .idle }
    #expect(view.playback.player == nil)
  }

  @Test func clickingTheAudioSpinnerCancelsThePendingLoad() throws {
    let view = AudioPlayerView(frame: NSRect(x: 0, y: 0, width: 280, height: 48))
    view.configure(
      source: .local(FileManager.default.temporaryDirectory.appendingPathComponent("clip.m4a")),
      title: "clip.m4a", duration: 5, waveform: [])
    view.layoutSubtreeIfNeeded()
    let button = try #require(view.subviews.compactMap { $0 as? NSButton }.first)
    let spinner = try #require(view.subviews.compactMap { $0 as? NSProgressIndicator }.first)
    view.playback.play()
    #expect(view.playback.state == .loading)
    let center = NSPoint(x: spinner.frame.midX, y: spinner.frame.midY)
    #expect(view.hitTest(center) === button)
    _ = button.sendAction(button.action, to: button.target)
    #expect(view.playback.state == .idle)
    #expect(view.playback.player == nil)
  }

  @Test func playPauseSeekReplayAndReleaseFiles() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).m4a")
    defer { try? FileManager.default.removeItem(at: url) }
    try MediaFixtures.writeAudio(to: url)
    let playback = MediaPlayback()
    playback.source = .local(url)
    var position = 0.0
    playback.onProgress = { time, _ in position = time }
    #expect(playback.player == nil)
    playback.play()
    try await MediaFixtures.waitFor { playback.state == .playing && position > 0 }
    playback.pause()
    // The clip also reports .paused when it ends, so check the player before that can happen.
    #expect(playback.player?.rate == 0)
    try await MediaFixtures.waitFor { playback.state == .paused }
    #expect(position > 0)
    playback.seek(to: 0.8)
    try await MediaFixtures.waitFor { position >= 1.5 }
    playback.play()
    try await MediaFixtures.waitFor { playback.state == .paused && position == 0 }
    playback.play()
    try await MediaFixtures.waitFor { playback.state == .playing && position > 0 }
    playback.source = nil
    #expect(playback.player == nil)
    #expect(playback.state == .idle)
  }

  @Test func reusedRowIgnoresThePreviousDownload() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).m4a")
    defer { try? FileManager.default.removeItem(at: url) }
    try MediaFixtures.writeAudio(to: url)
    let client = DelayedMediaClient(noHandle: .init())
    let playback = MediaPlayback()
    playback.source = try client.clip("first")
    playback.play()
    try await MediaFixtures.waitFor { client.requests == 1 }
    playback.source = try client.clip("second")
    playback.play()
    try await MediaFixtures.waitFor { client.requests == 2 }

    client.complete(with: url)
    try await MediaFixtures.waitFor { client.delivered == 1 && client.handle == nil }
    #expect(playback.state == .loading)
    #expect(playback.player == nil)

    client.complete(with: url)
    try await MediaFixtures.waitFor { playback.state == .playing }
    playback.reset()
  }
}

/// Like the SDK, a pending fetch can finish after the caller cancels playback.
private final class DelayedMediaClient: Client, @unchecked Sendable {
  @MainActor private(set) var requests = 0
  @MainActor private(set) var delivered = 0
  @MainActor private(set) weak var handle: MediaFileHandle?
  @MainActor private var pending: [CheckedContinuation<URL, Never>] = []

  @MainActor func clip(_ id: String) throws -> MediaPlayback.Source {
    let audio = AudioMessageContent(
      filename: "clip.m4a", caption: nil, formattedCaption: nil,
      source: try MediaSource.fromUrl(url: "mxc://example.org/\(id)"),
      info: AudioInfo(duration: 2, size: nil, mimetype: "audio/mp4"), audio: nil, voice: nil)
    return .remote(MessageDownloadAttachment(audio), self)
  }

  /// Finishes the oldest request.
  @MainActor func complete(with url: URL) { pending.removeFirst().resume(returning: url) }

  override func getMediaFile(
    mediaSource: MediaSource, filename: String?, mimeType: String, useCache: Bool,
    tempDir: String?, progressWatcher: ProgressWatcher?
  ) async throws -> MediaFileHandle {
    await waitForFile()
  }

  @MainActor private func waitForFile() async -> MediaFileHandle {
    requests += 1
    let file = TestMediaFile(await withCheckedContinuation { pending.append($0) })
    handle = file
    delivered += 1
    return file
  }
}

private final class TestMediaFile: MediaFileHandle, @unchecked Sendable {
  private let url: URL

  init(_ url: URL) {
    self.url = url
    super.init(noHandle: .init())
  }

  required init(unsafeFromHandle handle: UInt64) { fatalError() }
  override func path() throws -> String { url.path }
}
