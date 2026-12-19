import ContactLinking
import MactrixUI
import MatrixIntegration
import MatrixRustSDK
import SwiftUI

struct SidebarView: View {
  @Environment(WindowState.self) var windowState

  @AppStorage(SidebarLayout.mergeDirectsAndRoomsKey) private var mergeDirectsAndRooms: Bool = false
  @AppStorage(SidebarLayout.showMessagePreviewsKey) private var showMessagePreviews: Bool = false

  @State private var members: [MatrixRustSDK.RoomMember] = []
  @State private var membersLoading = false
  @State private var membersError: String?

  var visibleRooms: [SidebarRoom] {
    // filter out rooms whose room info hasn't loaded yet, to avoid flickering
    let joinedRooms = (windowState.matrixClient?.rooms ?? []).filter { $0.roomInfo != nil }
    let spaceService = windowState.matrixClient?.spaceService

    if let selectedSpaceId = windowState.selectedSpaceId {
      let roomIDs = Set(
        spaceService?.spaceFilters
          .first { $0.spaceRoom.roomId == selectedSpaceId }?.descendants ?? [])
      return joinedRooms.filter { roomIDs.contains($0.id) }
    }

    let roomsWithParents = spaceService?.roomsWithJoinedSpaceParents ?? []
    return joinedRooms.filter { !roomsWithParents.contains($0.id) }
  }

  var selectedSpace: SidebarSpaceRoom? {
    spaces.first { $0.id == windowState.selectedSpaceId }
  }

  var childSpaces: [SidebarSpaceRoom] {
    guard let selectedSpace, case .loaded(let children) = selectedSpace.children else { return [] }
    return children.rooms.filter { $0.spaceRoom.roomType == .space }
  }

  var favorites: [SidebarRoom] {
    visibleRooms.filter { $0.roomInfo?.isFavourite == true }
  }

  var directs: [SidebarRoom] {
    visibleRooms.filter { room in
      let isDirect = room.roomInfo?.isDirect == true
      let favoriteIDs = Set(favorites.map { $0.id })
      return isDirect && !favoriteIDs.contains(room.id)
    }
  }

  var rooms: [SidebarRoom] {
    visibleRooms.filter { room in
      let isSpace = room.room.isSpace()
      let isDirect = room.roomInfo?.isDirect == true
      let favoriteIDs = Set(favorites.map(\.id))
      return !isSpace && !isDirect && !favoriteIDs.contains(room.id)
    }
  }

  var directsAndRooms: [SidebarRoom] {
    let favoriteIDs = Set(favorites.map(\.id))
    return visibleRooms.filter { !$0.room.isSpace() && !favoriteIDs.contains($0.id) }
  }

  var spaces: [SidebarSpaceRoom] {
    windowState.matrixClient?.spaceService.spaceRooms ?? []
  }

  var content: some View {
    HStack(spacing: 0) {
      SidebarGroupsList()
      Divider()
      listView
        // force list view to re-render to avoid a rendering bug
        .id(windowState.selectedSpaceId)
    }
    .task(id: selectedSpace?.id) {
      await selectedSpace?.loadChildren()
    }
    .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 900)
  }

  var body: some View {
    if #available(macOS 26.0, *) {
      content.safeAreaBar(edge: .bottom) {
        statusContent
          .glassEffect(
            .regular,
            in: ConcentricRectangle(corners: .concentric(minimum: .fixed(12)))
          )
          .padding(8)
      }
    } else {
      content.safeAreaInset(edge: .bottom) {
        statusContent
          .background(
            .regularMaterial,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
          )
          .padding(8)
      }
    }
  }

  private var statusContent: some View {
    VStack(alignment: .leading, spacing: 6) {
      RestorationStatusNotification()
      AccountSwitcher()
    }
    .frame(maxWidth: .infinity)
    .padding(6)
  }

  /// The room name, or the linked contact's name for direct chats.
  private func title(for room: SidebarRoom, fallback: String) -> String {
    ContactDirectory.shared.roomTitle(roomName: room.room.displayName(), roomInfo: room.roomInfo)
      ?? fallback
  }

  @ViewBuilder
  var listView: some View {
    @Bindable var windowState = windowState

    List(selection: $windowState.selectedRoomId) {
      if !favorites.isEmpty {
        Section("Favorites", isExpanded: $windowState.sidebarSections.favorites) {
          ForEach(favorites) { room in
            MactrixUI.RoomRow(
              title: title(for: room, fallback: String(localized: "Unknown room")),
              avatarUrl: room.room.avatarUrl(),
              roomInfo: room.roomInfo,
              imageLoader: windowState.matrixClient,
              joinRoom: nil,
              showsPreview: showMessagePreviews,
              preview: room.latestMessage
            )
            .contextMenu {
              RoomContextMenu(room: room)
            }
          }
        }
      }

      if !mergeDirectsAndRooms {
        Section("Directs", isExpanded: $windowState.sidebarSections.directs) {
          ForEach(directs) { room in
            MactrixUI.RoomRow(
              title: title(for: room, fallback: String(localized: "Unknown user")),
              avatarUrl: room.room.avatarUrl(),
              roomInfo: room.roomInfo,
              imageLoader: windowState.matrixClient,
              joinRoom: nil,
              showsPreview: showMessagePreviews,
              preview: room.latestMessage
            )
            .contextMenu {
              RoomContextMenu(room: room)
            }
          }
        }

        Section("Rooms", isExpanded: $windowState.sidebarSections.rooms) {
          ForEach(rooms) { room in
            MactrixUI.RoomRow(
              title: room.room.displayName() ?? String(localized: "Unknown room"),
              avatarUrl: room.room.avatarUrl(),
              roomInfo: room.roomInfo,
              imageLoader: windowState.matrixClient,
              joinRoom: nil,
              showsPreview: showMessagePreviews,
              preview: room.latestMessage
            )
            .contextMenu {
              RoomContextMenu(room: room)
            }
          }
        }
      } else {
        Section("Chats", isExpanded: $windowState.sidebarSections.directsAndRooms) {
          ForEach(directsAndRooms) { room in
            MactrixUI.RoomRow(
              title: room.room.displayName() ?? String(localized: "Unknown room"),
              avatarUrl: room.room.avatarUrl(),
              roomInfo: room.roomInfo,
              imageLoader: windowState.matrixClient,
              joinRoom: nil,
              showsPreview: showMessagePreviews,
              preview: room.latestMessage
            )
            .contextMenu {
              RoomContextMenu(room: room)
            }
          }
        }
      }

      if !childSpaces.isEmpty {
        Section("Spaces", isExpanded: $windowState.sidebarSections.spaces) {
          ForEach(childSpaces) { space in
            SpaceDisclosureGroup(space: space)
          }
        }
      }
    }
    .navigationSplitViewColumnWidth(min: 230, ideal: 300, max: nil)
    .toolbar {
      AppCommands.createRoomButton(windowState: windowState)
    }
  }
}

struct RestorationStatusNotification: View {
  @Environment(AppState.self) private var appState

  var body: some View {
    if case .failed(let message) = appState.restoration {
      VStack(alignment: .leading, spacing: 4) {
        Label {
          if appState.accounts.isEmpty {
            Text("Couldn’t restore saved accounts")
          } else {
            Text("Some accounts couldn’t be restored")
          }
        } icon: {
          Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
        }
        .fontWeight(.semibold)
        .lineLimit(2)

        Text(message)
          .foregroundStyle(.secondary)
          .lineLimit(3)
          .help(message)
        Button("Retry") {
          Task { await appState.retryAccountRestore() }
        }
        .controlSize(.small)
      }
      .font(.callout)
      .padding(6)
      Divider()
    } else if appState.restoration == .pending {
      ProgressView("Restoring accounts…")
        .controlSize(.small)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(6)
      Divider()
    }
  }
}
