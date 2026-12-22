import AppKit
import QuartzCore

/// Advance by elapsed display time so a 60 Hz and a 120 Hz screen show the same amount of audio.
struct RecordingWaveform {
  static let spacing: CGFloat = 4
  private static let pointsPerSecond: CGFloat = 60
  private(set) var offset: CGFloat = 0
  private(set) var level: CGFloat = 0
  private(set) var history: [CGFloat] = []

  mutating func advance(by interval: TimeInterval, input: CGFloat, width: CGFloat) {
    guard interval > 0 else { return }
    // A display that was asleep can resume with a large timestamp gap.
    let elapsed = min(interval, 1)
    // Let speech rise quickly and decay more gently between meter readings.
    let response = input > level ? 0.02 : 0.06
    level += (input - level) * (1 - exp(-elapsed / response))
    offset += elapsed * Self.pointsPerSecond
    let columns = Int(offset / Self.spacing)
    guard columns > 0 else { return }
    offset -= CGFloat(columns) * Self.spacing
    history.append(contentsOf: repeatElement(level, count: columns))
    let capacity = Int(ceil(width / Self.spacing)) + 1
    if history.count > capacity { history.removeFirst(history.count - capacity) }
  }
}

/// Only the live recording scrolls. Its display clock is independent of audio metering
/// and of the peak samples stored in the outgoing Matrix message.
final class RecordingWaveformView: NSView {
  var inputLevel: CGFloat = 0
  private var waveform = RecordingWaveform()
  private var link: CADisplayLink?
  private var previousTimestamp: CFTimeInterval?

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    updateDisplayLink()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    updateDisplayLink()
  }

  override func viewDidHide() {
    super.viewDidHide()
    updateDisplayLink()
    waveform = RecordingWaveform()
    inputLevel = 0
  }

  private func updateDisplayLink() {
    guard window != nil, !isHiddenOrHasHiddenAncestor else {
      link?.invalidate()
      link = nil
      previousTimestamp = nil
      return
    }
    guard link == nil else { return }
    let link = displayLink(target: self, selector: #selector(displayFrame(_:)))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  @objc private func displayFrame(_ link: CADisplayLink) {
    let now = link.targetTimestamp
    waveform.advance(
      by: now - (previousTimestamp ?? link.timestamp), input: inputLevel, width: bounds.width)
    previousTimestamp = now
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    let bars = NSBezierPath()
    bars.lineWidth = 2.6
    bars.lineCapStyle = .round
    var x = bounds.maxX - waveform.offset
    var earlier = waveform.history.reversed().makeIterator()
    var level = waveform.level
    while x >= bounds.minX - bars.lineWidth / 2 {
      let halfHeight = max(0.1, (level * bounds.height - bars.lineWidth) / 2)
      bars.move(to: NSPoint(x: x, y: bounds.midY - halfHeight))
      bars.line(to: NSPoint(x: x, y: bounds.midY + halfHeight))
      x -= RecordingWaveform.spacing
      level = earlier.next() ?? 0
    }
    NSColor.systemRed.setStroke()
    bars.stroke()
  }
}
