import MatrixIntegration
import OSLog
import SwiftUI

struct ToolbarViewModifier: ViewModifier {
  @Environment(WindowState.self) var windowState

  private var threadsLabel: ThreadsToolbarLabel {
    guard case .joinedRoom(let timeline) = windowState.selectedScreen.content else {
      return ThreadsToolbarLabel(unread: nil)
    }
    return ThreadsToolbarLabel(unread: timeline.room.threads.unreadCount)
  }

  func body(content: Content) -> some View {
    content
      .toolbar {
        Button {
          Logger.viewCycle.info("Show pins")
          windowState.showRoomPins()
        } label: {
          Label("Show Pins", systemImage: "pin.circle")
        }
        .help("Show Pins")
        .disabled(windowState.selectedRoomId == nil)

        Button {
          Logger.viewCycle.info("Show threads")
          windowState.showRoomThreads()
        } label: {
          threadsLabel
        }
        .help(threadsLabel.title)
        .accessibilityLabel(threadsLabel.title)
        .disabled(windowState.selectedRoomId == nil)

        if #unavailable(macOS 26), !windowState.inspectorVisible {
          HStack {
            Divider()
          }
        }
      }
  }
}

/// The threads icon with the number of unread threads next to it, if any are known.
struct ThreadsToolbarLabel: View {
  let unread: UnreadThreadCount?

  var badge: String? {
    guard let unread, unread.count > 0 else { return nil }
    return unread.count.formatted() + (unread.isMinimum ? "+" : "")
  }

  /// Read by VoiceOver, and explains the badge in the tooltip.
  var title: String {
    guard let unread, unread.count > 0 else { return String(localized: "Show Threads") }
    return unread.isMinimum
      ? String(localized: "Show Threads, at least \(unread.count) unread")
      : String(localized: "Show Threads, \(unread.count) unread")
  }

  var body: some View {
    Label {
      Text(title)
    } icon: {
      HStack(spacing: 3) {
        Image(systemName: "list.bullet.circle")
        if let badge {
          Text(badge)
            .font(.caption.bold())
            .monospacedDigit()
        }
      }
    }
  }
}
