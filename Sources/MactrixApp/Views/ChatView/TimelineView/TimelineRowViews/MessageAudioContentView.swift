import AppKit
import MatrixIntegration
import MatrixRustSDK
import Utils

final class MessageAudioContentView: NSView, MessageContentRowView {
  var handleMatrixUri: ((MatrixUriScheme) -> Bool)? {
    didSet { captionView.handleMatrixUri = handleMatrixUri }
  }
  var onSelectRequest: (() -> Void)? {
    didSet { captionView.onSelectRequest = onSelectRequest }
  }
  var onArrowKey: ((TimelineSelectionDirection) -> Void)? {
    didSet { captionView.onArrowKey = onArrowKey }
  }

  private let playerView = AudioPlayerView()
  private let captionView = MessageTextContentView()
  private var hasCaption = false
  private lazy var playerHeight = playerView.heightAnchor.constraint(
    equalToConstant: AudioPlayerView.rowHeight)
  private lazy var playerBottom = playerView.bottomAnchor.constraint(equalTo: bottomAnchor)
  private lazy var captionBottom = captionView.bottomAnchor.constraint(equalTo: bottomAnchor)

  override init(frame: NSRect) {
    super.init(frame: frame)
    for view in [playerView, captionView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }
    playerBottom.priority = .init(999)
    captionBottom.priority = .init(999)
    NSLayoutConstraint.activate([
      playerView.leadingAnchor.constraint(equalTo: leadingAnchor),
      playerView.trailingAnchor.constraint(equalTo: trailingAnchor),
      playerView.topAnchor.constraint(equalTo: topAnchor),
      playerHeight,
      captionView.leadingAnchor.constraint(equalTo: leadingAnchor),
      captionView.trailingAnchor.constraint(equalTo: trailingAnchor),
      captionView.topAnchor.constraint(equalTo: playerView.bottomAnchor, constant: 10),
    ])
  }

  func configure(content: MsgLikeContent, matrixClient: MatrixClient?) {
    guard case .message(let message) = content.kind, case .audio(let audio) = message.msgType
    else { return }
    configure(audio: audio, matrixClient: matrixClient)
  }

  func configure(audio: AudioMessageContent, matrixClient: MatrixClient?) {
    let source = matrixClient?.client.map {
      MediaPlayback.Source.remote(MessageDownloadAttachment(audio), $0)
    }
    playerHeight.constant = AudioPlayerView.rowHeight
    playerView.configure(
      source: source,
      title: audio.voice == nil ? audio.filename : String(localized: "Voice message"),
      duration: audio.audio?.duration ?? audio.info?.duration,
      waveform: AudioWaveform.received(audio.audio?.waveform ?? []))
    hasCaption = audio.caption?.isEmpty == false || audio.formattedCaption != nil
    captionView.configureCaption(
      audio.caption, formatted: audio.formattedCaption, matrixClient: matrixClient)
    updateCaption()
  }

  func configureEditing(_ state: MessageEditState?) {
    captionView.configureEditing(state)
    updateCaption()
  }

  private func updateCaption() {
    captionView.isHidden = !hasCaption && !captionView.isEditing
    playerBottom.isActive = captionView.isHidden
    captionBottom.isActive = !captionView.isHidden
  }

  func height(for content: MsgLikeContent, width: CGFloat) -> CGFloat {
    guard case .message(let message) = content.kind, case .audio(let audio) = message.msgType
    else { return 0 }
    return height(for: audio, width: width)
  }

  func height(for audio: AudioMessageContent, width: CGFloat) -> CGFloat {
    guard captionView.isEditing || audio.caption?.isEmpty == false || audio.formattedCaption != nil
    else { return AudioPlayerView.rowHeight }
    return AudioPlayerView.rowHeight + 10
      + ceil(
        captionView.height(
          forCaption: audio.caption, formatted: audio.formattedCaption, width: width))
  }

  func resetMedia() {
    playerView.playback.source = nil
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
