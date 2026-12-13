/// Which messages in a room notify the user.
public enum RoomNotificationMode: Sendable, Hashable, CaseIterable {
  /// Receive notifications for all messages.
  case allMessages
  /// Receive notifications for mentions and keywords only.
  case mentionsAndKeywordsOnly
  /// Do not receive any notifications.
  case mute
}

/// A room's notification setting as offered to the user: the account default, or an override.
public enum RoomNotificationChoice: Sendable, Hashable, CaseIterable, Identifiable {
  /// No room-specific override; the account's default for this kind of room applies.
  case useDefault
  /// A room-specific override.
  case mode(RoomNotificationMode)

  public static let allCases: [RoomNotificationChoice] =
    [.useDefault] + RoomNotificationMode.allCases.map { .mode($0) }

  /// The choice that is selected for a room with the given user-defined mode.
  public init(userDefinedMode: RoomNotificationMode?) {
    self = userDefinedMode.map { .mode($0) } ?? .useDefault
  }

  public var id: Self { self }

  /// The action that changes a room from `current` to this choice, or `nil` if nothing changes.
  public func action(from current: RoomNotificationChoice) -> RoomNotificationAction? {
    guard self != current else { return nil }
    return switch self {
    case .useDefault: .restoreDefault
    case .mode(let mode): .set(mode)
    }
  }
}

/// A change to a room's notification setting.
public enum RoomNotificationAction: Sendable, Hashable {
  case restoreDefault
  case set(RoomNotificationMode)
}
