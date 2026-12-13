import MatrixProtocols
import SwiftUI

extension MatrixProtocols.RoomNotificationMode {
  public var label: LocalizedStringResource {
    switch self {
    case .allMessages: "All Messages"
    case .mentionsAndKeywordsOnly: "Mentions & Keywords"
    case .mute: "Mute"
    }
  }
}

extension RoomNotificationChoice {
  /// The menu label; `defaultMode` is the account default that `useDefault` resolves to.
  public func label(defaultMode: MatrixProtocols.RoomNotificationMode?) -> LocalizedStringResource {
    switch self {
    case .useDefault:
      if let defaultMode {
        "Default (\(String(localized: defaultMode.label)))"
      } else {
        "Default"
      }
    case .mode(let mode):
      mode.label
    }
  }
}

/// Lists the room notification choices, checking the selected one.
///
/// Inline pickers show native checkmarks both in menus and in forms.
public struct RoomNotificationPicker: View {
  let selection: RoomNotificationChoice
  let defaultMode: MatrixProtocols.RoomNotificationMode?
  let onSelect: (RoomNotificationAction) -> Void

  public init(
    selection: RoomNotificationChoice, defaultMode: MatrixProtocols.RoomNotificationMode?,
    onSelect: @escaping (RoomNotificationAction) -> Void
  ) {
    self.selection = selection
    self.defaultMode = defaultMode
    self.onSelect = onSelect
  }

  public var body: some View {
    Picker(
      "Notifications",
      selection: Binding(
        get: { selection },
        set: { newValue in
          if let action = newValue.action(from: selection) { onSelect(action) }
        })
    ) {
      Text(RoomNotificationChoice.useDefault.label(defaultMode: defaultMode))
        .tag(RoomNotificationChoice.useDefault)
      Divider()
      ForEach(MatrixProtocols.RoomNotificationMode.allCases, id: \.self) { mode in
        Text(mode.label).tag(RoomNotificationChoice.mode(mode))
      }
    }
  }
}
