import AVKit
import AppKit
import MatrixIntegration
import MatrixRustSDK
import OSLog
import Utils

/// A retained video player, thumbnail, and optional caption for a reusable message row.
final class MessageVideoContentView: NSView, MessageContentRowView {
  var handleMatrixUri: ((MatrixUriScheme) -> Bool)? {
    didSet { captionView.handleMatrixUri = handleMatrixUri }
  }
  var onSelectRequest: (() -> Void)? {
    didSet { captionView.onSelectRequest = onSelectRequest }
  }

  var onArrowKey: ((TimelineSelectionDirection) -> Void)? {
    didSet { captionView.onArrowKey = onArrowKey }
  }

  private let mediaView = NSView()
  private let thumbnailView = NSImageView()
  private let playButton = NSButton()
  private let playback = MediaPlayback(isVideo: true)
  private var playerView: AVPlayerView?
  private let spinner = NSProgressIndicator()
  private let errorLabel = NSTextField(labelWithString: "")
  private let durationLabel = NSTextField(labelWithString: "")
  private let captionView = MessageTextContentView()
  private var mediaWidthConstraint: NSLayoutConstraint!
  private var mediaHeightConstraint: NSLayoutConstraint!
  private var mediaBottomConstraint: NSLayoutConstraint!
  private var captionBottomConstraint: NSLayoutConstraint!
  private var videoContent: VideoMessageContent?
  private var thumbnailURL: String?
  private var thumbnailTask: Task<Void, Never>?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)

    mediaView.wantsLayer = true
    mediaView.layer?.backgroundColor = NSColor.darkGray.cgColor
    mediaView.layer?.cornerRadius = 6
    mediaView.layer?.masksToBounds = true
    thumbnailView.imageScaling = .scaleProportionallyUpOrDown

    playButton.isBordered = false
    playButton.imagePosition = .imageOnly
    playButton.contentTintColor = .white
    // Keep the white play symbol legible over light poster frames.
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.7)
    shadow.shadowBlurRadius = 5
    shadow.shadowOffset = .zero
    playButton.shadow = shadow
    playButton.target = self
    playButton.action = #selector(playVideo)
    playback.host = mediaView
    playback.onChange = { [weak self] in self?.updateControls() }

    spinner.style = .spinning
    spinner.controlSize = .small
    spinner.isDisplayedWhenStopped = false
    errorLabel.textColor = .white
    errorLabel.alignment = .center
    errorLabel.stringValue = String(localized: "Couldn’t play video")
    errorLabel.lineBreakMode = .byTruncatingTail
    errorLabel.isHidden = true
    durationLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    durationLabel.alignment = .center
    durationLabel.textColor = .white
    for label in [durationLabel, errorLabel] {
      label.wantsLayer = true
      label.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor
      label.layer?.cornerRadius = 4
    }

    for view in [mediaView, captionView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }
    for view in [thumbnailView, spinner, errorLabel, durationLabel, playButton] {
      view.translatesAutoresizingMaskIntoConstraints = false
      mediaView.addSubview(view)
    }

    mediaWidthConstraint = mediaView.widthAnchor.constraint(equalToConstant: 300)
    mediaHeightConstraint = mediaView.heightAnchor.constraint(equalToConstant: 300)
    mediaBottomConstraint = mediaView.bottomAnchor.constraint(equalTo: bottomAnchor)
    captionBottomConstraint = captionView.bottomAnchor.constraint(equalTo: bottomAnchor)
    mediaBottomConstraint.priority = .init(999)
    captionBottomConstraint.priority = .init(999)
    NSLayoutConstraint.activate([
      mediaView.leadingAnchor.constraint(equalTo: leadingAnchor),
      mediaView.topAnchor.constraint(equalTo: topAnchor),
      mediaWidthConstraint,
      mediaHeightConstraint,
      thumbnailView.leadingAnchor.constraint(equalTo: mediaView.leadingAnchor),
      thumbnailView.trailingAnchor.constraint(equalTo: mediaView.trailingAnchor),
      thumbnailView.topAnchor.constraint(equalTo: mediaView.topAnchor),
      thumbnailView.bottomAnchor.constraint(equalTo: mediaView.bottomAnchor),
      playButton.leadingAnchor.constraint(equalTo: mediaView.leadingAnchor),
      playButton.trailingAnchor.constraint(equalTo: mediaView.trailingAnchor),
      playButton.topAnchor.constraint(equalTo: mediaView.topAnchor),
      playButton.bottomAnchor.constraint(equalTo: mediaView.bottomAnchor),
      spinner.centerXAnchor.constraint(equalTo: mediaView.centerXAnchor),
      spinner.centerYAnchor.constraint(equalTo: mediaView.centerYAnchor),
      errorLabel.leadingAnchor.constraint(equalTo: mediaView.leadingAnchor),
      errorLabel.trailingAnchor.constraint(equalTo: mediaView.trailingAnchor),
      errorLabel.bottomAnchor.constraint(equalTo: mediaView.bottomAnchor),
      durationLabel.bottomAnchor.constraint(equalTo: mediaView.bottomAnchor, constant: -6),
      durationLabel.trailingAnchor.constraint(equalTo: mediaView.trailingAnchor, constant: -6),
      captionView.leadingAnchor.constraint(equalTo: leadingAnchor),
      captionView.trailingAnchor.constraint(equalTo: trailingAnchor),
      captionView.topAnchor.constraint(equalTo: mediaView.bottomAnchor, constant: 10),
    ])
  }

  static func supports(content: MsgLikeContent) -> Bool {
    guard case .message(let message) = content.kind else { return false }
    if case .video = message.msgType {
      return true
    }
    return false
  }

  func configure(content: MsgLikeContent, matrixClient: MatrixClient?) {
    guard case .message(let message) = content.kind,
      case .video(let video) = message.msgType
    else { return }

    configure(video: video, matrixClient: matrixClient)
  }

  func configure(video: VideoMessageContent, matrixClient: MatrixClient?) {
    videoContent = video
    playback.source = matrixClient?.client.map { .remote(MessageDownloadAttachment(video), $0) }
    durationLabel.stringValue = " \(MediaDuration.length(video.info?.duration)) "
    updateControls()
    let hasCaption =
      captionView.isEditing || video.caption?.isEmpty == false || video.formattedCaption != nil
    captionView.isHidden = !hasCaption
    captionView.configureCaption(
      video.caption, formatted: video.formattedCaption, matrixClient: matrixClient)
    mediaBottomConstraint.isActive = !hasCaption
    captionBottomConstraint.isActive = hasCaption
    if bounds.width > 0 {
      updateMediaSize(for: video, width: bounds.width)
    }

    updateThumbnail(video.info?.thumbnailSource, from: matrixClient)
  }

  func configureEditing(_ state: MessageEditState?) {
    captionView.configureEditing(state)
    let hasCaption =
      state != nil || videoContent?.caption?.isEmpty == false
      || videoContent?.formattedCaption != nil
    mediaBottomConstraint.isActive = false
    captionBottomConstraint.isActive = false
    captionView.isHidden = !hasCaption
    mediaBottomConstraint.isActive = !hasCaption
    captionBottomConstraint.isActive = hasCaption
    needsLayout = true
  }

  override func layout() {
    if let videoContent, bounds.width > 0 {
      updateMediaSize(for: videoContent, width: bounds.width)
    }
    super.layout()
  }

  func height(for content: MsgLikeContent, width: CGFloat) -> CGFloat {
    guard case .message(let message) = content.kind,
      case .video(let video) = message.msgType
    else { return 0 }
    return height(for: video, width: width)
  }

  func height(for video: VideoMessageContent, width: CGFloat) -> CGFloat {
    let mediaHeight = Self.mediaSize(for: video, width: width).height
    guard captionView.isEditing || video.caption?.isEmpty == false || video.formattedCaption != nil
    else {
      return mediaHeight
    }
    return mediaHeight + 10
      + ceil(
        captionView.height(
          forCaption: video.caption, formatted: video.formattedCaption, width: width))
  }

  private func updateMediaSize(for video: VideoMessageContent, width: CGFloat) {
    let size = Self.mediaSize(for: video, width: width)
    if mediaWidthConstraint.constant != size.width {
      mediaWidthConstraint.constant = size.width
    }
    if mediaHeightConstraint.constant != size.height {
      mediaHeightConstraint.constant = size.height
    }
  }

  private static func mediaSize(for video: VideoMessageContent, width: CGFloat) -> CGSize {
    guard let info = video.info, let pixelWidth = info.width, let pixelHeight = info.height,
      pixelWidth > 0, pixelHeight > 0
    else {
      let side = min(width, 300)
      return CGSize(width: side, height: side)
    }
    let ratio = CGFloat(pixelWidth) / CGFloat(pixelHeight)
    let mediaWidth = min(width, CGFloat(pixelWidth), 300 * ratio)
    return CGSize(width: mediaWidth, height: mediaWidth / ratio)
  }

  private func updateThumbnail(_ source: MediaSource?, from client: MatrixClient?) {
    let url = source?.url()
    guard thumbnailURL != url else { return }
    thumbnailTask?.cancel()
    thumbnailTask = nil
    thumbnailURL = nil
    thumbnailView.image = nil
    guard let source, let url, let client, let sdk = client.client else { return }
    thumbnailURL = url
    if let cached = client.cachedImage(matrixUrl: url, size: nil) {
      thumbnailView.image = cached
      return
    }
    thumbnailTask = Task { [weak self] in
      do {
        try Task.checkCancellation()
        let data = try await sdk.getMediaContent(
          mediaSource: source, progressWatcher: nil)
        try Task.checkCancellation()
        let image = try await data.toOrientedImage(contentType: data.computeMimeType())
        try Task.checkCancellation()
        MatrixClient.setCachedImage(image, forKey: NSString(string: url))
        guard let self, self.thumbnailURL == url else { return }
        self.thumbnailView.image = image
        self.thumbnailTask = nil
      } catch is CancellationError {
        return
      } catch {
        guard let self, !Task.isCancelled, self.thumbnailURL == url else { return }
        Logger.viewCycle.error("Failed to load video thumbnail: \(error)")
        self.thumbnailTask = nil
      }
    }
  }

  @objc private func playVideo() { playback.togglePlayback() }

  private func updateControls() {
    let ready = playback.state == .playing || playback.state == .paused
    let failed = playback.state == .failed
    playButton.isHidden = ready
    playButton.isEnabled = playback.source != nil
    errorLabel.isHidden = !failed
    durationLabel.isHidden = ready || failed || videoContent?.info?.duration == nil
    if ready, playback.player != nil {
      let view = preparePlayerView()
      if view.player !== playback.player { view.player = playback.player }
      view.isHidden = false
    } else {
      playerView?.player = nil
      playerView?.isHidden = true
    }
    let label: String
    if playback.state == .loading {
      label = String(localized: "Cancel playback")
      playButton.image = nil
      spinner.startAnimation(nil)
    } else {
      spinner.stopAnimation(nil)
      label = failed ? String(localized: "Retry video playback") : String(localized: "Play video")
      playButton.image = NSImage(
        systemSymbolName: failed ? "arrow.clockwise.circle.fill" : "play.circle.fill",
        accessibilityDescription: label)?
        .withSymbolConfiguration(.init(pointSize: 36, weight: .regular))
    }
    playButton.toolTip = label
    playButton.setAccessibilityLabel(label)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { playback.reset() }
  }

  private func preparePlayerView() -> AVPlayerView {
    if let playerView {
      return playerView
    }

    let view = AVPlayerView(frame: mediaView.bounds)
    view.allowsPictureInPicturePlayback = true
    view.showsFullScreenToggleButton = true
    view.showsSharingServiceButton = true
    view.translatesAutoresizingMaskIntoConstraints = false
    mediaView.addSubview(view, positioned: .above, relativeTo: thumbnailView)
    NSLayoutConstraint.activate([
      view.leadingAnchor.constraint(equalTo: mediaView.leadingAnchor),
      view.trailingAnchor.constraint(equalTo: mediaView.trailingAnchor),
      view.topAnchor.constraint(equalTo: mediaView.topAnchor),
      view.bottomAnchor.constraint(equalTo: mediaView.bottomAnchor),
    ])
    playerView = view
    return view
  }

  func resetMedia() {
    thumbnailTask?.cancel()
    thumbnailTask = nil
    playback.source = nil
    thumbnailURL = nil
    videoContent = nil
    thumbnailView.image = nil
  }

  deinit { thumbnailTask?.cancel() }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}
