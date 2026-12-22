import Foundation
import MatrixRustSDK
import OSLog

struct ComposerTextContent: Sendable {
  let markdown: String
  let mentionedUserIDs: [String]
}

enum ComposerStateReply {
  case unresolved(eventId: String)
  case resolved(EventTimelineItem)

  var eventId: String {
    switch self {
    case .unresolved(let eventId): eventId
    case .resolved(let target): target.eventOrTransactionId.id
    }
  }
}

@MainActor
struct ComposerSubmissionSnapshot {
  let text: String
  let mentionedUserIDs: [String]
  let replyEventIdentifier: String?
  let attachments: [ComposerAttachment]
  let voiceMessage: RecordedVoiceMessage?
}

@MainActor @Observable
final class ChatComposerState {
  var text = "" {
    didSet { draftRevision += 1 }
  }
  private(set) var reply: ComposerStateReply?
  private(set) var attachments: [ComposerAttachment] = []
  private(set) var isDraftLoaded = false
  private(set) var draftRevision = 0
  @ObservationIgnored private var savedDraftRevision = 0
  private(set) var focusRequest = 0
  private(set) var isSending = false

  var canSend: Bool {
    !text.isEmpty || !attachments.isEmpty
  }

  var hasDraftContent: Bool { canSend || reply != nil }

  var hasUnsavedDraft: Bool {
    draftRevision != savedDraftRevision
  }

  func beginReply(to event: EventTimelineItem) {
    restoreReply(to: event)
    requestTextFocus()
  }

  func restoreReply(to event: EventTimelineItem) {
    reply = .resolved(event)
    draftRevision += 1
  }

  func restoreReply(eventId: String) {
    // The reply target may be outside an event-focused timeline's loaded context.
    reply = .unresolved(eventId: eventId)
    draftRevision += 1
  }

  func cancelReply() {
    guard reply != nil else { return }
    reply = nil
    draftRevision += 1
  }

  func addAttachments(_ newAttachments: [ComposerAttachment]) {
    var identities = Set(attachments.map(\.deduplicationIdentity))
    var retainedURLs = Set(attachments.map(\.sourceURL))
    var uniqueAttachments: [ComposerAttachment] = []
    for candidate in newAttachments {
      if identities.insert(candidate.deduplicationIdentity).inserted {
        uniqueAttachments.append(candidate)
        retainedURLs.insert(candidate.sourceURL)
      } else if !retainedURLs.contains(candidate.sourceURL) {
        cleanupIfOwned(candidate)
      }
    }
    guard !uniqueAttachments.isEmpty else { return }
    attachments.append(contentsOf: uniqueAttachments)
    draftRevision += 1
  }

  func removeAttachment(id: ComposerAttachment.ID) {
    guard let index = attachments.firstIndex(where: { $0.id == id }) else { return }
    let attachment = attachments.remove(at: index)
    draftRevision += 1
    cleanupIfOwned(attachment)
  }

  func requestTextFocus() {
    focusRequest += 1
  }

  func captureSubmission(content: ComposerTextContent, voiceMessage: RecordedVoiceMessage? = nil)
    -> ComposerSubmissionSnapshot
  {
    if let voiceMessage {
      return ComposerSubmissionSnapshot(
        text: "", mentionedUserIDs: [], replyEventIdentifier: reply?.eventId,
        attachments: [voiceMessage.attachment], voiceMessage: voiceMessage)
    }
    return ComposerSubmissionSnapshot(
      text: content.markdown,
      mentionedUserIDs: content.mentionedUserIDs,
      replyEventIdentifier: reply?.eventId,
      attachments: attachments,
      voiceMessage: nil,
    )
  }

  /// Claims the composer before returning, so pressing Return twice can't send twice.
  /// The task keeps the composer and its files alive if the room closes during the send.
  /// `onFinish` runs before another submission can start.
  func submit(
    timeline: Timeline, snapshot: ComposerSubmissionSnapshot,
    onFinish: @escaping @MainActor (Error?) -> Void
  ) -> Task<Void, Never>? {
    guard !isSending, !snapshot.text.isEmpty || !snapshot.attachments.isEmpty else { return nil }
    isSending = true
    return Task {
      var failure: Error?
      do {
        try await send(snapshot, timeline: timeline)
        finishSending(snapshot: snapshot)
      } catch {
        failure = error
      }
      isSending = false
      onFinish(failure)
    }
  }

  private func send(_ snapshot: ComposerSubmissionSnapshot, timeline: Timeline) async throws {
    let mentions = Mentions(userIds: snapshot.mentionedUserIDs, room: false)

    switch snapshot.attachments.count {
    case 0:
      let message = messageEventContentFromMarkdown(md: snapshot.text)
        .withMentions(mentions: mentions)

      if let replyID = snapshot.replyEventIdentifier {
        _ = try await timeline.sendReply(msg: message, eventId: replyID)
      } else {
        _ = try await timeline.send(msg: message)
      }

    case 1:
      let upload = try await ComposerMediaPreparation.prepare(
        attachment: snapshot.attachments[0], caption: snapshot.text,
        replyID: snapshot.replyEventIdentifier,
        mentions: mentions, voiceWaveform: snapshot.voiceMessage?.waveform)
      let joinHandle = try timeline.sendAttachment(
        params: upload.parameters, attachment: upload.media)

      try await joinHandle.join()

    default:
      // Prepare in selection order, encoding only one video thumbnail at a time.
      var preparedAttachments: [GalleryItemInfo] = []
      for attachment in snapshot.attachments {
        let upload = try await ComposerMediaPreparation.prepare(
          attachment: attachment, caption: "", replyID: nil)
        preparedAttachments.append(try upload.asGalleryItemInfo)
      }

      let joinHandle = try timeline.sendGallery(
        params: GalleryUploadParameters(
          caption: snapshot.text,
          formattedCaption: nil,
          mentions: mentions,
          inReplyTo: snapshot.replyEventIdentifier,
        ),
        itemInfos: preparedAttachments,
      )

      try await joinHandle.join()
    }
  }

  /// Clears only content included in `snapshot`, preserving edits made while submission was prepared.
  /// Set `cleanupAttachments` to false when the sending layer needs to retain temporary sources.
  func finishSending(
    snapshot: ComposerSubmissionSnapshot, cleanupAttachments: Bool = true
  ) {
    if !text.isEmpty, text == snapshot.text {
      text = ""
    }
    if reply?.eventId == snapshot.replyEventIdentifier {
      cancelReply()
    }

    let capturedIDs = Set(snapshot.attachments.map(\.id))
    let submittedAttachments = attachments.filter { capturedIDs.contains($0.id) }
    guard !submittedAttachments.isEmpty else { return }
    attachments.removeAll { capturedIDs.contains($0.id) }
    draftRevision += 1

    if cleanupAttachments {
      submittedAttachments.forEach(cleanupIfOwned)
    }
  }

  func saveDraft(room: Room, threadRoot: String?) async {
    guard isDraftLoaded, hasUnsavedDraft else { return }
    let revision = draftRevision

    if !hasDraftContent {
      Logger.viewCycle.debug("clearing draft")
      do {
        try await room.clearComposerDraft(threadRoot: threadRoot)
        savedDraftRevision = revision
      } catch {
        Logger.viewCycle.error("failed to clear draft: \(error)")
      }
      return
    }

    let draftType: ComposerDraftType
    if let reply {
      draftType = .reply(eventId: reply.eventId)
    } else {
      draftType = .newMessage
    }
    let draft = ComposerDraft(
      plainText: text,
      htmlText: nil,
      draftType: draftType,
      attachments: attachments.map(\.draftAttachment)
    )
    do {
      try await room.saveComposerDraft(draft: draft, threadRoot: threadRoot)
      savedDraftRevision = revision
    } catch {
      Logger.viewCycle.error("failed save draft: \(error)")
    }
  }

  func loadDraft(room: Room, threadRoot: String?, timeline: Timeline) async {
    guard !isDraftLoaded else { return }
    defer { if !Task.isCancelled { isDraftLoaded = true } }
    let draft: ComposerDraft
    do {
      guard let loaded = try await room.loadComposerDraft(threadRoot: threadRoot),
        !Task.isCancelled
      else { return }
      draft = loaded
    } catch {
      Logger.viewCycle.error("failed to load draft: \(error)")
      return
    }

    var restoredReply: ComposerStateReply?
    if case .reply(let id) = draft.draftType, !hasUnsavedDraft {
      if let item = try? await timeline.getEventTimelineItemByEventId(eventId: id),
        item.eventOrTransactionId.id == id
      {
        restoredReply = .resolved(item)
      } else {
        restoredReply = .unresolved(eventId: id)
      }
    }

    var restored: [ComposerAttachment] = []
    for item in draft.attachments {
      if Task.isCancelled { break }
      do {
        restored.append(try await ComposerAttachment.restoreDraftAttachment(item))
      } catch {
        if Task.isCancelled { break }
        Logger.composerView.warning("Discarding unavailable draft attachment: \(error)")
      }
    }
    guard !Task.isCancelled else {
      restored.forEach(cleanupIfOwned)
      return
    }

    // Publish the draft together. The timeline can change the reply while files load.
    let edited = hasUnsavedDraft
    if !edited { reply = restoredReply }
    if text.isEmpty { text = draft.plainText }
    addAttachments(restored)
    // Missing or duplicate attachments need one write to reconcile the SDK's copy.
    if !edited, attachments.count == draft.attachments.count {
      savedDraftRevision = draftRevision
    }
  }

  /// Clears the entire composer, including app-owned temporary attachment files.
  func reset() {
    let removedAttachments = attachments
    text = ""
    reply = nil
    attachments = []
    draftRevision += 1
    removedAttachments.forEach(cleanupIfOwned)
  }

  private func cleanupIfOwned(_ attachment: ComposerAttachment) {
    guard attachment.storageOwnership == .appOwnedTemporaryFile else { return }
    try? ComposerAttachmentImporter.cleanupTemporaryAttachment(attachment)
  }

  // Saved drafts have their own bytes in the SDK's store. Don't leave large
  // working copies on disk once the composer and its pending tasks are gone.
  isolated deinit { attachments.forEach(cleanupIfOwned) }
}
