import ContactLinking
import MactrixUI
import MatrixIntegration
import MatrixRustSDK
import SwiftUI

struct InspectorThreads: View {
  @Environment(WindowState.self) private var windowState

  var body: some View {
    if case .joinedRoom(let timeline) = windowState.selectedScreen.content {
      ThreadListView(threads: timeline.room.threads)
        .id(ObjectIdentifier(timeline.room.threads))
    } else {
      ContentUnavailableView("No room selected", systemImage: "list.bullet.circle")
    }
  }
}

private struct ThreadListView: View {
  @Environment(WindowState.self) private var windowState

  let threads: LiveThreadList

  var body: some View {
    @Bindable var windowState = windowState

    VStack(spacing: 0) {
      Picker("Filter threads", selection: $windowState.threadListFilter) {
        Text("All").tag(ThreadListFilter.all)
        Text("Unread").tag(ThreadListFilter.unread)
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .padding(10)
      Divider()
      content(filter: windowState.threadListFilter)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .task { await threads.observe() }
  }

  @ViewBuilder
  private func content(filter: ThreadListFilter) -> some View {
    let visible = threads.threads(matching: filter)

    if !visible.isEmpty {
      List {
        ForEach(visible, id: \.rootEvent.eventId) { thread in
          Button {
            windowState.focusThread(rootEventId: thread.rootEvent.eventId)
          } label: {
            ThreadRow(
              thread: thread, isUnread: threads.isUnread(thread),
              matrixClient: windowState.matrixClient)
          }
          .buttonStyle(.plain)
        }
        if threads.hasMore { loadMoreButton }
      }
    } else if let error = threads.errorMessage, !threads.hasLoaded {
      ContentUnavailableView {
        Label("Could not load threads", systemImage: "exclamationmark.triangle")
      } description: {
        Text(error)
      } actions: {
        Button("Try Again") { Task { await threads.refresh() } }
      }
    } else if !threads.hasLoaded {
      ProgressView()
    } else {
      ContentUnavailableView {
        Label(
          filter == .unread ? "No unread threads" : "No threads",
          systemImage: "list.bullet.circle")
      } actions: {
        // Only the newest threads are loaded, and an older one can be unread.
        if threads.hasMore { loadMoreButton }
      }
    }
  }

  private var loadMoreButton: some View {
    VStack(spacing: 4) {
      Button("Load Older Threads") { Task { await threads.loadMore() } }
        .disabled(threads.isLoading)
      if let error = threads.errorMessage {
        Text(error)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity)
  }
}

private struct ThreadRow: View {
  let thread: ThreadListItem
  let isUnread: Bool
  let matrixClient: MatrixClient?

  var body: some View {
    let root = thread.rootEvent
    let date = (thread.latestEvent ?? root).timestamp.date
    let sender = name(of: root)

    HStack(alignment: .top, spacing: 8) {
      AvatarImage(
        userID: root.sender, kind: .user, displayName: sender, avatarUrl: root.avatarURL,
        imageLoader: matrixClient
      )
      .frame(width: 24, height: 24)
      .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(sender)
            .fontWeight(isUnread ? .bold : .medium)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
          Text(date, format: .relative(presentation: .named))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize()
            .help(date.formatted(date: .complete, time: .shortened))
          if isUnread {
            Circle()
              .fill(Color.accentColor)
              .frame(width: 8, height: 8)
              .accessibilityLabel("Unread")
          }
        }

        Text(root.preview)
          .lineLimit(2)

        if let latest = thread.latestEvent {
          Text("\(name(of: latest)): \(latest.preview)")
            .font(.callout)
            .fontWeight(isUnread ? .medium : .regular)
            .foregroundStyle(isUnread ? .primary : .secondary)
            .lineLimit(2)
        }

        Text("\(Int(thread.numReplies)) replies")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, 4)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }

  private func name(of event: ThreadListItemEvent) -> String {
    ContactDirectory.shared.resolvedName(userID: event.sender, matrixName: event.senderName)
  }
}

extension ThreadListItemEvent {
  fileprivate var senderName: String? {
    guard case .ready(let name, _, _, _, _) = senderProfile else { return nil }
    return name
  }

  fileprivate var avatarURL: String? {
    guard case .ready(_, _, let url, _, _) = senderProfile else { return nil }
    return url
  }

  fileprivate var preview: String {
    let text = content?.userInterfaceText ?? String(localized: "Unsupported message")
    return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}
