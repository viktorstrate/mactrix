import AppKit
import MatrixRustSDK
import Testing

@testable import MactrixApp

@MainActor
@Suite(.serialized)
struct MessageBubbleTests {
  private func textContent(_ body: String) -> MsgLikeContent {
    MsgLikeContent(
      kind: .message(
        content: MessageContent(
          msgType: .text(content: TextMessageContent(body: body, formatted: nil)),
          body: body, isEdited: false, mentions: nil)),
      inReplyTo: nil, threadRoot: nil, threadSummary: nil)
  }

  private func event(isOwn: Bool) -> EventTimelineItem {
    EventTimelineItem(
      isRemote: true, eventOrTransactionId: .eventId(eventId: "$event"),
      sender: "@alice:example.org", senderProfile: .unavailable, forwarder: nil,
      forwarderProfile: nil, isOwn: isOwn, isEditable: false,
      content: .msgLike(content: textContent("Hi")), reactions: [], eventTypeRaw: nil,
      timestamp: 1, localSendState: nil, editSendState: nil, redactionSendState: nil,
      redactionReason: nil, localCreatedAt: nil, readReceipts: [:], origin: nil,
      canBeRepliedTo: false, lazyProvider: LazyTimelineItemProvider(noHandle: .init()))
  }

  private func withBubbles<T>(_ enabled: Bool, _ body: () throws -> T) rethrows -> T {
    let defaults = UserDefaults.standard
    let key = TimelineTypography.messageBubblesKey
    let originalBubbles = defaults.object(forKey: key)
    let originalFontSize = defaults.object(forKey: "fontSize")
    defer {
      for (value, key) in [(originalBubbles, key), (originalFontSize, "fontSize")] {
        if let value {
          defaults.set(value, forKey: key)
        } else {
          defaults.removeObject(forKey: key)
        }
      }
    }
    defaults.set(enabled, forKey: key)
    defaults.set(13, forKey: "fontSize")
    return try body()
  }

  private var contentInset: CGFloat { MessageRowView.contentHorizontalInset }

  private func layOut(
    _ row: MessageRowView, isOwn: Bool, text: String = "Hi", width: CGFloat = 600
  ) -> (bubble: NSView, content: NSView) {
    row.configure(
      event: event(isOwn: isOwn), content: textContent(text), replyDetails: nil,
      onReplyClick: nil, onThreadClick: nil, ownUserId: nil, onReactionClick: nil,
      roomMembers: [], matrixClient: nil, handleMatrixUri: nil)
    row.frame = NSRect(x: 0, y: 0, width: width, height: 200)
    row.layoutSubtreeIfNeeded()
    let bubble = row.subviews.first { $0 is MessageBubbleView }!
    let content = row.subviews.first { $0 is any MessageContentRowView }!
    return (bubble, content)
  }

  @Test func shortTextIsNarrowerThanLongerText() {
    withBubbles(false) {
      let view = MessageTextContentView()
      let short = view.preferredWidth(for: textContent("Hi"), maxWidth: 400)
      let longer = view.preferredWidth(for: textContent("Hi there, how are you?"), maxWidth: 400)
      #expect(short > 0)
      #expect(short < longer)
      #expect(longer < 400)
    }
  }

  @Test func longTextFillsTheMaximumWidth() {
    withBubbles(false) {
      let view = MessageTextContentView()
      let text = String(repeating: "A long line of wrapping text. ", count: 20)
      #expect(view.preferredWidth(for: textContent(text), maxWidth: 300) == 300)
    }
  }

  @Test func measuredWidthDoesNotWrapAgain() {
    withBubbles(false) {
      let view = MessageTextContentView()
      let content = textContent("Exactly one line of text")
      let width = view.preferredWidth(for: content, maxWidth: 400)
      #expect(view.height(for: content, width: width) == view.height(for: content, width: 400))
    }
  }

  @Test func editingUsesTheMaximumWidth() {
    withBubbles(true) {
      let view = MessageTextContentView()
      view.configureEditing(MessageEditState(id: .eventId(eventId: "event"), text: "Hi"))
      #expect(view.preferredWidth(for: textContent("Hi"), maxWidth: 400) == 400)
    }
  }

  @Test func bubblesNarrowTheWrapWidth() {
    let row = MessageContentKind.text.makeRowView()
    let long = textContent(String(repeating: "Wrapping timeline content. ", count: 12))
    let measure = {
      row.height(for: long, width: 600, replyDetails: nil, reactions: [], receiptCount: 0)
    }

    let regular = withBubbles(false) { measure() }
    let bubble = withBubbles(true) { measure() }
    let verticalPadding = withBubbles(true) { 2 * MessageRowView.bubbleVerticalPadding }

    #expect(bubble > regular + verticalPadding)
  }

  @Test func bubbleWidthsWithoutBubblesUseTheFullRow() {
    withBubbles(false) {
      let row = MessageContentKind.text.makeRowView()
      let widths = row.bubbleWidths(for: textContent("Hi"), rowWidth: 600, columnMinWidth: 260)
      #expect(widths == .init(bubble: 600 - contentInset, column: 600 - contentInset))
    }
  }

  @Test func shortBubbleFitsItsText() {
    withBubbles(true) {
      let row = MessageContentKind.text.makeRowView()
      let widths = row.bubbleWidths(for: textContent("Hi"), rowWidth: 600, columnMinWidth: 0)
      #expect(widths.bubble < 60)
      #expect(widths.column == widths.bubble)
    }
  }

  @Test func longBubbleIsCappedAtThreeQuartersOfTheRow() {
    withBubbles(true) {
      let row = MessageContentKind.text.makeRowView()
      let text = textContent(String(repeating: "a", count: 400))
      let widths = row.bubbleWidths(for: text, rowWidth: 600, columnMinWidth: 0)
      let cap = floor((600 - contentInset) * 0.75)
      #expect(widths.bubble <= cap)
      #expect(widths.bubble > cap - 10)
    }
  }

  @Test func narrowRowLetsTheBubbleUseTheFullWidth() {
    withBubbles(true) {
      let row = MessageContentKind.text.makeRowView()
      let text = textContent(String(repeating: "Wrapping timeline content. ", count: 12))
      let rowWidth = contentInset + 200
      let widths = row.bubbleWidths(for: text, rowWidth: rowWidth, columnMinWidth: 0)
      #expect(widths.bubble <= 200)
      #expect(widths.bubble > 170)
    }
  }

  @Test func attachmentsWidenTheColumnButNotTheBubble() {
    withBubbles(true) {
      let row = MessageContentKind.text.makeRowView()
      let widths = row.bubbleWidths(for: textContent("Hi"), rowWidth: 600, columnMinWidth: 260)
      #expect(widths.bubble < 60)
      #expect(widths.column == 260)
    }
  }

  @Test func columnMinWidthFitsAttachmentsAndReceipts() {
    #expect(
      MessageRowView.columnMinWidth(
        replyDetails: nil, threadSummary: nil, reactions: [], receiptCount: 0) == 0)
    #expect(
      MessageRowView.columnMinWidth(
        replyDetails: nil, threadSummary: nil, reactions: [], receiptCount: 5)
        == MessageReadReceiptsView.width(for: 5))
    #expect(
      MessageRowView.columnMinWidth(
        replyDetails: .pending, threadSummary: nil, reactions: [], receiptCount: 5) == 260)
  }

  @Test func ownMessagesHideTheSenderOnlyWithBubbles() {
    withBubbles(true) {
      #expect(!MessageProfileRowView.showsSender(of: event(isOwn: true)))
      #expect(MessageProfileRowView.height(for: event(isOwn: true)) == 8)
      #expect(MessageProfileRowView.showsSender(of: event(isOwn: false)))
      #expect(
        MessageProfileRowView.height(for: event(isOwn: false)) == MessageProfileRowView.rowHeight)
    }
    withBubbles(false) {
      #expect(MessageProfileRowView.showsSender(of: event(isOwn: true)))
      #expect(
        MessageProfileRowView.height(for: event(isOwn: true)) == MessageProfileRowView.rowHeight)
    }
  }

  @Test func columnIsClampedToTheBubbleMaximumOnNarrowRows() {
    withBubbles(true) {
      let row = MessageContentKind.text.makeRowView()
      let widths = row.bubbleWidths(
        for: textContent("Hi"), rowWidth: contentInset + 200, columnMinWidth: 260)
      #expect(widths.column == 200)
    }
  }

  @Test func ownBubbleSitsOnTheTrailingEdge() {
    withBubbles(true) {
      let row = MessageContentKind.text.makeRowView()
      let (bubble, content) = layOut(row, isOwn: true)
      #expect(!bubble.isHidden)
      #expect(bubble.frame.maxX == 590)
      #expect(bubble.frame.width < 60)
      #expect(content.frame.minX == bubble.frame.minX + 10)
      #expect(content.frame.maxX == bubble.frame.maxX - 10)
    }
  }

  @Test func otherBubbleSitsBesideTheTimestamp() {
    withBubbles(true) {
      let row = MessageContentKind.text.makeRowView()
      let (bubble, _) = layOut(row, isOwn: false)
      #expect(bubble.frame.minX == TimelineTypography.timestampColumnWidth + 16)
      #expect(bubble.frame.width < 60)
    }
  }

  @Test func reusedRowSwitchesSides() {
    withBubbles(true) {
      let row = MessageContentKind.text.makeRowView()
      let own = layOut(row, isOwn: true).bubble.frame
      let other = layOut(row, isOwn: false).bubble.frame
      #expect(own.maxX == 590)
      #expect(other.minX == TimelineTypography.timestampColumnWidth + 16)
    }
  }

  @Test func withoutBubblesContentSpansTheRow() {
    withBubbles(false) {
      let row = MessageContentKind.text.makeRowView()
      let (bubble, content) = layOut(row, isOwn: true)
      #expect(bubble.isHidden)
      #expect(content.frame.minX == TimelineTypography.timestampColumnWidth + 16)
      #expect(content.frame.maxX == 590)
    }
  }

  @Test func bubbleFollowsRowResizes() {
    withBubbles(true) {
      let row = MessageContentKind.text.makeRowView()
      let text = String(repeating: "Wrapping timeline content. ", count: 12)
      let wide = layOut(row, isOwn: false, text: text, width: 600).bubble.frame.width
      row.frame.size.width = 300
      row.layoutSubtreeIfNeeded()
      let narrow = row.subviews.first { $0 is MessageBubbleView }!.frame.width
      #expect(narrow < wide)
      #expect(narrow <= 300 - contentInset)
    }
  }

  @Test func measuredWidthsAreCachedPerTextAndWidth() {
    let text = NSAttributedString(
      string: "Cached width", attributes: [.font: NSFont.systemFont(ofSize: 13)])
    let first = MentionTextLayout.widestLineWidth(for: text, maxWidth: 400)
    #expect(MentionTextLayout.widestLineWidth(for: text, maxWidth: 400) == first)
    #expect(MentionTextLayout.widestLineWidth(for: text, maxWidth: 20) == 20)
    let larger = NSAttributedString(
      string: "Cached width", attributes: [.font: NSFont.systemFont(ofSize: 26)])
    #expect(MentionTextLayout.widestLineWidth(for: larger, maxWidth: 400) > first)
  }
}
