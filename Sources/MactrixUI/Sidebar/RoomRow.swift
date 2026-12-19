import MatrixProtocols
import OSLog
import SwiftUI

struct ErrorPopover: View {
  let error: Error

  var body: some View {
    VStack(alignment: .leading) {
      Label("Failed to join room", systemImage: "exclamationmark.triangle")
        .textSelection(.enabled)
        .font(.headline)
      Text(error.localizedDescription)
        .lineLimit(nil)
        .textSelection(.enabled)
    }
    .frame(width: 400)
    .padding()
  }
}

struct MockError: LocalizedError {
  var errorDescription: String? {
    "Something failed, this is a long and detailed explaination of the error."
  }
}

#Preview {
  ErrorPopover(error: MockError())
  /* Text("Hello")
   .popover(isPresented: .constant(true)) {
       ErrorPopover(error: MockError())
   } */
}

public struct RoomRow: View {
  let title: String
  let avatarUrl: String?
  let roomInfo: RoomInfo?
  let imageLoader: ImageLoader?
  let joinRoom: (() async throws -> Void)?
  let showsPreview: Bool
  let preview: RoomMessagePreview?

  @State private var joining: Bool = false
  @State private var error: Error? = nil
  @State private var isErrorVisible: Bool = false
  @ScaledMetric(relativeTo: .body) private var roomAvatarSize: CGFloat = 22.0
  @ScaledMetric(relativeTo: .body) private var previewAvatarSize: CGFloat = 34.0

  public init(
    title: String, avatarUrl: String?, roomInfo: RoomInfo?, imageLoader: ImageLoader?,
    joinRoom: (() async throws -> Void)?, showsPreview: Bool = false,
    preview: RoomMessagePreview? = nil
  ) {
    self.title = title
    self.avatarUrl = avatarUrl
    self.roomInfo = roomInfo
    self.imageLoader = imageLoader
    self.joinRoom = joinRoom
    self.showsPreview = showsPreview
    self.preview = preview
  }

  var placeholderImageName: String {
    if roomInfo?.isSpace == true {
      "network"
    } else if roomInfo?.isDirect == true {
      "person.fill"
    } else {
      "number"
    }
  }

  private var titleText: some View {
    HStack(spacing: 4) {
      Text(title)
        .lineLimit(1)
        .truncationMode(.tail)
      if isMuted {
        Image(systemName: "bell.slash")
          .imageScale(.small)
          .foregroundStyle(.secondary)
          .accessibilityLabel("Muted")
      }
    }
  }

  @ViewBuilder
  private func icon(size: CGFloat, placeholderSize: CGFloat? = nil) -> some View {
    if avatarUrl != nil || roomInfo?.isDirect == true {
      AvatarImage(
        userID: roomInfo?.directUserId ?? title,
        kind: roomInfo?.isDirect == true ? .user : .room,
        displayName: roomInfo?.displayName, avatarUrl: avatarUrl,
        imageLoader: imageLoader
      )
      .frame(width: size, height: size)
    } else if let placeholderSize {
      Image(systemName: placeholderImageName)
        .font(.system(size: placeholderSize))
        .frame(width: size, height: size)
    } else {
      Image(systemName: placeholderImageName)
    }
  }

  var label: some View {
    Label(
      title: { titleText },
      icon: { icon(size: roomAvatarSize) }
    )
    .fontWeight(isUnread ? .bold : .regular)
    .help(title)
  }

  private var previewLabel: some View {
    HStack(spacing: 8) {
      icon(size: previewAvatarSize, placeholderSize: previewAvatarSize * 0.5)
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
          titleText
            .fontWeight(isUnread ? .bold : .regular)
          Spacer(minLength: 4)
          if let preview {
            // Hourly ticks move "today" times to weekdays after midnight in quiet rooms.
            TimelineView(.periodic(from: Calendar.current.startOfDay(for: .now), by: 3600)) {
              context in
              Text(verbatim: Self.previewDateText(for: preview.date, now: context.date))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
        }
        HStack(spacing: 4) {
          if preview?.isFailed == true {
            Image(systemName: "exclamationmark.circle.fill")
              .imageScale(.small)
              .foregroundStyle(.red)
              .accessibilityLabel("Failed to send")
          }
          Text(
            verbatim: preview.map {
              Self.previewText(for: $0, isDirect: roomInfo?.isDirect == true)
            } ?? " "
          )
          .font(.callout)
          .foregroundStyle(isUnread ? .primary : .secondary)
          .lineLimit(1)
          .truncationMode(.tail)
          Spacer(minLength: 4)
          unreadIndicator
        }
      }
    }
    .padding(.vertical, 3)
    .help(title)
  }

  @ViewBuilder
  private var unreadIndicator: some View {
    let color = badgeProminence == .increased ? Color.accentColor : Color.secondary
    if notifications > 0 {
      Text(verbatim: "\(notifications)")
        .font(.caption2.weight(.semibold).monospacedDigit())
        .foregroundStyle(.white)
        .padding(.horizontal, 5)
        .frame(minWidth: 16, minHeight: 16)
        .background(color, in: Capsule())
        .accessibilityLabel(Text("\(notifications) unread"))
    } else if isUnread {
      Circle()
        .fill(color)
        .frame(width: 8, height: 8)
        .accessibilityLabel("Unread")
    }
  }

  /// Flattens the text to one line and prefixes the sender, "You" for own messages.
  /// Direct chats drop the other person's name; a blank text drops the colon.
  nonisolated public static func previewText(
    for preview: RoomMessagePreview, isDirect: Bool
  ) -> String {
    let text = preview.text
      .split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .joined(separator: " ")
    if preview.isOwn {
      return text.isEmpty ? String(localized: "You") : String(localized: "You: \(text)")
    }
    if isDirect {
      return text
    }
    return text.isEmpty
      ? preview.senderName : String(localized: "\(preview.senderName): \(text)")
  }

  /// Time for today, weekday for the past week, short date otherwise.
  /// Dates after `now`, from clock skew, count as today.
  nonisolated public static func previewDateText(
    for date: Date, now: Date = .now, calendar: Calendar = .current
  ) -> String {
    if date > now || calendar.isDate(date, inSameDayAs: now) {
      return date.formatted(date: .omitted, time: .shortened)
    }
    let startOfToday = calendar.startOfDay(for: now)
    if let weekAgo = calendar.date(byAdding: .day, value: -6, to: startOfToday), date >= weekAgo {
      return date.formatted(.dateTime.weekday(.abbreviated))
    }
    return date.formatted(date: .numeric, time: .omitted)
  }

  var badgeProminence: BadgeProminence {
    guard let roomInfo else { return .standard }
    return roomInfo.numUnreadNotifications > 0 || roomInfo.numUnreadMentions > 0
      ? .increased : .standard
  }

  var notifications: Int {
    guard let roomInfo else { return 0 }

    let highlightMessages = Int(
      max(
        roomInfo.numUnreadNotifications,
        roomInfo.numUnreadMentions
      ))

    if highlightMessages > 0 {
      return highlightMessages
    } else {
      return Int(roomInfo.numUnreadMessages)
    }
  }

  var isMuted: Bool {
    roomInfo?.userDefinedNotificationMode == .mute
  }

  var isUnread: Bool {
    return notifications > 0 || roomInfo?.isMarkedUnread == true
  }

  public var body: some View {
    Group {
      if joinRoom != nil {
        HStack {
          label
          Spacer()
          if let error {
            Button {
              isErrorVisible.toggle()
            } label: {
              Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.red)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $isErrorVisible) {
              ErrorPopover(error: error)
            }
          } else if joining {
            ProgressView().scaleEffect(0.4)
          } else {
            Button("Join") {
              joining = true
            }
            .buttonStyle(.link)
            .foregroundStyle(Color.accentColor)
          }
        }
      } else if showsPreview {
        previewLabel
      } else {
        label
      }
    }
    .badge(showsPreview && joinRoom == nil ? 0 : notifications)
    .badgeProminence(badgeProminence)
    .listItemTint(.secondary)
    .task(id: joining) {
      guard joining else { return }
      guard let joinRoom else { return }

      do {
        try await joinRoom()
      } catch {
        Logger.viewCycle.error("failed to join room \(error)")
        self.error = error
        self.isErrorVisible = true
      }

      joining = false
    }
  }
}

#Preview {
  List {
    Section("Rooms") {
      RoomRow(
        title: "Room row 1",
        avatarUrl: nil,
        roomInfo: nil,
        imageLoader: nil,
        joinRoom: nil
      )

      RoomRow(
        title: "Room row 2",
        avatarUrl: nil,
        roomInfo: nil,
        imageLoader: nil,
        joinRoom: nil
      )

      RoomRow(
        title: "Muted room",
        avatarUrl: nil,
        roomInfo: MockRoomInfo(userDefinedNotificationMode: .mute),
        imageLoader: nil,
        joinRoom: nil
      )

      RoomRow(
        title: "Room row 3",
        avatarUrl: nil,
        roomInfo: nil,
        imageLoader: nil,
        joinRoom: {}
      )
    }
  }
  .listStyle(.sidebar)
  .frame(width: 200)
}
