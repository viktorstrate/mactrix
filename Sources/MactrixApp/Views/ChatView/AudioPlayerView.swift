import AppKit

/// Retain the native slider's keyboard, drag, and accessibility behavior for voice waveforms.
final class WaveformSlider: NSSlider {
  var samples: [Float] = [] { didSet { needsDisplay = true } }

  override func draw(_ dirtyRect: NSRect) {
    guard !samples.isEmpty else {
      super.draw(dirtyRect)
      return
    }
    let count = max(1, Int(bounds.width / 4))
    let bars = AudioWaveform.peaks(samples, limit: count)
    let step = bounds.width / CGFloat(count)
    let width = min(3, step * 0.65)
    let height = min(24, bounds.height)
    let remaining = NSColor.labelColor.withAlphaComponent(0.42)
    for index in 0..<count {
      let level = bars[index * bars.count / count]
      let x = (CGFloat(index) + 0.5) * step
      let length = max(3, CGFloat(level) * height)
      let rect = NSRect(x: x - width / 2, y: bounds.midY - length / 2, width: width, height: length)
      let played = x <= bounds.width * doubleValue
      (played ? NSColor.controlAccentColor : remaining).setFill()
      NSBezierPath(roundedRect: rect, xRadius: width / 2, yRadius: width / 2).fill()
    }
  }
}

/// Used for both the recorded draft and on-demand playback in the timeline.
final class AudioPlayerView: NSView {
  static var rowHeight: CGFloat { max(48, ceil(TimelineTypography.scaled(48))) }

  let playback = MediaPlayback()
  private let playButton = NSButton()
  private let spinner = NSProgressIndicator()
  private let titleLabel = NSTextField(labelWithString: "")
  private let timeLabel = NSTextField(labelWithString: "")
  private let slider = WaveformSlider()
  private var title: String?
  private var duration: TimeInterval?
  private var elapsed: TimeInterval = 0

  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    playButton.isBordered = false
    playButton.imagePosition = .imageOnly
    playButton.target = self
    playButton.action = #selector(togglePlayback)
    spinner.style = .spinning
    spinner.isDisplayedWhenStopped = false
    spinner.controlSize = .small
    titleLabel.lineBreakMode = .byTruncatingMiddle
    titleLabel.maximumNumberOfLines = 1
    timeLabel.textColor = .secondaryLabelColor
    timeLabel.alignment = .right
    timeLabel.maximumNumberOfLines = 1
    timeLabel.lineBreakMode = .byClipping
    slider.minValue = 0
    slider.maxValue = 1
    slider.isContinuous = true
    slider.target = self
    slider.action = #selector(seek)
    slider.setAccessibilityLabel(String(localized: "Playback position"))
    // Keep the entire button clickable while its image is replaced by the spinner.
    for view in [spinner, playButton, titleLabel, timeLabel, slider] { addSubview(view) }
    playback.host = self
    playback.onChange = { [weak self] in self?.updateControls() }
    playback.onProgress = { [weak self] time, duration in
      guard let self, self.slider.cell?.isHighlighted != true else { return }
      self.elapsed = time
      self.slider.isEnabled = duration != nil
      if let duration {
        self.duration = duration
        self.slider.doubleValue = min(1, max(0, time / duration))
      }
      self.updateTime()
    }
  }

  func configure(
    source: MediaPlayback.Source?, title: String?, duration: TimeInterval?, waveform: [Float]
  ) {
    self.title = title
    titleLabel.font = .systemFont(ofSize: TimelineTypography.fontSize, weight: .medium)
    timeLabel.font = .monospacedDigitSystemFont(
      ofSize: title == nil ? 12 : TimelineTypography.scaled(11), weight: .regular)
    playback.source = source
    if playback.state == .idle { self.duration = duration }
    slider.samples = waveform
    updateControls()
  }

  private func updateControls() {
    let symbol: String
    let label: String
    switch playback.state {
    case .loading:
      symbol = ""
      label = String(localized: "Cancel playback")
    case .playing:
      symbol = "pause.circle.fill"
      label = String(localized: "Pause audio")
    case .failed:
      symbol = "arrow.clockwise.circle.fill"
      label = String(localized: "Retry audio playback")
    case .idle, .paused:
      symbol = "play.circle.fill"
      label = String(localized: "Play audio")
    }
    if playback.state == .loading {
      spinner.startAnimation(nil)
      playButton.image = nil
    } else {
      spinner.stopAnimation(nil)
      playButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
        .withSymbolConfiguration(.init(pointSize: title == nil ? 22 : 28, weight: .regular))
    }
    playButton.contentTintColor = .controlAccentColor
    playButton.isEnabled = playback.source != nil
    playButton.setAccessibilityLabel(label)
    playButton.toolTip = label
    let failed = playback.state == .failed
    titleLabel.stringValue = failed ? String(localized: "Couldn’t play audio") : title ?? ""
    titleLabel.toolTip = failed ? titleLabel.stringValue : title
    titleLabel.isHidden = title == nil && !failed
    slider.isHidden = title == nil && failed
    timeLabel.isHidden = slider.isHidden
    if playback.state != .playing && playback.state != .paused {
      slider.isEnabled = false
      elapsed = 0
      slider.doubleValue = 0
    }
    updateTime()
  }

  private func updateTime() {
    let total = MediaDuration.length(duration)
    let position = MediaDuration.text(elapsed)
    let active = elapsed > 0 || playback.state == .playing
    let display =
      active && title != nil && bounds.width >= 240
      ? "\(position) / \(total)" : (active ? position : total)
    if timeLabel.stringValue != display {
      timeLabel.stringValue = display
      needsLayout = true
    }
    slider.setAccessibilityValueDescription("\(position) / \(total)")
  }

  override func layout() {
    super.layout()
    // The titleless recording preview spans the composer between its two buttons.
    let isPreview = title == nil
    let width = isPreview ? bounds.width : min(bounds.width, 380)
    let leading: CGFloat = isPreview ? 40 : 46
    playButton.frame = NSRect(x: 0, y: bounds.midY - 20, width: 40, height: 40)
    spinner.frame = NSRect(x: 12, y: bounds.midY - 8, width: 16, height: 16)
    let timeSize = timeLabel.intrinsicContentSize
    // Leave room for the label cell's insets and fractional glyph advances.
    let timeWidth = ceil(timeSize.width) + 6
    let timeHeight = ceil(timeSize.height)
    let timeX = max(leading, floor(width - timeWidth - (isPreview ? 6 : 0)))
    let top = isPreview ? bounds.midY : bounds.height * 0.26
    timeLabel.frame = NSRect(
      x: timeX, y: floor(top - timeHeight / 2), width: timeWidth, height: timeHeight)
    let labelHeight = titleLabel.intrinsicContentSize.height
    let titleRight = isPreview ? width : timeX
    titleLabel.frame = NSRect(
      x: leading, y: top - labelHeight / 2, width: max(0, titleRight - leading - 6),
      height: labelHeight)
    let sliderRight = isPreview ? timeX - 4 : width
    let sliderY = isPreview ? bounds.midY : bounds.height * 0.73
    slider.frame = NSRect(
      x: leading, y: sliderY - 12, width: max(0, sliderRight - leading), height: 24)
  }

  override func setFrameSize(_ newSize: NSSize) {
    let changed = newSize.width != frame.width
    super.setFrameSize(newSize)
    if changed { updateTime() }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { playback.reset() }
  }

  @objc private func togglePlayback() { playback.togglePlayback() }

  @objc private func seek() {
    elapsed = (duration ?? 0) * slider.doubleValue
    updateTime()
    playback.seek(to: slider.doubleValue)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
