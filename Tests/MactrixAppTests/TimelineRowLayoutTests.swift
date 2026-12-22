import AppKit
import MatrixRustSDK
import Testing

@testable import MactrixApp

/// Lays out the real AppKit views in a window that is never ordered in.
@MainActor @Suite(.serialized)
struct TimelineRowLayoutTests {
  @Test func settledWidthRemeasuresAllRowsAndKeepsTheReadingPosition() async throws {
    let timeline = TestTable(width: 280)
    defer { timeline.window.close() }
    timeline.scroll(to: 3000)
    let row = timeline.table.rows(in: timeline.table.visibleRect).location
    let offset = timeline.offset(ofRow: row)

    // Like an inspector opening: the width changes without a live resize.
    for width in stride(from: 300.0, through: 400, by: 50) { timeline.resize(width: width) }
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while !timeline.outdatedRows.isEmpty, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }

    #expect(timeline.outdatedRows.isEmpty)
    #expect(abs(timeline.offset(ofRow: row) - offset) <= 1)
  }

  @Test func remeasuringAGrownVisibleRowKeepsFollowingTheBottom() throws {
    let timeline = TestTable(width: 340)
    defer { timeline.window.close() }
    timeline.table.scrollToBottom()
    try #require(timeline.document.isAtBottom)

    timeline.rows.lastRowGrowth = 200
    timeline.table.viewDidEndLiveResize()

    #expect(timeline.outdatedRows.isEmpty)
    #expect(timeline.document.isAtBottom)
  }

  @Test func streamedTextIsDrawnToTheBottomOfItsRow() throws {
    let width: CGFloat = 300
    let view = MessageTextContentView()
    let scrollView = NSScrollView()
    let window = offscreenWindow(width: width, content: scrollView)
    defer { window.close() }
    scrollView.documentView = view

    for edit in 1...20 {
      let text = streamedAnswer(edits: edit)
      view.configureCaption(nil, formatted: text)
      let height = view.height(forCaption: nil, formatted: text, width: width)
      view.setFrameSize(NSSize(width: width, height: height))
      view.scroll(NSPoint(x: 0, y: view.isFlipped ? height : 0))
      window.layoutIfNeeded()
      guard edit % 5 == 0 else { continue }
      #expect(try blankTail(of: view) <= 12, "after edit \(edit)")
    }
  }
}

@MainActor
private func offscreenWindow(width: CGFloat, content: NSView) -> NSWindow {
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: width, height: 600), styleMask: [.titled, .resizable],
    backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = content
  window.layoutIfNeeded()
  return window
}

/// Rows whose heights depend on the width, like wrapped text.
private final class WrappingRows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
  var lastRowGrowth: CGFloat = 0

  func numberOfRows(in tableView: NSTableView) -> Int { 60 }

  func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
    let textWidth = CGFloat(250 * (1 + row % 7))
    let lines = (textWidth / tableView.tableColumns[0].width).rounded(.up)
    return lines * 17 + (row == 59 ? lastRowGrowth : 0)
  }
}

@MainActor
private struct TestTable {
  let table = TimelineTableView()
  let rows = WrappingRows()
  let document: TimelineDocumentView
  let window: NSWindow
  private let scrollView = NSScrollView()

  init(width: CGFloat) {
    table.addTableColumn(NSTableColumn())
    table.headerView = nil
    table.style = .plain
    table.rowSizeStyle = .custom
    table.usesAutomaticRowHeights = false
    table.dataSource = rows
    table.delegate = rows
    document = TimelineDocumentView(tableView: table, allowsBottomFollowing: true)
    scrollView.documentView = document
    window = offscreenWindow(width: width, content: scrollView)
    document.updateGeometry()
    table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
    document.updateGeometry()
  }

  var outdatedRows: [Int] {
    (0..<table.numberOfRows).filter { row in
      let needed = rows.tableView(table, heightOfRow: row) + table.intercellSpacing.height
      return abs(table.rect(ofRow: row).height - needed) > 0.5
    }
  }

  func offset(ofRow row: Int) -> CGFloat {
    table.convert(table.rect(ofRow: row), to: scrollView.contentView).minY
      - scrollView.contentView.bounds.minY
  }

  func resize(width: CGFloat) {
    window.setContentSize(NSSize(width: width, height: 600))
    window.layoutIfNeeded()
    document.updateGeometry()
  }

  func scroll(to y: CGFloat) {
    scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
    scrollView.reflectScrolledClipView(scrollView.contentView)
    window.layoutIfNeeded()
  }
}

/// A formatted reply that gains emoji, line breaks and code with every edit.
private func streamedAnswer(edits: Int) -> FormattedBody {
  let html = (0...edits).map { step in
    """
    <p>🚀 Step \(step) ✅ done 🎉 with words that wrap in a narrow sidebar 🧪</p>
    <pre><code>func run\(step)() {
        let value = \(step) // 🔧
        print(value)
    }
    </code></pre>
    <p>line<br>
        <code>indented.mono(\(step))</code> 👀</p>
    """
  }.joined(separator: "\n")
  return FormattedBody(format: .html, body: html)
}

/// The space between the lowest drawn pixel in the visible part of a view and that part's bottom.
@MainActor
private func blankTail(of view: NSView) throws -> CGFloat {
  let area = view.visibleRect
  let image = try #require(view.bitmapImageRepForCachingDisplay(in: area))
  view.cacheDisplay(in: area, to: image)
  let data = try #require(image.bitmapData)
  let blankLines = (0..<image.pixelsHigh).reversed().prefix { y in
    let line = data + y * image.bytesPerRow
    return (0..<image.bytesPerRow).allSatisfy { line[$0] == 0 }
  }.count
  return CGFloat(blankLines) * area.height / CGFloat(image.pixelsHigh)
}
