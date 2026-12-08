import AppKit
import MactrixUI
import MatrixIntegration
import MatrixRustSDK
import OSLog

extension MatrixClient {
  @MainActor
  struct MatrixClientRoomPreviewActions: @MainActor RoomPreviewActions {
    let roomId: String
    let matrixClient: MatrixClient
    let windowState: WindowState
    let sourceScreen: SelectedScreen
    let eventId: String?
    let routingVia: [String]

    func joinRoom() async throws {
      try Task.checkCancellation()
      guard windowState.selectedScreen === sourceScreen else { return }
      let room = try await matrixClient.client.joinRoomByIdOrAlias(
        roomIdOrAlias: roomId, serverNames: matrixClient.routingServers(hints: routingVia))
      try Task.checkCancellation()
      open(room: room)
    }

    func knockRoom() async throws {
      try Task.checkCancellation()
      guard windowState.selectedScreen === sourceScreen else { return }
      let room = try await matrixClient.client.knock(
        roomIdOrAlias: roomId, reason: nil,
        serverNames: matrixClient.routingServers(hints: routingVia))
      try Task.checkCancellation()
      open(room: room)
    }

    func visitRoom() {
      guard windowState.selectedScreen === sourceScreen else { return }
      do {
        if let room = try matrixClient.client.getRoom(roomId: roomId) {
          open(room: room)
        } else if eventId != nil {
          Logger.viewCycle.warning("Cannot visit event: room \(roomId) is not available")
        }
        // attempt to reload the room
        windowState.selectedScreen = .loadingRoom(roomId)
      } catch {
        Logger.viewCycle.error("Failed to visit room \(roomId): \(error)")
      }
    }

    private func open(room: Room) {
      guard windowState.selectedScreen === sourceScreen else { return }
      let focus: LiveTimeline.Focus = eventId.map { .event(eventId: $0) } ?? .live
      let timeline = LiveTimeline(
        room: LiveRoom(matrixRoom: room, matrixClient: matrixClient), focus: focus)
      windowState.selectedScreen = .joinedRoom(timeline: timeline)
    }
  }

  func roomPreviewActions(
    forRoomWithId roomId: String, windowState: WindowState,
    eventId: String? = nil, routingVia: [String] = []
  ) -> RoomPreviewActions {
    return MatrixClientRoomPreviewActions(
      roomId: roomId, matrixClient: self, windowState: windowState,
      sourceScreen: windowState.selectedScreen, eventId: eventId, routingVia: routingVia)
  }
}

extension MatrixClient: MactrixUI.ImageLoader {
  // In-memory cache of decoded NSImage objects. Purpose is rendering performance —
  // keeping decoded bitmaps ready to display prevents flicker when scrolling back to
  // previously viewed images. This is distinct from the SDK-level media download cache
  // (see clearCaches / getMediaFile(useCache:)) which avoids re-fetching from the server.
  // Costs are tracked in decoded RGBA bytes (width × height × 4), not compressed sizes,
  // since a typical JPEG can be 20-50× larger once decoded.
  static let imageCache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.totalCostLimit = 256 * 1024 * 1024  // 256MB decoded pixels
    return cache
  }()

  private static let imageCacheMaxObjectCost = 64 * 1024 * 1024  // 64MB per object (~8000x2000px RGBA)

  static func setCachedImage(_ image: NSImage, forKey key: NSString) {
    // NSImage.size is in points; account for the actual stored bitmap pixels.
    let cost = image.representations.reduce(0) { total, rep in
      let frameCount = (rep as? NSBitmapImageRep)?.value(forProperty: .frameCount) as? Int ?? 1
      return total + max(rep.pixelsWide, 0) * max(rep.pixelsHigh, 0) * 4 * max(frameCount, 1)
    }
    guard cost <= imageCacheMaxObjectCost else { return }
    imageCache.setObject(image, forKey: key, cost: cost)
  }

  public func cachedImage(matrixUrl: String, size: CGSize?) -> NSImage? {
    let cacheKey =
      if let size {
        NSString(string: "\(matrixUrl)_\(Int(size.width))x\(Int(size.height))")
      } else {
        NSString(string: matrixUrl)
      }

    return Self.imageCache.object(forKey: cacheKey)
  }

  public func loadImage(matrixUrl: String, size: CGSize?) async throws -> NSImage? {
    let cacheKey =
      if let size {
        NSString(string: "\(matrixUrl)_\(Int(size.width))x\(Int(size.height))")
      } else {
        NSString(string: matrixUrl)
      }
    if let cached = Self.imageCache.object(forKey: cacheKey) {
      return cached
    }

    let mediaSource = try MediaSource.fromUrl(url: matrixUrl)

    let imageData: Data
    if let size {
      let width = UInt64(size.width)
      let height = UInt64(size.height)
      imageData = try await client.getMediaThumbnail(
        mediaSource: mediaSource, width: width, height: height, animated: false)
    } else {
      imageData = try await client.getMediaContent(mediaSource: mediaSource, progressWatcher: nil)
    }

    do {
      let nsImage = try await imageData.toOrientedImage(contentType: imageData.computeMimeType())
      Self.setCachedImage(nsImage, forKey: cacheKey)
      return nsImage
    } catch let error as CancellationError {
      throw error
    } catch {
      Logger.matrixClient.error(
        "failed convert matrix media data to Image: \(error) \(imageData)")
      throw error
    }
  }
}

extension MatrixClient {
  @MainActor
  struct MatrixClientUserProfileActions: MactrixUI.UserProfileActions {
    let userId: String
    let matrixClient: MatrixClient
    let windowState: WindowState

    func sendMessage() async {
      let sourceScreen = windowState.selectedScreen
      do {
        try Task.checkCancellation()
        if let room = try matrixClient.client.getDmRoom(userId: userId) {
          guard windowState.selectedScreen === sourceScreen else { return }
          windowState.selectRoom(room.id)
          return
        }

        let createRoomParams = MatrixRustSDK.CreateRoomParameters(
          name: nil, isEncrypted: false, isDirect: true, visibility: .private,
          preset: .privateChat, invite: [userId]
        )
        let roomId = try await matrixClient.client.createRoom(request: createRoomParams)
        try Task.checkCancellation()
        guard windowState.selectedScreen === sourceScreen else { return }
        windowState.selectRoom(roomId)
      } catch {
        Logger.viewCycle.error("failed to get DM room for user \(userId): \(error)")
      }
    }

    func shareProfile() {}

    func ignoreUser() async {
      Logger.viewCycle.info("Ignore user \(userId)")
      do {
        try await matrixClient.client.ignoreUser(userId: userId)
      } catch {
        Logger.viewCycle.error("failed to ignore user: \(error)")
      }
    }

    func unignoreUser() async {
      Logger.viewCycle.info("Unignore user \(userId)")
      do {
        try await matrixClient.client.unignoreUser(userId: userId)
      } catch {
        Logger.viewCycle.error("failed to unignore user: \(error)")
      }
    }
  }

  func userProfileActions(forUserId userId: String, windowState: WindowState) -> some MactrixUI
    .UserProfileActions
  {
    return MatrixClientUserProfileActions(
      userId: userId, matrixClient: self, windowState: windowState)
  }
}
