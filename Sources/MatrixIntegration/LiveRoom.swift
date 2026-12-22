import Foundation
import MatrixProtocols
import MatrixRustSDK
import OSLog

@MainActor @Observable
public final class LiveRoom: Identifiable {
  let sidebarRoom: SidebarRoom

  public var typingUserIds: [String] = []
  public var members: [MatrixRustSDK.RoomMember] = []

  /// The room's threads and which of them have unread replies. Loaded once something observes it.
  @ObservationIgnored public private(set) lazy var threads = LiveThreadList(room: room)

  @ObservationIgnored private var typingHandle: TaskHandle?
  @ObservationIgnored private let roomSubscription: RoomSubscriptionToken

  public var room: MatrixRustSDK.Room {
    sidebarRoom.room
  }

  public var roomInfo: MatrixRustSDK.RoomInfo? {
    sidebarRoom.roomInfo
  }

  public nonisolated var id: String {
    sidebarRoom.id
  }

  public init(sidebarRoom: SidebarRoom, matrixClient: MatrixClient) {
    self.sidebarRoom = sidebarRoom
    roomSubscription = matrixClient.roomSubscriptions.register(roomID: sidebarRoom.id)

    startListening()

    Task(priority: .utility) {
      do {
        try await syncMembers()
      } catch {
        Logger.liveRoom.error("failed to sync room members: \(error)")
      }
    }
  }

  public convenience init(matrixRoom: MatrixRustSDK.Room, matrixClient: MatrixClient) {
    self.init(sidebarRoom: SidebarRoom(room: matrixRoom), matrixClient: matrixClient)
  }

  isolated deinit {
    Logger.matrixClient.info("live room deinit")
  }

  fileprivate func startListening() {
    Logger.matrixClient.info("typing indicator start listening")

    let listener = AsyncSDKListener<[String]>()
    typingHandle = room.subscribeToTypingNotifications(listener: listener)

    Task { [weak self] in
      for await typingUserIds in listener {
        guard let self else { break }
        Logger.matrixClient.info("typing indicator updating UI")
        self.typingUserIds = typingUserIds
      }
    }
  }

  public func syncMembers() async throws {
    let id = self.id
    Logger.liveRoom.debug("syncing members for room: \(id)")

    // Get the locally cached members first
    let membersNoSyncIter = try await room.membersNoSync()
    if let result = membersNoSyncIter.nextChunk(chunkSize: membersNoSyncIter.len()) {
      members = result
      Logger.liveRoom.debug("loaded \(result.count) members locally for room \(id)")
    }

    // Fetch the latest members from the homeserver, this gets the latest member list.
    let memberIter = try await room.members()
    if let result = memberIter.nextChunk(chunkSize: memberIter.len()) {
      members = result
      Logger.liveRoom.debug("synced \(result.count) members for room \(id)")
    }
  }
}

extension LiveRoom: Hashable {
  public nonisolated static func == (lhs: LiveRoom, rhs: LiveRoom) -> Bool {
    lhs.id == rhs.id
  }

  public nonisolated func hash(into hasher: inout Hasher) {
    hasher.combine(id)
  }
}

extension LiveRoom: @MainActor MatrixProtocols.Room {
  public var displayName: String? {
    room.displayName()
  }

  public var topic: String? {
    room.topic()
  }

  public var encryptionState: MatrixProtocols.EncryptionState {
    room.encryptionState().asModel
  }
}
