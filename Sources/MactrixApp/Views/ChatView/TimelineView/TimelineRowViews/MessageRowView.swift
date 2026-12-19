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
  private static var contentHorizontalInset: CGFloat { timestampWidth + 26 }
  private static var replySpacing: CGFloat { TimelineTypography.messageSectionSpacing(20) }
  private static var threadSpacing: CGFloat { TimelineTypography.messageSectionSpacing(10) }
  private static var reactionSpacing: CGFloat { TimelineTypography.messageSectionSpacing(10) }
  private static var receiptSpacing: CGFloat { TimelineTypography.messageSectionSpacing(10) }
  private static var padding: CGFloat { TimelineTypography.messageVerticalPadding }
  private static var timestampTopInset: CGFloat { padding + 2 }

  private let timestamp = NSTextField(labelWithString: "")
  private let editedLabel = NSTextField(labelWithString: String(localized: "(edited)"))
  /// Takes the timestamp's place while the message hasn't reached the server.
  private let sendStatusButton = NSButton()
  private lazy var timestampWidthConstraint = timestamp.widthAnchor.constraint(
    equalToConstant: Self.timestampWidth)
  private lazy var timestampTopConstraint = timestamp.topAnchor.constraint(
    equalTo: topAnchor, constant: Self.timestampTopInset)
  private let contentView: any MessageContentRowView
  private var replyPreview: MessageReplyPreviewView?
  private var replyDetails: MatrixRustSDK.EmbeddedEventDetails?
  private var replyHeightConstraint: NSLayoutConstraint?
  private var replyTopConstraint: NSLayoutConstraint?

  private var contentTopToReply: NSLayoutConstraint?
  private lazy var contentTopToRow = contentView.topAnchor.constraint(
    equalTo: topAnchor, constant: Self.padding)
  private lazy var contentBottomToRow = contentView.bottomAnchor.constraint(
    equalTo: bottomAnchor, constant: -Self.padding)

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
    addSubview(contentView)

    // NSTableView may retain an old encapsulated height while a reused row is reconfigured.
    contentBottomToRow.priority = .init(999)
    NSLayoutConstraint.activate([
      timestamp.leadingAnchor.constraint(equalTo: leadingAnchor),
      timestampTopConstraint,
      timestampWidthConstraint,
      editedLabel.leadingAnchor.constraint(equalTo: timestamp.leadingAnchor),
      editedLabel.trailingAnchor.constraint(equalTo: timestamp.trailingAnchor),
      editedLabel.topAnchor.constraint(equalTo: timestamp.bottomAnchor, constant: 1),
      sendStatusButton.trailingAnchor.constraint(equalTo: timestamp.trailingAnchor),
      sendStatusButton.centerYAnchor.constraint(equalTo: timestamp.centerYAnchor),

      contentView.leadingAnchor.constraint(equalTo: timestamp.trailingAnchor, constant: 16),
      contentView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
      contentTopToRow,
      contentBottomToRow,
    ])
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
    contentBottomToRow.isActive = false
    threadBottomConstraint?.isActive = false
    reactionsBottomToRow?.isActive = false
    receiptsBottomToRow?.isActive = false

    timestamp.font = .systemFont(ofSize: TimelineTypography.scaled(NSFont.labelFontSize))
    editedLabel.font = .systemFont(ofSize: TimelineTypography.scaled(10))
    timestampWidthConstraint.constant = Self.timestampWidth
    applyVerticalMetrics()
    receiptsHeightConstraint?.constant = MessageReadReceiptsView.rowHeight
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

  private func applyVerticalMetrics() {
    let padding = Self.padding
    timestampTopConstraint.constant = Self.timestampTopInset
    contentTopToRow.constant = padding
    replyTopConstraint?.constant = padding
    for bottom in [
      contentBottomToRow, threadBottomConstraint, reactionsBottomToRow, receiptsBottomToRow,
    ] {
      bottom?.constant = -padding
    }
    contentTopToReply?.constant = Self.replySpacing
    threadTopConstraint?.constant = Self.threadSpacing
    reactionsTopToContent?.constant = Self.reactionSpacing
    reactionsTopToThread?.constant = Self.reactionSpacing
    receiptsTopToContent?.constant = Self.receiptSpacing
    receiptsTopToThread?.constant = Self.receiptSpacing
    reactionsTrailingToReceipts?.constant = -Self.receiptSpacing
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
        view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
        view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      ])
      threadSummaryView = view
      threadHeightConstraint = view.heightAnchor.constraint(equalToConstant: 0)
      threadHeightConstraint?.isActive = true
      threadTopConstraint = view.topAnchor.constraint(
        equalTo: contentView.bottomAnchor, constant: Self.threadSpacing)
      threadBottomConstraint = view.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -Self.padding)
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
      view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor).isActive = true
      reactionsTrailingToContent = view.trailingAnchor.constraint(
        equalTo: contentView.trailingAnchor)
      reactionsView = view
      reactionsHeightConstraint = view.heightAnchor.constraint(equalToConstant: 0)
      reactionsHeightConstraint?.isActive = true
      reactionsTopToContent = view.topAnchor.constraint(
        equalTo: contentView.bottomAnchor, constant: Self.reactionSpacing)
      if let threadSummaryView {
        reactionsTopToThread = view.topAnchor.constraint(
          equalTo: threadSummaryView.bottomAnchor, constant: Self.reactionSpacing)
      }
      reactionsBottomToRow = view.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -Self.padding)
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
        view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        heightConstraint,
      ])
      receiptsWidthConstraint = view.widthAnchor.constraint(equalToConstant: 0)
      receiptsWidthConstraint?.isActive = true
      receiptsTopToContent = view.topAnchor.constraint(
        equalTo: contentView.bottomAnchor, constant: Self.receiptSpacing)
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
      receiptsBottomToRow = view.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -Self.padding)
      // NSTableView can briefly keep the old row height while configuring a reused view.
      receiptsBottomToRow?.priority = .init(999)
    }

    receiptsView?.isHidden = receipts.isEmpty
    receiptsView?.handleMatrixUri = handleMatrixUri
    if !receipts.isEmpty {
      receiptsView?.configure(receipts: receipts, members: roomMembers, imageLoader: imageLoader)
      receiptsWidthConstraint?.constant = MessageReadReceiptsView.width(for: receipts.count)
    }

    contentBottomToRow.isActive = false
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
        contentBottomToRow.isActive = true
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
      contentTopToReply?.isActive = false
      contentTopToRow.isActive = true
      return
    }

    if replyPreview == nil {
      let preview = MessageReplyPreviewView()
      preview.translatesAutoresizingMaskIntoConstraints = false
      addSubview(preview)
      let topConstraint = preview.topAnchor.constraint(equalTo: topAnchor, constant: Self.padding)
      NSLayoutConstraint.activate([
        preview.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
        preview.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        topConstraint,
      ])
      replyTopConstraint = topConstraint
      replyPreview = preview
      replyHeightConstraint = preview.heightAnchor.constraint(equalToConstant: 28)
      replyHeightConstraint?.isActive = true
      contentTopToReply = contentView.topAnchor.constraint(
        equalTo: preview.bottomAnchor, constant: Self.replySpacing)
    }

    replyPreview?.configure(details: details)
    replyPreview?.onClick = onClick
    replyPreview?.isHidden = false
    contentTopToRow.isActive = false
    contentTopToReply?.isActive = true
    updateReplyHeight()
  }

  override func layout() {
    super.layout()
    updateReplyHeight()
    updateReactionsHeight()
  }

  private func updateReplyHeight() {
    guard let replyDetails, bounds.width > 0 else { return }
    let height = MessageReplyPreviewView.height(
      for: replyDetails, width: max(bounds.width - Self.contentHorizontalInset, 1))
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
      for: reactions, width: max(bounds.width - Self.contentHorizontalInset - receiptWidth, 1))
    if reactionsHeightConstraint?.constant != height {
      reactionsHeightConstraint?.constant = height
    }
  }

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

  private static func minimumHeight(edited: Bool) -> CGFloat {
    let regular: CGFloat = edited ? 40 : 28
    return TimelineTypography.isCompact ? regular - 8 : regular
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
    let contentWidth = max(width - Self.contentHorizontalInset, 1)
    let replyHeight =
      replyDetails.map {
        MessageReplyPreviewView.height(for: $0, width: contentWidth) + Self.replySpacing
      } ?? 0
    let threadHeight =
      content.threadSummary.map {
        MessageThreadSummaryView.height(for: $0) + Self.threadSpacing
      } ?? 0
    let availableReactionWidth =
      contentWidth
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
      ceil(contentView.height(for: content, width: contentWidth)) + replyHeight + threadHeight
        + reactionsHeight + receiptsHeight + 2 * Self.padding,
      max(
        Self.minimumHeight(edited: Self.hasBeenEdited(content)),
        Self.timestampTopInset + ceil(timestamp.font?.boundingRectForFont.height ?? 0)
          + (Self.hasBeenEdited(content)
            ? 1 + ceil(editedLabel.font?.boundingRectForFont.height ?? 0) : 0)))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}
