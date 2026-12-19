import MatrixIntegration
import SwiftUI

struct ChatRoomViewRepresentable: NSViewControllerRepresentable {
  @Environment(WindowState.self) private var windowState
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @AppStorage("fontSize") private var fontSize = 13
  @AppStorage(TimelineTypography.compactMessagesKey) private var compactMessages = false

  let timeline: LiveTimeline
  let composer: ChatComposerState

  func makeNSViewController(context: Context) -> ChatRoomViewController {
    ChatRoomViewController(
      windowState: windowState, timeline: timeline, composer: composer)
  }

  func updateNSViewController(_ controller: ChatRoomViewController, context: Context) {
    controller.update(
      fontSize: fontSize, compactMessages: compactMessages, reduceTransparency: reduceTransparency)
  }

  static func dismantleNSViewController(_ controller: ChatRoomViewController, coordinator: ()) {
    controller.tearDown()
  }
}
