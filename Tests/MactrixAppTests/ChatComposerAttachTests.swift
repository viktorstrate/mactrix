import AppKit
import Testing

@testable import MactrixApp

@MainActor
struct ChatComposerAttachTests {
  @Test func attachButtonIsPositionedInsideComposer() {
    let container = ChatComposerContainer(frame: NSRect(x: 0, y: 0, width: 420, height: 48))
    container.layoutSubtreeIfNeeded()

    #expect(container.attachButton.superview === container)
    #expect(!container.attachButton.isHidden)
    #expect(container.attachButton.frame.width == 24)
    #expect(container.attachButton.frame.height == 24)
    #expect(container.attachButton.frame.minX >= 16)
    #expect(container.height(for: 420) > 0)
  }
}
