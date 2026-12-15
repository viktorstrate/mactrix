import MatrixProtocols
import MatrixRustSDK
import OSLog
import Observation

/// Reads and changes per-room notification modes. Owned by a single account.
///
/// A room's current override is read from its live `RoomInfo.userDefinedNotificationMode`;
/// this model resolves the account default that applies when there is no override.
@MainActor @Observable
public final class RoomNotificationPreferences {
  struct DefaultModeKey: Hashable {
    let isEncrypted: Bool
    let isOneToOne: Bool
  }

  @ObservationIgnored private weak var client: (any ClientProtocol)?
  @ObservationIgnored private var settingsTask: Task<NotificationSettings?, Never>?
  // The SDK holds the delegate, but keep a strong reference so it lives as long as this model.
  @ObservationIgnored private var delegate: SettingsDelegate?
  @ObservationIgnored private var refreshGeneration: UInt64 = 0

  private var defaultModes: [DefaultModeKey: MatrixProtocols.RoomNotificationMode] = [:]

  init(client: any ClientProtocol) {
    self.client = client

    Task { [weak self] in await self?.refreshDefaultModes() }
  }

  /// The account default that applies to a room without an override, or `nil` until loaded.
  public func defaultMode(for roomInfo: MatrixRustSDK.RoomInfo)
    -> MatrixProtocols.RoomNotificationMode?
  {
    defaultModes[Self.defaultModeKey(for: roomInfo)]
  }

  public func set(_ mode: MatrixProtocols.RoomNotificationMode, roomId: String) async throws {
    guard let settings = await settings() else { throw CancellationError() }
    try await settings.setRoomNotificationMode(roomId: roomId, mode: mode.asSDK)
  }

  public func restoreDefault(roomId: String) async throws {
    guard let settings = await settings() else { throw CancellationError() }
    try await settings.restoreDefaultRoomNotificationMode(roomId: roomId)
  }

  public func perform(_ action: RoomNotificationAction, roomId: String) async throws {
    switch action {
    case .restoreDefault:
      try await restoreDefault(roomId: roomId)
    case .set(let mode):
      try await set(mode, roomId: roomId)
    }
  }

  /// Push rules match one-to-one rooms by member count, as Element X does.
  static func defaultModeKey(for roomInfo: MatrixRustSDK.RoomInfo) -> DefaultModeKey {
    DefaultModeKey(
      isEncrypted: roomInfo.encryptionState == .encrypted,
      isOneToOne: roomInfo.activeMembersCount == 2)
  }

  private func settings() async -> NotificationSettings? {
    if let settingsTask { return await settingsTask.value }

    let task = Task<NotificationSettings?, Never> { [weak self] in
      guard let client = self?.client else { return nil }
      let settings = await client.getNotificationSettings()
      guard let self else { return nil }

      let delegate = SettingsDelegate { [weak self] in
        Task { @MainActor [weak self] in await self?.refreshDefaultModes() }
      }
      self.delegate = delegate
      settings.setDelegate(delegate: delegate)
      return settings
    }
    settingsTask = task
    return await task.value
  }

  private func refreshDefaultModes() async {
    refreshGeneration &+= 1
    let generation = refreshGeneration
    guard let settings = await settings() else { return }

    var modes: [DefaultModeKey: MatrixProtocols.RoomNotificationMode] = [:]
    for isEncrypted in [false, true] {
      for isOneToOne in [false, true] {
        let mode = await settings.getDefaultRoomNotificationMode(
          isEncrypted: isEncrypted, isOneToOne: isOneToOne)
        modes[DefaultModeKey(isEncrypted: isEncrypted, isOneToOne: isOneToOne)] = mode.asModel
      }
    }
    // A newer refresh started while this one was loading; let it win.
    guard generation == refreshGeneration else { return }
    Logger.matrixClient.debug("loaded default room notification modes")
    defaultModes = modes
  }
}

private final class SettingsDelegate: NotificationSettingsDelegate {
  private let onChange: @Sendable () -> Void

  init(onChange: @escaping @Sendable () -> Void) {
    self.onChange = onChange
  }

  func settingsDidChange() {
    onChange()
  }
}
