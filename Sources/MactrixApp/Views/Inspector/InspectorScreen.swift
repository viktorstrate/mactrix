import MactrixUI
import MatrixIntegration
import MatrixProtocols
import MatrixRustSDK
import OSLog
import SwiftUI

struct InspectorScreen: View {
  @Environment(WindowState.self) var windowState

  func onSelectUser(user: MatrixRustSDK.RoomMember) {
    windowState.focusUser(userId: user.id)
  }

  var notificationPreferences: RoomNotificationPreferences? {
    windowState.matrixClient?.roomNotificationPreferences
  }

  @ViewBuilder
  var content: some View {
    @Bindable var windowState = windowState

    switch windowState.inspectorContent {
    case .search:
      SearchInspectorView()
    case .focusThread(threadTimeline: let thread):
      VStack(spacing: 0) {
        MactrixUI.ThreadTimelineHeader {
          if windowState.returnToThreadList() { return }
          windowState.inspectorVisible = false
          Task {
            // Insert sleep to delay UI update until close animation finishes
            try? await Task.sleep(for: .milliseconds(500))
            windowState.inspectorContent = .roomInfo
          }
        }
        ChatView(timeline: thread)
      }
      .inspectorColumnWidth(min: 200, ideal: 400, max: 900)
    case .roomInfo:
      switch windowState.selectedScreen.content {
      case .joinedRoom(let timeline):
        MactrixUI.RoomInspectorView(
          room: timeline.room, members: timeline.room.members, roomInfo: timeline.room.roomInfo,
          imageLoader: windowState.matrixClient, onSelectUser: onSelectUser,
          inspectorVisible: $windowState.inspectorVisible,
          defaultNotificationMode: timeline.room.roomInfo.flatMap {
            notificationPreferences?.defaultMode(for: $0)
          },
          changeNotifications: notificationPreferences.map { settings in
            { [roomId = timeline.room.id] action in
              try await settings.perform(action, roomId: roomId)
            }
          })
      case .none, .newRoom, .previewRoom, .loadMatrixUrl(_), .loadingRoom, .user(profile: _):
        Text("No room selected")
          .inspectorColumnWidth(min: 200, ideal: 250, max: 900)
      }
    case .userInfo(let userId):
      InspectorUserInfo(userId: userId)
        .inspectorColumnWidth(min: 200, ideal: 250, max: 900)
    case .roomThreads:
      InspectorThreads()
        .inspectorColumnWidth(min: 200, ideal: 250, max: 900)
    case .roomPins:
      InspectorRoomPins()
        .inspectorColumnWidth(min: 200, ideal: 250, max: 900)
    }
  }

  var body: some View {
    @Bindable var windowState = windowState

    content
      .toolbar {
        Button {
          windowState.toggleInspector()
        } label: {
          Label("Toggle Inspector", systemImage: "info.circle")
        }
        .help("Toggle Inspector")
      }
  }
}
