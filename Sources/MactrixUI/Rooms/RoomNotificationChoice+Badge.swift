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
  
  public var systemIcon: String {
    switch self {
    case .allMessages: "bell"
    case .mentionsAndKeywordsOnly: "bell.badge"
    case .mute: "bell.slash"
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
  
  public func systemIcon(defaultMode: MatrixProtocols.RoomNotificationMode?) -> String {
    switch self {
    case .useDefault:
      (defaultMode ?? .allMessages).systemIcon
    case .mode(let mode):
      mode.systemIcon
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

struct RoomNotificationBadge: View {
  let selection: RoomNotificationChoice
  let defaultMode: MatrixProtocols.RoomNotificationMode?
  let onSelect: (RoomNotificationAction) -> Void

  var color: Color { .blue }

  @ViewBuilder
  var menu: some View {
    Picker(
      "Notifications",
      selection: Binding(
        get: { selection },
        set: { newValue in
          if let action = newValue.action(from: selection) { onSelect(action) }
        })
    ) {
      Label(RoomNotificationChoice.useDefault.label(defaultMode: defaultMode), systemImage: "bell")
        .tag(RoomNotificationChoice.useDefault)
      Divider()
      ForEach(MatrixProtocols.RoomNotificationMode.allCases, id: \.self) { mode in
        Label(mode.label, systemImage: mode.systemIcon).tag(RoomNotificationChoice.mode(mode))
      }
    }
    .labelsHidden()
    .pickerStyle(.inline)
  }

  var body: some View {
    Menu(content: { menu }, label: {
      Image(systemName: selection.systemIcon(defaultMode: defaultMode))
    })
    .help(selection.label(defaultMode: defaultMode))
    .menuStyle(.borderlessButton)
    .tint(color.mix(with: .black, by: 0.1))
    .font(.subheadline.bold())
    .padding(.vertical, 5)
    .padding(.horizontal, 8)
    .background(
      RoundedRectangle(cornerRadius: 8)
        .fill(color.mix(with: .white, by: 0.6).opacity(0.2))
    )
  }
}

#Preview {
  RoomNotificationBadge(
    selection: .useDefault,
    defaultMode: .allMessages,
    onSelect: { _ in }
  )
  .padding()
}
