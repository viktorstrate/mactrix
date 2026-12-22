import AVFoundation
import AppKit
import Foundation
import MatrixRustSDK
import OSLog

extension AVURLAsset {
  convenience init(attachmentURL url: URL) {
    self.init(
      url: url,
      options: [
        AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
        // A precise MP3 duration can require scanning the whole file before play.
        // Keep precise timing for Ogg voice clips, whose estimates can be far off.
        AVURLAssetPreferPreciseDurationAndTimingKey: url.pathExtension.lowercased() != "mp3",
      ])
  }
}

/// Owns the Matrix temporary file for as long as AVPlayer may read from it.
/// A row can be measured or reconfigured many times before anyone presses Play.
@MainActor
final class MediaPlayback {
  enum Source: Equatable {
    case local(URL)
    case remote(MessageDownloadAttachment, ClientProtocol)

    var isWebM: Bool {
      switch self {
      case .local(let url):
        ["webm", "weba"].contains(url.pathExtension.lowercased())
      case .remote(let attachment, _):
        attachment.mimeType == "audio/webm" || attachment.mimeType == "video/webm"
          || ["webm", "weba"].contains((attachment.filename as NSString).pathExtension.lowercased())
      }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
      switch (lhs, rhs) {
      case (.local(let a), .local(let b)): a == b
      case (.remote(let a, let first), .remote(let b, let second)):
        first === second && a.source.toJson() == b.source.toJson()
      default: false
      }
    }
  }

  enum State { case idle, loading, playing, paused, failed }

  var source: Source? {
    didSet { if oldValue != source { reset() } }
  }
  var onChange: (() -> Void)?
  /// A nil duration reports elapsed time while seeking is unavailable.
  var onProgress: ((_ time: TimeInterval, _ duration: TimeInterval?) -> Void)?
  private(set) var state = State.idle {
    didSet { if oldValue != state { onChange?() } }
  }
  private(set) var player: AVPlayer?
  weak var host: NSView?
  private let isVideo: Bool
  private var webPlayer: WebMPlayer?
  private static weak var current: MediaPlayback?
  private var fileHandle: MediaFileHandle?
  private var download: Task<Void, Never>?
  private var statusObservation: NSKeyValueObservation?
  private var rateObservation: NSKeyValueObservation?
  private var timeObserver: Any?
  private var notificationObservers: [NSObjectProtocol] = []

  init(isVideo: Bool = false) {
    self.isVideo = isVideo
  }

  static func pauseCurrent() {
    current?.pause()
  }

  private func becomeCurrent() {
    if Self.current !== self {
      Self.pauseCurrent()
      Self.current = self
    }
  }

  func togglePlayback() {
    switch state {
    case .loading, .playing: pause()
    default: play()
    }
  }

  func play() {
    guard let source, state != .loading else { return }
    becomeCurrent()
    if let webPlayer {
      webPlayer.play()
      return
    }
    if let player {
      player.play()
      return
    }

    state = .loading
    // The Rust SDK keeps fetching after Swift task cancellation. A second Play on
    // the same row can join that request. Changing the source still resets it.
    guard download == nil else { return }
    download = Task { [weak self] in
      guard !Task.isCancelled else { return }
      defer { if !Task.isCancelled { self?.download = nil } }
      guard self?.state == .loading else { return }
      do {
        let handle: MediaFileHandle?
        let url: URL
        switch source {
        case .local(let local):
          handle = nil
          url = local
        case .remote(let attachment, let client):
          let file = try await attachment.mediaFile(using: client)
          url = URL(filePath: try file.path(), directoryHint: .notDirectory)
          handle = file
        }
        guard !Task.isCancelled, let self, self.state == .loading else { return }
        self.fileHandle = handle
        if source.isWebM, let host = self.host {
          self.webPlayer = try WebMPlayer(url: url, host: host, video: self.isVideo) {
            [weak self] event in
            self?.handleWebEvent(event)
          }
        } else {
          self.prepare(url: url)
        }
      } catch {
        guard !Task.isCancelled, self?.state == .loading else { return }
        Logger.viewCycle.error("Media download failed: \(error)")
        self?.fail()
      }
    }
  }

  func pause() {
    if download != nil {
      state = .idle
      if Self.current === self { Self.current = nil }
    } else if state == .loading {
      reset()
    } else {
      player?.pause()
      webPlayer?.pause()
    }
  }

  func seek(to fraction: Double) {
    guard fraction.isFinite else { return }
    let fraction = min(1, max(0, fraction))
    if let webPlayer {
      webPlayer.seek(to: fraction)
      return
    }
    guard let player, let duration = player.currentItem?.duration.seconds,
      duration.isFinite, duration > 0
    else { return }
    let time = CMTime(seconds: fraction * duration, preferredTimescale: 600)
    player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
  }

  private func handleWebEvent(_ event: WebMPlayer.Event) {
    switch event {
    case .playing:
      becomeCurrent()
      state = .playing
    case .paused: state = .paused
    case .failed: fail()
    case .progress(let position, let duration): onProgress?(position, duration)
    }
  }

  private func prepare(url: URL) {
    let asset = AVURLAsset(attachmentURL: url)
    let item = AVPlayerItem(asset: asset)
    let player = AVPlayer()
    self.player = player
    statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
      Task { @MainActor in
        guard let self, self.player?.currentItem === item else { return }
        switch item.status {
        case .readyToPlay:
          if self.state == .loading { self.player?.play() }
        case .failed: self.fail()
        default: break
        }
      }
    }
    // AVPlayerView also changes the rate through its own transport controls.
    rateObservation = player.observe(\.rate, options: [.new]) { [weak self] player, _ in
      Task { @MainActor in
        guard let self, self.player === player else { return }
        if player.rate != 0 {
          self.becomeCurrent()
          self.state = .playing
        } else if self.state == .playing {
          self.state = .paused
        }
      }
    }
    if onProgress != nil {
      timeObserver = player.addPeriodicTimeObserver(
        forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main
      ) { [weak self, weak player] time in
        MainActor.assumeIsolated {
          guard let self, let player, self.player === player, time.seconds.isFinite
          else { return }
          let duration = (player.currentItem?.duration.seconds).flatMap {
            $0.isFinite && $0 > 0 ? $0 : nil
          }
          self.onProgress?(time.seconds, duration)
        }
      }
    }
    for name in [
      AVPlayerItem.didPlayToEndTimeNotification, AVPlayerItem.failedToPlayToEndTimeNotification,
    ] {
      let observer = NotificationCenter.default.addObserver(
        forName: name, object: item, queue: .main
      ) { [weak self, weak item] _ in
        MainActor.assumeIsolated {
          guard let self, let item, self.player?.currentItem === item else { return }
          if name == AVPlayerItem.didPlayToEndTimeNotification {
            self.player?.pause()
            self.player?.seek(to: .zero)
            self.state = .paused
          } else {
            self.fail()
          }
        }
      }
      notificationObservers.append(observer)
    }
    player.replaceCurrentItem(with: item)
  }

  private func fail() {
    if let error = player?.currentItem?.error {
      Logger.viewCycle.error("Media playback failed: \(error)")
    }
    releasePlayer()
    state = .failed
  }

  func reset() {
    releasePlayer()
    state = .idle
  }

  private func releasePlayer() {
    webPlayer = nil
    download?.cancel()
    download = nil
    statusObservation = nil
    rateObservation = nil
    if let timeObserver { player?.removeTimeObserver(timeObserver) }
    timeObserver = nil
    for observer in notificationObservers { NotificationCenter.default.removeObserver(observer) }
    notificationObservers.removeAll()
    player?.pause()
    player?.replaceCurrentItem(with: nil)
    player = nil
    fileHandle = nil
    if Self.current === self { Self.current = nil }
  }

  isolated deinit { releasePlayer() }
}
