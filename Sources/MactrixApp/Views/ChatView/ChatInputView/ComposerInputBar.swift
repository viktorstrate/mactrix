import AppKit

/// The two edge buttons keep their positions as the editor switches to recording and review.
final class ComposerInputBar: NSView {
  private static let buttonWidth: CGFloat = 40
  let editor = ComposerMentionTextView()
  let preview = AudioPlayerView()
  private let leadingButton = NSButton()
  private let trailingButton = NSButton()
  private let status = NSTextField(labelWithString: "")
  private let levels = RecordingWaveformView()
  private var lastRecordingSecond: TimeInterval?
  private let spinner = NSProgressIndicator()
  private var leadingAction: (() -> Void)?
  private var trailingAction: (() -> Void)?

  var onAttach: (() -> Void)?
  var onRecord: (() -> Void)?
  var onStop: (() -> Void)?
  var onDiscard: (() -> Void)?
  var onSubmit: (() -> Void)?

  override init(frame: NSRect) {
    super.init(frame: frame)
    for button in [leadingButton, trailingButton] {
      button.isBordered = false
      button.imagePosition = .imageOnly
      button.target = self
      button.action = #selector(performAction(_:))
    }
    preview.isHidden = true
    levels.clipsToBounds = true
    levels.isHidden = true
    levels.setAccessibilityElement(false)
    status.isHidden = true
    status.lineBreakMode = .byTruncatingTail
    status.maximumNumberOfLines = 1
    spinner.style = .spinning
    spinner.isDisplayedWhenStopped = false
    spinner.controlSize = .small
    for view in [editor, leadingButton, trailingButton, preview, levels, status, spinner] {
      addSubview(view)
    }
  }

  func update(phase: VoiceRecordingSession.Phase, canSend: Bool, enabled: Bool, busy: Bool) {
    let wasRecording = !levels.isHidden
    // Hiding the field even briefly would resign first responder on every keystroke.
    if case .idle = phase { editor.isHidden = false } else { editor.isHidden = true }
    if case .review = phase { preview.isHidden = false } else { preview.isHidden = true }
    status.isHidden = true
    if case .recording = phase { levels.isHidden = false } else { levels.isHidden = true }
    leadingAction = onDiscard
    trailingAction = nil
    if editor.isHidden {
      configure(leadingButton, "trash", String(localized: "Discard recording"), color: .systemRed)
    }
    leadingButton.isEnabled = (enabled || editor.isHidden) && !busy
    var loading = busy

    switch phase {
    case .idle:
      leadingAction = onAttach
      configure(leadingButton, "paperclip", String(localized: "Attach files"))
      if canSend {
        trailingAction = onSubmit
        configure(
          trailingButton, "arrow.up.circle.fill", String(localized: "Send message"),
          color: .controlAccentColor, size: 22)
      } else {
        trailingAction = onRecord
        configure(trailingButton, "mic", String(localized: "Record voice message"))
      }
    case .requestingPermission, .preparing:
      status.isHidden = false
      status.font = .systemFont(ofSize: 12)
      status.textColor = .secondaryLabelColor
      if case .requestingPermission = phase {
        status.stringValue = String(localized: "Microphone access…")
      } else {
        status.stringValue = String(localized: "Preparing audio…")
      }
      status.setAccessibilityLabel(status.stringValue)
      loading = true
    case .recording:
      status.isHidden = false
      status.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
      status.textColor = .systemRed
      if !wasRecording {
        lastRecordingSecond = nil
        status.setAccessibilityLabel(String(localized: "Recording"))
        updateLevel(time: 0, level: 0)
      }
      trailingAction = onStop
      configure(
        trailingButton, "stop.circle.fill", String(localized: "Stop recording"),
        color: .systemRed, size: 22)
    case .review(let message):
      preview.configure(
        source: busy ? nil : .local(message.attachment.sourceURL), title: nil,
        duration: message.attachment.duration, waveform: message.waveform)
      trailingAction = onSubmit
      configure(
        trailingButton, "arrow.up.circle.fill", String(localized: "Send voice message"),
        color: .controlAccentColor, size: 22)
    }

    if preview.isHidden { preview.playback.source = nil }
    trailingButton.isHidden = loading
    trailingButton.isEnabled = (enabled || !levels.isHidden) && !loading
    if loading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    needsLayout = true
  }

  func updateLevel(time: TimeInterval, level: Float) {
    levels.inputLevel = CGFloat(level)
    let second = time.rounded(.down)
    guard second != lastRecordingSecond else { return }
    lastRecordingSecond = second
    status.stringValue = "● " + MediaDuration.text(second)
    needsLayout = true
  }

  private func configure(
    _ button: NSButton, _ symbol: String, _ label: String,
    color: NSColor = .secondaryLabelColor, size: CGFloat = 16
  ) {
    button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
      .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
    button.contentTintColor = color
    button.toolTip = label
    button.setAccessibilityLabel(label)
  }

  @objc private func performAction(_ sender: NSButton) {
    if sender === leadingButton { leadingAction?() } else { trailingAction?() }
  }

  override var acceptsFirstResponder: Bool { editor.isHidden }

  override func keyDown(with event: NSEvent) {
    guard editor.isHidden,
      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
    else {
      super.keyDown(with: event)
      return
    }
    if event.charactersIgnoringModifiers == "\u{1b}", leadingButton.isEnabled {
      onDiscard?()
    } else if event.specialKey == .enter || event.specialKey == .carriageReturn,
      !preview.isHidden, trailingButton.isEnabled
    {
      onSubmit?()
    } else {
      super.keyDown(with: event)
    }
  }

  func height(for width: CGFloat) -> CGFloat {
    let editorWidth = max(1, width - 2 * Self.buttonWidth)
    return editor.isHidden ? 40 : max(40, editor.height(for: editorWidth))
  }

  override func layout() {
    super.layout()
    let button = Self.buttonWidth
    let content = NSRect(
      x: button, y: 0, width: max(0, bounds.width - 2 * button), height: bounds.height)
    leadingButton.frame = NSRect(x: 0, y: 0, width: button, height: 40)
    trailingButton.frame = NSRect(x: content.maxX, y: 0, width: button, height: 40)
    spinner.frame = NSRect(x: trailingButton.frame.midX - 8, y: 12, width: 16, height: 16)
    if !editor.isHidden {
      let height = editor.height(for: content.width)
      editor.frame = NSRect(
        x: button, y: max(0, (content.height - height) / 2),
        width: content.width, height: height)
    }
    preview.frame = content
    let size = status.intrinsicContentSize
    let statusWidth = levels.isHidden ? content.width : min(content.width, ceil(size.width) + 6)
    status.frame = NSRect(
      x: content.minX, y: content.midY - size.height / 2,
      width: statusWidth, height: ceil(size.height))
    levels.frame = NSRect(
      x: status.frame.maxX + 8, y: content.midY - 12,
      width: max(0, content.maxX - status.frame.maxX - 8), height: 24)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
