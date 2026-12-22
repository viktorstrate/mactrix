import AppKit
import MatrixRustSDK

/// A reusable button for opening the replies to a message.
final class MessageThreadSummaryView: NSButton {
  var onClick: (() -> Void)?

  private let icon = NSImageView()
  private let heading = NSTextField(labelWithString: "")
  private let snippet = NSTextField(labelWithString: "")
  private let unreadDot = NSImageView()
  private lazy var headingHeight = heading.heightAnchor.constraint(
    equalToConstant: Self.lineHeight)

  private static var font: NSFont {
    NSFontManager.shared.convert(
      NSFont.systemFont(ofSize: TimelineTypography.fontSize), toHaveTrait: .italicFontMask)
  }
  private static var unreadFont: NSFont {
    NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
  }
  private static var lineHeight: CGFloat {
    ceil(font.boundingRectForFont.height)
  }
  private static let padding: CGFloat = 8
  private static let lineSpacing: CGFloat = 4

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)

    isBordered = false
    title = ""
    target = self
    action = #selector(activate)
    wantsLayer = true
    layer?.cornerRadius = 4
    layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor

    icon.image = NSImage(systemSymbolName: "arrow.turn.down.right", accessibilityDescription: nil)
    icon.contentTintColor = .labelColor
    icon.translatesAutoresizingMaskIntoConstraints = false

    for field in [heading, snippet] {
      field.font = Self.font
      field.lineBreakMode = .byTruncatingTail
      field.maximumNumberOfLines = 1
      field.translatesAutoresizingMaskIntoConstraints = false
    }
    snippet.textColor = .secondaryLabelColor
    // Lets a long heading make room for the dot instead of pushing it out.
    heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    unreadDot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
    unreadDot.imageScaling = .scaleProportionallyUpOrDown
    unreadDot.contentTintColor = .controlAccentColor
    unreadDot.setAccessibilityElement(false)  // Part of the button's label.
    unreadDot.isHidden = true
    unreadDot.translatesAutoresizingMaskIntoConstraints = false

    addSubview(icon)
    addSubview(heading)
    addSubview(snippet)
    addSubview(unreadDot)
    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.padding),
      icon.centerYAnchor.constraint(equalTo: heading.centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 16),
      icon.heightAnchor.constraint(equalToConstant: 16),

      heading.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),
      heading.topAnchor.constraint(equalTo: topAnchor, constant: Self.padding),
      // A bold heading must not move the snippet.
      headingHeight,

      unreadDot.leadingAnchor.constraint(equalTo: heading.trailingAnchor, constant: 4),
      unreadDot.trailingAnchor.constraint(
        lessThanOrEqualTo: trailingAnchor, constant: -Self.padding),
      unreadDot.centerYAnchor.constraint(equalTo: heading.centerYAnchor),
      unreadDot.widthAnchor.constraint(equalToConstant: 8),
      unreadDot.heightAnchor.constraint(equalToConstant: 8),

      snippet.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.padding),
      snippet.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.padding),
      snippet.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: Self.lineSpacing),
    ])
  }

  func configure(summary: ThreadSummary, isUnread: Bool) {
    snippet.font = Self.font
    headingHeight.constant = Self.lineHeight
    heading.stringValue = String(localized: "Thread (\(summary.numReplies()) messages)")
    snippet.stringValue = summary.description ?? ""
    snippet.isHidden = summary.description == nil
    setUnread(isUnread)
  }

  /// Marks the thread as having unread replies. Doesn't change the height.
  func setUnread(_ isUnread: Bool) {
    heading.font = isUnread ? Self.unreadFont : Self.font
    unreadDot.isHidden = !isUnread
    let label = [
      isUnread ? String(localized: "Unread") : "", heading.stringValue, snippet.stringValue,
    ]
    setAccessibilityLabel(label.filter { !$0.isEmpty }.joined(separator: ", "))
  }

  static func height(for summary: ThreadSummary) -> CGFloat {
    padding * 2 + lineHeight * (summary.description == nil ? 1 : 2)
      + (summary.description == nil ? 0 : lineSpacing)
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    bounds.contains(convert(point, from: superview)) ? self : nil
  }

  override func mouseDown(with event: NSEvent) {
    alphaValue = 0.6
    window?.displayIfNeeded()
    super.mouseDown(with: event)
    alphaValue = 1
  }

  @objc private func activate(_ sender: NSButton) {
    onClick?()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}
