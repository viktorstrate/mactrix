import Foundation
import MatrixRustSDK
import OSLog

/// A room can reopen while its previous composer is finishing a send. Order reads
/// and writes for that draft, including SDK calls that outlive Swift cancellation.
@MainActor
final class ComposerDraftSession {
  private struct Key: Hashable {
    let userID: String
    let roomID: String
    let threadRoot: String?
  }

  private static var pending: [Key: (id: UUID, task: Task<Void, Never>)] = [:]

  private let key: Key
  private let room: Room
  private let composer: ChatComposerState
  private var revision: Int?
  private var loadTask: Task<Void, Never>?
  private var saveTask: Task<Void, Never>?

  init(room: Room, threadRoot: String?, composer: ChatComposerState) {
    self.room = room
    self.composer = composer
    key = Key(userID: room.ownUserId(), roomID: room.id(), threadRoot: threadRoot)
  }

  func synchronize(timeline: Timeline?) {
    guard composer.isDraftLoaded else {
      guard let timeline, loadTask == nil else { return }
      loadTask = enqueue { [composer, room, key] in
        await composer.loadDraft(room: room, threadRoot: key.threadRoot, timeline: timeline)
      }
      return
    }
    guard revision != composer.draftRevision else { return }
    revision = composer.draftRevision
    guard composer.hasUnsavedDraft else { return }
    saveTask?.cancel()
    // Reserve the write before debouncing. A second window may edit the same draft.
    saveTask = enqueue { [weak self, composer, room, key] in
      // Saving a media draft copies the files into the SDK's store.
      if !composer.attachments.isEmpty {
        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
      }
      await composer.saveDraft(room: room, threadRoot: key.threadRoot)
      guard !Task.isCancelled, let self else { return }
      self.saveTask = nil
      guard !composer.text.isEmpty else { return }
      // A network request shouldn't delay the next local draft operation.
      Task {
        do { try await room.typingNotice(isTyping: true) } catch {
          Logger.viewCycle.warning("Failed to send typing notice: \(error)")
        }
      }
    }
  }

  /// Order the clear at submission time, before newer edits in another window.
  /// Standalone voice recordings have no stored draft to clear.
  func sending(_ send: Task<Void, Never>) {
    guard composer.hasDraftContent else { return }
    enqueue { [composer, room, key] in
      await send.value
      guard !composer.hasDraftContent else { return }
      await composer.saveDraft(room: room, threadRoot: key.threadRoot)
    }
  }

  func tearDown() {
    guard composer.hasUnsavedDraft else {
      loadTask?.cancel()
      return
    }
    // Keep an already queued edit in its original place relative to other windows.
    if saveTask != nil, revision == composer.draftRevision { return }
    saveTask?.cancel()
    enqueue { [composer, room, key] in
      await composer.saveDraft(room: room, threadRoot: key.threadRoot)
    }
  }

  @discardableResult
  private func enqueue(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
    let previous = Self.pending[key]?.task
    let id = UUID()
    let task = Task { [key] in
      await previous?.value
      if !Task.isCancelled { await operation() }
      if Self.pending[key]?.id == id { Self.pending[key] = nil }
    }
    Self.pending[key] = (id, task)
    return task
  }
}
