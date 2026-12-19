import MactrixUI
import MatrixIntegration
import MatrixRustSDK
import OSLog
import SwiftUI

struct SpaceDisclosureGroup: View {
  @Environment(WindowState.self) var windowState

  @State var space: SidebarSpaceRoom
  @State private var isExpanded: Bool = false
  @AppStorage(SidebarLayout.showMessagePreviewsKey) private var showMessagePreviews: Bool = false

  var loadingRooms: some View {
    Label {
      Text("Loading rooms")
        .foregroundStyle(.secondary)
    } icon: {
      ProgressView().scaleEffect(0.5)
    }
  }

  var spaceRow: some View {
    DisclosureGroup(isExpanded: $isExpanded) {
      switch space.children {
      case .loading:
        loadingRooms
      case .loaded(let children):
        if children.paginationState == .loading {
          loadingRooms
        } else {
          ForEach(children.rooms) { room in
            SpaceDisclosureGroup(space: room)
          }
        }
      case .error(let error):
        Text("Error: \(error.localizedDescription)")
          .foregroundStyle(Color.red)
          .textSelection(.enabled)
      }
    } label: {
      roomRow
        .contextMenu {
          SpaceContextMenu(space: space)
        }
    }
    .task(id: isExpanded) {
      if isExpanded {
        await space.loadChildren()
      }
    }
  }

  var joinRoom: (() async throws -> Void)? {
    if windowState.matrixClient?.rooms.contains(where: { $0.room.id() == space.id }) == false {
      return {
        Logger.viewCycle.error("Joining room: \(space.id)")
        guard let matrixClient = windowState.matrixClient else { return }
        let sourceScreen = windowState.selectedScreen
        let room = try await matrixClient.client.joinRoomById(roomId: space.id)
        try Task.checkCancellation()
        guard windowState.selectedScreen === sourceScreen else { return }
        windowState.selectedScreen = .joinedRoom(
          timeline: LiveTimeline(room: LiveRoom(matrixRoom: room, matrixClient: matrixClient)))
      }
    }

    return nil
  }

  var joinedRoom: SidebarRoom? {
    return windowState.matrixClient?.rooms.first(where: { $0.room.id() == space.id })
  }

  @ViewBuilder
  var roomRow: some View {
    if let joinedRoom {
      MactrixUI.RoomRow(
        title: space.spaceRoom.displayName,
        avatarUrl: space.spaceRoom.avatarUrl,
        roomInfo: joinedRoom.roomInfo,
        imageLoader: windowState.matrixClient,
        joinRoom: nil,
        showsPreview: showMessagePreviews,
        preview: joinedRoom.latestMessage
      )
    } else {
      MactrixUI.RoomRow(
        title: space.spaceRoom.displayName,
        avatarUrl: space.spaceRoom.avatarUrl,
        roomInfo: nil,
        imageLoader: windowState.matrixClient,
        joinRoom: joinRoom
      )
    }
  }

  var body: some View {
    if space.spaceRoom.roomType == .space {
      spaceRow
    } else {
      roomRow
        .contextMenu {
          if let joinedRoom {
            RoomContextMenu(room: joinedRoom)
          }
        }
    }
  }
}
