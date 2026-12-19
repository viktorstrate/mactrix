import AppKit
import MactrixUI
import MatrixIntegration
import MatrixProtocols
import MatrixRustSDK
import Utils

/// Shared row chrome. The content view is created once and retained across table reuse.
final class MessageRowView: NSView {
  let contentKind: MessageContentKind
  var onHoverChange: ((MessageRowView, Bool, NSEvent) -> Bool)?
  var onSelectRequest: ((MessageRowView) -> Void)?
  var onArrowKey: ((TimelineSelectionDirection) -> Void)?
  /// Called when the send status icon of an unsent message is clicked, with the icon to anchor to.
  var onSendStatusClick: ((NSView) -> Void)?
  var onMediaPreviewRequest: (() -> Bool)? {
    didSet {
      (contentView as? any MessageMediaPreviewContentView)?.onMediaPreviewRequest =
        onMediaPreviewRequest
    }
  }
  var onMediaPreview: ((URL, MediaFileHandle) -> Void)? {
    didSet {
      (contentView as? any MessageMediaPreviewContentView)?.onMediaPreview = onMediaPreview
    }
  }
  private var isHovered = false
  private var isMessageSelected = false

  private static var timestampWidth: CGFloat { TimelineTypography.timestampColumnWidth }
  static var contentHorizontalInset: CGFloat { timestampWidth + 26 }
  private static let replySpacing: CGFloat = 20
  private static let threadSpacing: CGFloat = 10
  private static let reactionSpacing: CGFloat = 10
  private static let receiptSpacing: CGFloat = 10
  private static var usesBubbles: Bool { TimelineTypography.usesMessageBubbles }
  private static var bubbleHorizontalPadding: CGFloat { usesBubbles ? 10 : 0 }
  static var bubbleVerticalPadding: CGFloat { usesBubbles ? 6 : 0 }
  private static let bubbleAttachmentMinWidth: CGFloat = 260
  private static let yieldingPriority = NSLayoutConstraint.Priority(999)
  private static let bubbleMaxWidthFraction: CGFloat = 0.75
  private static let bubbleNarrowRowWidth: CGFloat = 240

  private let timestamp = NSTextField(labelWithString: "")
  private let editedLabel = NSTextField(labelWithString: String(localized: "(edited)"))
  /// Takes the timestamp's place while the message hasn't reached the server.
  private let sendStatusButton = NSButton()
  private lazy var timestampWidthConstraint = timestamp.widthAnchor.constraint(
    equalToConstant: Self.timestampWidth)
  private let contentView: any MessageContentRowView
  private let contentColumn = NSLayoutGuide()
  private let bubbleView = MessageBubbleView()
  private var content: MatrixRustSDK.MsgLikeContent?
  private var columnMinWidth: CGFloat = 0
  private var cachedBubbleWidths: (key: BubbleWidthsKey, widths: BubbleWidths)?

  private struct BubbleWidthsKey: Equatable {
    let rowWidth: CGFloat
    let usesBubbles: Bool
    let fontSize: CGFloat
  }
  private var isOwn = false

  private lazy var columnLeading = contentColumn.leadingAnchor.constraint(
    equalTo: leadingAnchor, constant: Self.timestampWidth + 16)
  private lazy var columnTrailing = contentColumn.trailingAnchor.constraint(
    equalTo: trailingAnchor, constant: -10)
  private lazy var columnWidth = contentColumn.widthAnchor.constraint(equalToConstant: 0)
  private lazy var bubbleLeading = bubbleView.leadingAnchor.constraint(
    equalTo: contentColumn.leadingAnchor)
  private lazy var bubbleTrailing = bubbleView.trailingAnchor.constraint(
    equalTo: contentColumn.trailingAnchor)
  private lazy var measuredBubbleWidth = bubbleView.widthAnchor.constraint(equalToConstant: 0)
  private lazy var timestampLeading = timestamp.leadingAnchor.constraint(equalTo: leadingAnchor)
  private lazy var timestampTrailingToColumn = timestamp.trailingAnchor.constraint(
    equalTo: contentColumn.leadingAnchor, constant: -8)
  private lazy var timestampTop = timestamp.topAnchor.constraint(equalTo: topAnchor, constant: 6)
  private lazy var contentInsets = [
    contentView.leadingAnchor.constraint(equalTo: bubbleView.leadingAnchor),
    contentView.trailingAnchor.constraint(equalTo: bubbleView.trailingAnchor),
    contentView.topAnchor.constraint(equalTo: bubbleView.topAnchor),
    contentView.bottomAnchor.constraint(equalTo: bubbleView.bottomAnchor),
  ]
  private var replyPreview: MessageReplyPreviewView?
  private var replyDetails: MatrixRustSDK.EmbeddedEventDetails?
  private var replyHeightConstraint: NSLayoutConstraint?

  private var bubbleTopToReply: NSLayoutConstraint?
  private lazy var bubbleTopToRow = bubbleView.topAnchor.constraint(
    equalTo: topAnchor, constant: 4)
  private lazy var bubbleBottomToRow = bubbleView.bottomAnchor.constraint(
    equalTo: bottomAnchor, constant: -4)

  private var threadSummaryView: MessageThreadSummaryView?
  private var threadHeightConstraint: NSLayoutConstraint?
  private var threadTopConstraint: NSLayoutConstraint?
  private var threadBottomConstraint: NSLayoutConstraint?

  private var reactionsView: MessageReactionsView?
  private var reactionsHeightConstraint: NSLayoutConstraint?
  private var reactionsTopToContent: NSLayoutConstraint?
  private var reactionsTopToThread: NSLayoutConstraint?
  private var reactionsBottomToRow: NSLayoutConstraint?
  private var reactionsTrailingToContent: NSLayoutConstraint?
  private var reactionsTrailingToReceipts: NSLayoutConstraint?
  private var reactions: [MatrixRustSDK.Reaction] = []

  private var receiptsView: MessageReadReceiptsView?
  private var receiptsWidthConstraint: NSLayoutConstraint?
  private var receiptsHeightConstraint: NSLayoutConstraint?
  private var receiptsTopToContent: NSLayoutConstraint?
  private var receiptsTopToThread: NSLayoutConstraint?
  private var receiptsTopToReactions: NSLayoutConstraint?
  private var receiptsBottomToRow: NSLayoutConstraint?

  private static let timeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.setLocalizedDateFormatFromTemplate("Hm")
    return formatter
  }()

  init(
    contentKind: MessageContentKind, contentView: any MessageContentRowView,
    frame frameRect: NSRect = .zero
  ) {
    self.contentKind = contentKind
    self.contentView = contentView
    super.init(frame: frameRect)

    timestamp.font = .systemFont(ofSize: TimelineTypography.scaled(NSFont.labelFontSize))
    timestamp.textColor = .secondaryLabelColor
    timestamp.alignment = .right
    timestamp.translatesAutoresizingMaskIntoConstraints = false

    editedLabel.font = .systemFont(ofSize: TimelineTypography.scaled(10))
    editedLabel.textColor = .secondaryLabelColor
    editedLabel.alignment = .right
    editedLabel.isHidden = true
    editedLabel.translatesAutoresizingMaskIntoConstraints = false

    sendStatusButton.isBordered = false
    sendStatusButton.imagePosition = .imageOnly
    sendStatusButton.target = self
    sendStatusButton.action = #selector(sendStatusClicked)
    sendStatusButton.isHidden = true
    sendStatusButton.translatesAutoresizingMaskIntoConstraints = false

    contentView.translatesAutoresizingMaskIntoConstraints = false
    contentView.onSelectRequest = { [weak self] in
      guard let self else { return }
      self.onSelectRequest?(self)
    }
    contentView.onArrowKey = { [weak self] direction in
      self?.onArrowKey?(direction)
    }

    wantsLayer = true
    layer?.cornerRadius = 4
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self,
        userInfo: nil
      ))

    addSubview(timestamp)
    addSubview(editedLabel)
    addSubview(sendStatusButton)
    addSubview(bubbleView)
    addSubview(contentView)
    addLayoutGuide(contentColumn)
    bubbleView.translatesAutoresizingMaskIntoConstraints = false

    // NSTableView may retain an old encapsulated height while a reused row is reconfigured.
    bubbleBottomToRow.priority = Self.yieldingPriority
    measuredBubbleWidth.priority = Self.yieldingPriority
    NSLayoutConstraint.activate(
      [
        timestampTop,
        timestampWidthConstraint,
        editedLabel.leadingAnchor.constraint(equalTo: timestamp.leadingAnchor),
        editedLabel.trailingAnchor.constraint(equalTo: timestamp.trailingAnchor),
        editedLabel.topAnchor.constraint(equalTo: timestamp.bottomAnchor, constant: 1),
        sendStatusButton.trailingAnchor.constraint(equalTo: timestamp.trailingAnchor),
        sendStatusButton.centerYAnchor.constraint(equalTo: timestamp.centerYAnchor),

        bubbleTopToRow,
        bubbleBottomToRow,
      ] + contentInsets)
    applyBubbleLayout()
  }

  /// A picker anchor in row coordinates, beside the last reaction or at the content's bottom-left.
  var reactionPickerAnchorRect: NSRect {
    superview?.layoutSubtreeIfNeeded()
    layoutSubtreeIfNeeded()
    if let reactionsView, !reactionsView.isHidden,
      let buttonRect = reactionsView.lastReactionButtonRect
    {
      let rect = convert(buttonRect, from: reactionsView)
      return NSRect(x: rect.maxX, y: rect.minY, width: 1, height: rect.height)
    }
    let rect = convert(contentView.bounds, from: contentView)
    return NSRect(x: rect.minX, y: rect.minY, width: 1, height: 1)
  }

  func configureEditing(_ state: MessageEditState?) {
    contentView.configureEditing(state)
    cachedBubbleWidths = nil
    needsLayout = true
  }

  func configure(
    event: MatrixRustSDK.EventTimelineItem,
    content: MatrixRustSDK.MsgLikeContent,
    replyDetails: MatrixRustSDK.EmbeddedEventDetails?,
    onReplyClick: (() -> Void)?,
    onThreadClick: (() -> Void)?,
    ownUserId: String?,
    onReactionClick: ((String) -> Void)?,
    roomMembers: [MatrixRustSDK.RoomMember],
    matrixClient: MatrixClient?,
    handleMatrixUri: ((MatrixUriScheme) -> Bool)?
  ) {
    // A reused row may still have its previous table height while its content changes.
    bubbleBottomToRow.isActive = false
    threadBottomConstraint?.isActive = false
    reactionsBottomToRow?.isActive = false
    receiptsBottomToRow?.isActive = false

    timestamp.font = .systemFont(ofSize: TimelineTypography.scaled(NSFont.labelFontSize))
    editedLabel.font = .systemFont(ofSize: TimelineTypography.scaled(10))
    timestampWidthConstraint.constant = Self.timestampWidth
    receiptsHeightConstraint?.constant = MessageReadReceiptsView.rowHeight
    self.content = content
    isOwn = event.isOwn
    columnMinWidth = Self.columnMinWidth(
      replyDetails: replyDetails, threadSummary: content.threadSummary,
      reactions: event.reactions, receiptCount: event.userReadReceipts.count)
    cachedBubbleWidths = nil
    applyBubbleLayout()
    let date = Date(timeIntervalSince1970: Double(event.timestamp) / 1000)
    timestamp.stringValue = Self.timeFormatter.string(from: date)
    editedLabel.isHidden = !Self.hasBeenEdited(content)
    configureSendStatus(MessageSendStatus(event.localSendState))
    contentView.handleMatrixUri = handleMatrixUri
    contentView.configure(content: content, matrixClient: matrixClient)
    configureReply(details: replyDetails, onClick: onReplyClick)
    configureThread(summary: content.threadSummary, onClick: onThreadClick)
    configureReactions(event.reactions, ownUserId: ownUserId, onClick: onReactionClick)
    configureReceipts(
      event.userReadReceipts, roomMembers: roomMembers, imageLoader: matrixClient,
      handleMatrixUri: handleMatrixUri)
    isHovered = false
    updateBackground()
  }

  private func applyBubbleLayout() {
    let bubbles = Self.usesBubbles
    let alignsTrailing = bubbles && isOwn
    bubbleView.isHidden = !bubbles
    bubbleView.isOwn = isOwn
    columnLeading.constant = Self.timestampWidth + 16

    NSLayoutConstraint.deactivate([
      columnLeading, columnTrailing, columnWidth, bubbleLeading, bubbleTrailing, measuredBubbleWidth,
      timestampLeading, timestampTrailingToColumn,
    ])
    var active: [NSLayoutConstraint] = []
    if bubbles {
      active += [columnWidth, measuredBubbleWidth]
      active += alignsTrailing ? [columnTrailing, bubbleTrailing] : [columnLeading, bubbleLeading]
    } else {
      active += [columnLeading, columnTrailing, bubbleLeading, bubbleTrailing]
    }
    active.append(alignsTrailing ? timestampTrailingToColumn : timestampLeading)
    NSLayoutConstraint.activate(active)

    let horizontal = Self.bubbleHorizontalPadding
    let vertical = Self.bubbleVerticalPadding
    contentInsets[0].constant = horizontal
    contentInsets[1].constant = -horizontal
    contentInsets[2].constant = vertical
    contentInsets[3].constant = -vertical
    timestampTop.constant = 6 + vertical
    updateBubbleWidth()
  }

  private func updateBubbleWidth() {
    guard Self.usesBubbles, content != nil, bounds.width > 0 else { return }
    let widths = layoutBubbleWidths
    if columnWidth.constant != widths.column {
      columnWidth.constant = widths.column
    }
    if measuredBubbleWidth.constant != widths.bubble {
      measuredBubbleWidth.constant = widths.bubble
    }
  }

  private var layoutBubbleWidths: BubbleWidths {
    let key = BubbleWidthsKey(
      rowWidth: bounds.width, usesBubbles: Self.usesBubbles,
      fontSize: TimelineTypography.fontSize)
    if let cachedBubbleWidths, cachedBubbleWidths.key == key {
      return cachedBubbleWidths.widths
    }
    guard let content else {
      let fullWidth = max(bounds.width - Self.contentHorizontalInset, 1)
      return BubbleWidths(bubble: fullWidth, column: fullWidth)
    }
    let widths = bubbleWidths(
      for: content, rowWidth: bounds.width, columnMinWidth: columnMinWidth)
    cachedBubbleWidths = (key, widths)
    return widths
  }

  struct BubbleWidths: Equatable {
    let bubble: CGFloat
    let column: CGFloat
  }

  static func columnMinWidth(
    replyDetails: MatrixRustSDK.EmbeddedEventDetails?, threadSummary: MatrixRustSDK.ThreadSummary?,
    reactions: [MatrixRustSDK.Reaction], receiptCount: Int
  ) -> CGFloat {
    if replyDetails != nil || threadSummary != nil || !reactions.isEmpty {
      return bubbleAttachmentMinWidth
    }
    return receiptCount > 0 ? MessageReadReceiptsView.width(for: receiptCount) : 0
  }

  func bubbleWidths(
    for content: MatrixRustSDK.MsgLikeContent, rowWidth: CGFloat, columnMinWidth: CGFloat
  ) -> BubbleWidths {
    let fullWidth = max(rowWidth - Self.contentHorizontalInset, 1)
    guard Self.usesBubbles else { return BubbleWidths(bubble: fullWidth, column: fullWidth) }
    let maxWidth = max(
      min(fullWidth, Self.bubbleNarrowRowWidth), floor(fullWidth * Self.bubbleMaxWidthFraction))
    let padding = 2 * Self.bubbleHorizontalPadding
    let contentWidth = contentView.preferredWidth(
      for: content, maxWidth: max(maxWidth - padding, 1))
    let bubble = min(maxWidth, ceil(contentWidth) + padding)
    return BubbleWidths(bubble: bubble, column: max(bubble, min(maxWidth, columnMinWidth)))
  }

  private func configureSendStatus(_ status: MessageSendStatus?) {
    timestamp.isHidden = status != nil
    sendStatusButton.isHidden = status == nil
    // Dimmed until the message reaches the server, so it doesn't pass for a sent one.
    contentView.alphaValue = status == nil ? 1 : 0.5
    guard let status else {
      sendStatusButton.toolTip = nil
      return
    }
    let configuration = NSImage.SymbolConfiguration(
      pointSize: TimelineTypography.scaled(NSFont.labelFontSize), weight: .regular)
    sendStatusButton.image = NSImage(
      systemSymbolName: status.symbolName, accessibilityDescription: status.toolTip)?
      .withSymbolConfiguration(configuration)
    sendStatusButton.contentTintColor = status.tintColor
    sendStatusButton.toolTip = status.toolTip
    sendStatusButton.setAccessibilityLabel(status.toolTip)
  }

  @objc private func sendStatusClicked() {
    onSendStatusClick?(sendStatusButton)
  }

  private func configureThread(summary: MatrixRustSDK.ThreadSummary?, onClick: (() -> Void)?) {
    guard let summary else {
      threadSummaryView?.isHidden = true
      threadSummaryView?.onClick = nil
      threadTopConstraint?.isActive = false
      return
    }

    if threadSummaryView == nil {
      let view = MessageThreadSummaryView()
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
      NSLayoutConstraint.activate([
        view.leadingAnchor.constraint(equalTo: contentColumn.leadingAnchor),
        view.trailingAnchor.constraint(equalTo: contentColumn.trailingAnchor),
      ])
      threadSummaryView = view
      threadHeightConstraint = view.heightAnchor.constraint(equalToConstant: 0)
      threadHeightConstraint?.isActive = true
      threadTopConstraint = view.topAnchor.constraint(
        equalTo: bubbleView.bottomAnchor, constant: Self.threadSpacing)
      threadBottomConstraint = view.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
      threadBottomConstraint?.priority = .init(999)
      if let reactionsView {
        reactionsTopToThread = reactionsView.topAnchor.constraint(
          equalTo: view.bottomAnchor, constant: Self.reactionSpacing)
      }
      if let receiptsView {
        receiptsTopToThread = receiptsView.topAnchor.constraint(
          equalTo: view.bottomAnchor, constant: Self.receiptSpacing)
      }
    }

    threadSummaryView?.configure(summary: summary)
    threadSummaryView?.onClick = onClick
    threadSummaryView?.isHidden = false
    threadHeightConstraint?.constant = MessageThreadSummaryView.height(for: summary)
    threadTopConstraint?.isActive = true
  }

  private func configureReactions(
    _ reactions: [MatrixRustSDK.Reaction], ownUserId: String?, onClick: ((String) -> Void)?
  ) {
    self.reactions = reactions
    if !reactions.isEmpty, reactionsView == nil {
      let view = MessageReactionsView(frame: .zero)
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
      view.leadingAnchor.constraint(equalTo: contentColumn.leadingAnchor).isActive = true
      reactionsTrailingToContent = view.trailingAnchor.constraint(
        equalTo: contentColumn.trailingAnchor)
      reactionsView = view
      reactionsHeightConstraint = view.heightAnchor.constraint(equalToConstant: 0)
      reactionsHeightConstraint?.isActive = true
      reactionsTopToContent = view.topAnchor.constraint(
        equalTo: bubbleView.bottomAnchor, constant: Self.reactionSpacing)
      if let threadSummaryView {
        reactionsTopToThread = view.topAnchor.constraint(
          equalTo: threadSummaryView.bottomAnchor, constant: Self.reactionSpacing)
      }
      reactionsBottomToRow = view.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
      reactionsBottomToRow?.priority = .init(999)
      if let receiptsView {
        receiptsTopToReactions = receiptsView.topAnchor.constraint(
          equalTo: view.topAnchor, constant: 5)
        reactionsTrailingToReceipts = view.trailingAnchor.constraint(
          equalTo: receiptsView.leadingAnchor, constant: -Self.receiptSpacing)
      }
    }

    reactionsView?.configure(reactions: reactions, ownUserId: ownUserId)
    reactionsView?.onReactionClick = onClick
    reactionsView?.isHidden = reactions.isEmpty

    reactionsTopToContent?.isActive = false
    reactionsTopToThread?.isActive = false

    if !reactions.isEmpty {
      (threadSummaryView?.isHidden == false ? reactionsTopToThread : reactionsTopToContent)?
        .isActive = true
      updateReactionsHeight()
    }
  }

  private func configureReceipts(
    _ receipts: [String: MatrixProtocols.Receipt], roomMembers: [MatrixRustSDK.RoomMember],
    imageLoader: MactrixUI.ImageLoader?, handleMatrixUri: ((MatrixUriScheme) -> Bool)?
  ) {
    if !receipts.isEmpty, receiptsView == nil {
      let view = MessageReadReceiptsView()
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
      receiptsView = view
      let heightConstraint = view.heightAnchor.constraint(
        equalToConstant: MessageReadReceiptsView.rowHeight)
      receiptsHeightConstraint = heightConstraint
      NSLayoutConstraint.activate([
        view.trailingAnchor.constraint(equalTo: contentColumn.trailingAnchor),
        heightConstraint,
      ])
      receiptsWidthConstraint = view.widthAnchor.constraint(equalToConstant: 0)
      receiptsWidthConstraint?.isActive = true
      receiptsTopToContent = view.topAnchor.constraint(
        equalTo: bubbleView.bottomAnchor, constant: Self.receiptSpacing)
      if let threadSummaryView {
        receiptsTopToThread = view.topAnchor.constraint(
          equalTo: threadSummaryView.bottomAnchor, constant: Self.receiptSpacing)
      }
      if let reactionsView {
        receiptsTopToReactions = view.topAnchor.constraint(
          equalTo: reactionsView.topAnchor, constant: 5)
        reactionsTrailingToReceipts = reactionsView.trailingAnchor.constraint(
          equalTo: view.leadingAnchor, constant: -Self.receiptSpacing)
      }
      receiptsBottomToRow = view.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
      // NSTableView can briefly keep the old row height while configuring a reused view.
      receiptsBottomToRow?.priority = .init(999)
    }

    receiptsView?.isHidden = receipts.isEmpty
    receiptsView?.handleMatrixUri = handleMatrixUri
    if !receipts.isEmpty {
      receiptsView?.configure(receipts: receipts, members: roomMembers, imageLoader: imageLoader)
      receiptsWidthConstraint?.constant = MessageReadReceiptsView.width(for: receipts.count)
    }

    bubbleBottomToRow.isActive = false
    threadBottomConstraint?.isActive = false
    reactionsBottomToRow?.isActive = false
    receiptsTopToContent?.isActive = false
    receiptsTopToThread?.isActive = false
    receiptsTopToReactions?.isActive = false
    receiptsBottomToRow?.isActive = false
    let trailingConstraints = [reactionsTrailingToContent, reactionsTrailingToReceipts].compactMap {
      $0
    }
    NSLayoutConstraint.deactivate(trailingConstraints)
    (receipts.isEmpty || reactions.isEmpty
      ? reactionsTrailingToContent : reactionsTrailingToReceipts)?.isActive = true

    if receipts.isEmpty {
      if !reactions.isEmpty {
        reactionsBottomToRow?.isActive = true
      } else if threadSummaryView?.isHidden == false {
        threadBottomConstraint?.isActive = true
      } else {
        bubbleBottomToRow.isActive = true
      }
    } else {
      if !reactions.isEmpty {
        receiptsTopToReactions?.isActive = true
        reactionsBottomToRow?.isActive = true
      } else if threadSummaryView?.isHidden == false {
        receiptsTopToThread?.isActive = true
        receiptsBottomToRow?.isActive = true
      } else {
        receiptsTopToContent?.isActive = true
        receiptsBottomToRow?.isActive = true
      }
    }
    updateReactionsHeight()
  }

  func configureReply(details: MatrixRustSDK.EmbeddedEventDetails?, onClick: (() -> Void)?) {
    replyDetails = details
    guard let details else {
      replyPreview?.isHidden = true
      replyPreview?.onClick = nil
      bubbleTopToReply?.isActive = false
      bubbleTopToRow.isActive = true
      return
    }

    if replyPreview == nil {
      let preview = MessageReplyPreviewView()
      preview.translatesAutoresizingMaskIntoConstraints = false
      addSubview(preview)
      NSLayoutConstraint.activate([
        preview.leadingAnchor.constraint(equalTo: contentColumn.leadingAnchor),
        preview.trailingAnchor.constraint(equalTo: contentColumn.trailingAnchor),
        preview.topAnchor.constraint(equalTo: topAnchor, constant: 4),
      ])
      replyPreview = preview
      replyHeightConstraint = preview.heightAnchor.constraint(equalToConstant: 28)
      replyHeightConstraint?.isActive = true
      bubbleTopToReply = bubbleView.topAnchor.constraint(
        equalTo: preview.bottomAnchor, constant: Self.replySpacing)
    }

    replyPreview?.configure(details: details)
    replyPreview?.onClick = onClick
    replyPreview?.isHidden = false
    bubbleTopToRow.isActive = false
    bubbleTopToReply?.isActive = true
    updateReplyHeight()
  }

  override func layout() {
    super.layout()
    updateBubbleWidth()
    updateReplyHeight()
    updateReactionsHeight()
  }

  private func updateReplyHeight() {
    guard let replyDetails, bounds.width > 0 else { return }
    let height = MessageReplyPreviewView.height(for: replyDetails, width: currentColumnWidth)
    if replyHeightConstraint?.constant != height {
      replyHeightConstraint?.constant = height
    }
  }

  private func updateReactionsHeight() {
    guard !reactions.isEmpty, bounds.width > 0 else { return }
    let receiptWidth =
      receiptsView?.isHidden == false
      ? MessageReadReceiptsView.width(for: receiptsView?.receiptCount ?? 0) + Self.receiptSpacing
      : 0
    let height = MessageReactionsView.height(
      for: reactions, width: max(currentColumnWidth - receiptWidth, 1))
    if reactionsHeightConstraint?.constant != height {
      reactionsHeightConstraint?.constant = height
    }
  }

  private var currentColumnWidth: CGFloat { layoutBubbleWidths.column }

  override func mouseEntered(with event: NSEvent) {
    if onHoverChange?(self, true, event) ?? true {
      setHoverHighlight(true)
    }
  }

  override func mouseDown(with event: NSEvent) {
    onSelectRequest?(self)
    super.mouseDown(with: event)
  }

  override func mouseExited(with event: NSEvent) {
    setHoverHighlight(onHoverChange?(self, false, event) ?? false)
  }

  func setHoverHighlight(_ highlighted: Bool) {
    isHovered = highlighted
    updateBackground()
  }

  func setSelected(_ selected: Bool) {
    isMessageSelected = selected
    updateBackground()
  }

  private func updateBackground() {
    if isMessageSelected {
      layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.1).cgColor
    } else {
      layer?.backgroundColor = isHovered ? .init(gray: 0.5, alpha: 0.1) : nil
    }
  }

  private static func hasBeenEdited(_ content: MatrixRustSDK.MsgLikeContent) -> Bool {
    switch content.kind {
    case .message(let message): return message.isEdited
    case .poll(_, _, _, _, _, _, let hasBeenEdited): return hasBeenEdited
    default: return false
    }
  }

  func height(
    for content: MatrixRustSDK.MsgLikeContent, width: CGFloat,
    replyDetails: MatrixRustSDK.EmbeddedEventDetails?, reactions: [MatrixRustSDK.Reaction],
    receiptCount: Int
  ) -> CGFloat {
    let widths = bubbleWidths(
      for: content, rowWidth: width,
      columnMinWidth: Self.columnMinWidth(
        replyDetails: replyDetails, threadSummary: content.threadSummary, reactions: reactions,
        receiptCount: receiptCount))
    let columnWidth = widths.column
    let contentWidth = max(widths.bubble - 2 * Self.bubbleHorizontalPadding, 1)
    let replyHeight =
      replyDetails.map {
        MessageReplyPreviewView.height(for: $0, width: columnWidth) + Self.replySpacing
      } ?? 0
    let threadHeight =
      content.threadSummary.map {
        MessageThreadSummaryView.height(for: $0) + Self.threadSpacing
      } ?? 0
    let availableReactionWidth =
      columnWidth
      - (receiptCount > 0
        ? MessageReadReceiptsView.width(for: receiptCount) + Self.receiptSpacing : 0)
    let reactionsHeight =
      reactions.isEmpty
      ? 0
      : MessageReactionsView.height(for: reactions, width: max(availableReactionWidth, 1))
        + Self.reactionSpacing
    let receiptsHeight =
      receiptCount == 0 || !reactions.isEmpty
      ? 0 : MessageReadReceiptsView.rowHeight + Self.receiptSpacing
    return max(
      ceil(contentView.height(for: content, width: contentWidth))
        + 2 * Self.bubbleVerticalPadding + replyHeight + threadHeight
        + reactionsHeight + receiptsHeight + 8,
      max(
        Self.hasBeenEdited(content) ? 40 : 28,
        6 + Self.bubbleVerticalPadding + ceil(timestamp.font?.boundingRectForFont.height ?? 0)
          + (Self.hasBeenEdited(content)
            ? 1 + ceil(editedLabel.font?.boundingRectForFont.height ?? 0) : 0)))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}

final class MessageBubbleView: NSView {
  var isOwn = false {
    didSet {
      if isOwn != oldValue { needsDisplay = true }
    }
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.cornerRadius = 12
    layer?.cornerCurve = .continuous
  }

  override var wantsUpdateLayer: Bool { true }

  // Dynamic colors resolve against the current appearance only inside updateLayer.
  override func updateLayer() {
    layer?.backgroundColor =
      (isOwn
      ? NSColor.controlAccentColor.withAlphaComponent(0.22)
      : NSColor.quaternaryLabelColor).cgColor
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}
