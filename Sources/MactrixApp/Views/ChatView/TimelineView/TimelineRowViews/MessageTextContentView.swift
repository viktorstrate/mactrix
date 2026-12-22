import AppKit
import MatrixIntegration
import MatrixRustSDK
import MessageFormatting
import Utils

/// Retains the NSTextView and its layout machinery when its table row is reused.
final class MessageTextContentView: NSView, MessageContentRowView {
  var handleMatrixUri: ((MatrixUriScheme) -> Bool)? {
    didSet { bodyText.handleMatrixUri = handleMatrixUri }
  }
  var onSelectRequest: (() -> Void)?
  var onArrowKey: ((TimelineSelectionDirection) -> Void)?

  private let bodyText = MessageTextView()
  /// The width at which the current text was fully laid out, or `nil` if it still has to be.
  private var laidOutWidth: CGFloat?

  var cachedEditingView: MessageEditingView? = nil
  public var isEditing: Bool { cachedEditingView?.isEditing ?? false }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)

    bodyText.isVerticallyResizable = true
    bodyText.onMouseDown = { [weak self] in self?.onSelectRequest?() }
    bodyText.onArrowKey = { [weak self] direction in self?.onArrowKey?(direction) }

    addSubview(bodyText)

    NSLayoutConstraint.activate([
      bodyText.leadingAnchor.constraint(equalTo: leadingAnchor),
      bodyText.trailingAnchor.constraint(equalTo: trailingAnchor),
      bodyText.topAnchor.constraint(equalTo: topAnchor),
      bodyText.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  override func layout() {
    super.layout()
    layOutWholeText()
  }

  /// NSTextView only lays out the text near its viewport and estimates the rest. The row is as tall
  /// as the full layout, so low estimates would draw a long message's end too high and leave a gap
  /// below it. Lay out everything, so the text is drawn where it was measured.
  private func layOutWholeText() {
    let width = bodyText.frame.width
    guard width > 0, laidOutWidth != width, let manager = bodyText.textLayoutManager else { return }
    laidOutWidth = width
    manager.ensureLayout(for: manager.documentRange)
    manager.textViewportLayoutController.layoutViewport()
  }

  func configure(content: MatrixRustSDK.MsgLikeContent, matrixClient: MatrixClient?) {
    setText(Self.attributedBody(for: content), matrixClient: matrixClient)
  }

  func configureCaption(
    _ caption: String?, formatted: FormattedBody?, matrixClient: MatrixClient? = nil
  ) {
    setText(Self.attributedCaption(caption, formatted: formatted), matrixClient: matrixClient)
  }

  private func setText(_ text: NSAttributedString, matrixClient: MatrixClient?) {
    let linked = LinkDetector.linkifyingBareURLs(in: text)
    let text = MentionText.replacingUserLinks(in: linked, imageLoader: matrixClient)
    bodyText.textStorage?.setAttributedString(text)
    laidOutWidth = nil
    needsLayout = true
    if let matrixClient {
      MentionAvatarLoader.shared(for: matrixClient).restoreAvatars(in: text)
    }
  }

  func height(forCaption caption: String?, formatted: FormattedBody?, width: CGFloat) -> CGFloat {
    if let cachedEditingView, cachedEditingView.isEditing {
      return cachedEditingView.height(for: width)
    }
    return measure(Self.attributedCaption(caption, formatted: formatted), width: width)
  }

  func height(for content: MatrixRustSDK.MsgLikeContent, width: CGFloat) -> CGFloat {
    if let cachedEditingView, cachedEditingView.isEditing {
      return cachedEditingView.height(for: width)
    }
    return measure(Self.attributedBody(for: content), width: width)
  }

  func configureEditing(_ state: MessageEditState?) {
    let editingView: MessageEditingView
    if let cachedEditingView {
      editingView = cachedEditingView
    } else {
      editingView = MessageEditingView(frame: .zero)
      cachedEditingView = editingView
      editingView.isHidden = true
      editingView.translatesAutoresizingMaskIntoConstraints = false
      addSubview(editingView)

      NSLayoutConstraint.activate([
        editingView.leadingAnchor.constraint(equalTo: leadingAnchor),
        editingView.trailingAnchor.constraint(equalTo: trailingAnchor),
        editingView.topAnchor.constraint(equalTo: topAnchor),
        editingView.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    editingView.configureEditing(state)

    bodyText.isHidden = state != nil
    editingView.isHidden = state == nil
  }

  private func measure(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
    MentionTextLayout.height(for: MentionText.replacingUserLinks(in: text), width: width)
  }

  private static func attributedCaption(_ caption: String?, formatted: FormattedBody?)
    -> NSAttributedString
  {
    let fontSize = TimelineTypography.fontSize
    if let formatted, formatted.format == .html {
      return attributedFormattedBody(
        formatted.body, baseFontSize: CGFloat(fontSize), color: .labelColor)
    }
    let options = AttributedString.MarkdownParsingOptions(
      interpretedSyntax: .inlineOnlyPreservingWhitespace)
    let attributed =
      (try? AttributedString(markdown: caption ?? "", options: options))
      ?? AttributedString(caption ?? "")
    let result = NSMutableAttributedString(attributedString: NSAttributedString(attributed))
    let fullRange = NSRange(location: 0, length: result.length)
    result.addAttribute(.foregroundColor, value: NSColor.labelColor, range: fullRange)
    result.enumerateAttribute(.font, in: fullRange) { font, range, _ in
      if font == nil {
        result.addAttribute(
          .font, value: NSFont.systemFont(ofSize: CGFloat(fontSize)), range: range)
      }
    }
    return result
  }

  static func attributedBody(for content: MatrixRustSDK.MsgLikeContent)
    -> NSAttributedString
  {
    let fontSize = TimelineTypography.fontSize
    let font = NSFont.systemFont(ofSize: CGFloat(fontSize))

    func plain(_ text: String, color: NSColor = .labelColor, italic: Bool = false)
      -> NSAttributedString
    {
      NSAttributedString(
        string: text,
        attributes: [
          .font: italic ? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) : font,
          .foregroundColor: color,
        ])
    }

    switch content.kind {
    case .message(let message):
      switch message.msgType {
      case .text(let text):
        return attributedText(for: text, font: font, color: .labelColor)
      case .notice(let notice):
        return attributedText(for: notice, font: font, color: .secondaryLabelColor)
      case .emote(let emote):
        if let formatted = emote.formatted, formatted.format == .html {
          let result = NSMutableAttributedString(
            attributedString: plain(String(localized: "Emote: ")))
          result.append(attributedText(for: emote, font: font, color: .labelColor))
          return result
        }
        return plain(String(localized: "Emote: \(emote.body)"))
      case .audio(let audio):
        if let formatted = audio.formattedCaption, formatted.format == .html {
          let result = NSMutableAttributedString(
            attributedString: plain(String(localized: "Audio: ")))
          result.append(attributedCaption(audio.caption, formatted: formatted))
          result.append(plain(" \(audio.filename)"))
          return result
        }
        return plain(
          String(
            localized:
              "Audio: \(audio.caption ?? String(localized: "no caption")) \(audio.filename)"))
      case .gallery(let gallery):
        return plain(String(localized: "Gallery: \(gallery.body)"))
      case .location(let location):
        return plain(String(localized: "Location: \(location.body) \(location.geoUri)"))
      case .other(let msgtype, let body):
        return plain(String(localized: "Other: \(msgtype) \(body)"))
      case .image, .video, .file:
        return NSAttributedString()
      }
    case .sticker(let body, info: _, source: _):
      return plain(String(localized: "Sticker: \(body)"))
    case .poll(
      let question, kind: _, maxSelections: _, answers: _, votes: _, endTime: _,
      hasBeenEdited: _):
      return plain(String(localized: "Poll: \(question)"))
    case .redacted:
      return plain(String(localized: "Message redacted"), color: .secondaryLabelColor, italic: true)
    case .unableToDecrypt:
      return plain(
        String(localized: "Unable to decrypt"), color: .secondaryLabelColor, italic: true)
    case .other(let eventType):
      return plain(String(localized: "Custom event: \(eventType.userInterfaceText)"))
    case .liveLocation(content: let location):
      return plain(
        String(
          localized:
            "Live location: \(location.description ?? String(localized: "no description"))"))
    }
  }

  private static func attributedText(
    for message: some MatrixIntegration.MessageContent, font: NSFont, color: NSColor
  ) -> NSAttributedString {
    if let formatted = message.formatted, formatted.format == .html {
      return attributedFormattedBody(
        formatted.body, baseFontSize: font.pointSize, color: color)
    }
    return NSAttributedString(
      string: message.body.trimmingCharacters(in: .whitespacesAndNewlines),
      attributes: [
        .font: font,
        .foregroundColor: color,
      ])
  }

  private static func attributedFormattedBody(
    _ body: String, baseFontSize: CGFloat, color: NSColor
  ) -> NSAttributedString {
    let result = NSMutableAttributedString(
      attributedString: parseFormattedBody(body, baseFontSize: baseFontSize))
    result.addAttribute(
      .foregroundColor, value: color, range: NSRange(location: 0, length: result.length))
    return result
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}
