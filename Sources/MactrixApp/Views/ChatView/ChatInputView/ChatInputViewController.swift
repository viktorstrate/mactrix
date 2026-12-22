import AppKit
import ContactLinking
import MactrixUI
import MatrixIntegration
import MatrixRustSDK
import OSLog
import Observation
import QuickLookUI

@MainActor
final class ChatInputViewController: NSViewController, NSTextViewDelegate {
  let room: Room
  let timeline: LiveTimeline
  let composer: ChatComposerState
  private let container = ChatComposerContainer()
  var composerView: ChatComposerContainer {
    loadViewIfNeeded()
    return container
  }

  private lazy var editorSession = ComposerEditorSession(
    editor: container.editor, composer: composer)

  private var previewAttachments: [ComposerAttachment] = []
  private var initialPreviewItemIndex = 0
  var previewAttachmentID: ComposerAttachment.ID? {
    var index = initialPreviewItemIndex
    if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
      panel.currentController as AnyObject? === self
    {
      index = panel.currentPreviewItemIndex
    }
    guard previewAttachments.indices.contains(index) else { return nil }
    return previewAttachments[index].id
  }

  private var fontSize = 13
  private let drafts: ComposerDraftSession

  private var importTasks: [UUID: Task<Void, Never>] = [:]
  private var isTornDown = false
  private let voice = VoiceRecordingSession()

  init(
    room: Room, timeline: LiveTimeline, composer: ChatComposerState,
    imageLoader: ImageLoader? = nil,
    avatarURLLookup: ComposerMentionTextView.AvatarURLLookup? = nil
  ) {
    self.room = room
    self.timeline = timeline
    self.composer = composer
    self.drafts = ComposerDraftSession(
      room: room, threadRoot: timeline.focusedThreadId, composer: composer)
    super.init(nibName: nil, bundle: nil)
    container.editor.imageLoader = imageLoader
    container.editor.avatarURLLookup = avatarURLLookup
    container.editor.mentionCandidateProvider = { [weak self] in
      self?.timeline.room.members ?? []
    }
  }

  override func loadView() {
    view = container
  }

  override func viewDidLoad() {
    super.viewDidLoad()

    let editor = container.editor
    editor.allowsUndo = true
    editor.backgroundColor = .clear
    editor.drawsBackground = false
    editor.textContainerInset = DynamicTextView.padding
    editor.isVerticallyResizable = true
    editor.isHorizontallyResizable = false
    unsafe editor.textContainer?.widthTracksTextView = true
    editor.delegate = self
    editor.onSubmit = { [weak self] in self?.submit() }
    editor.onCanPasteAttachments = ComposerAttachmentInputAdapter.canImportAttachments
    editor.onAttachmentPaste = { [weak self] pasteboard in
      self?.importAttachments(from: pasteboard) ?? false
    }

    container.dropDestination.onDrop = { [weak self] pasteboard in
      self?.importAttachments(from: pasteboard) ?? false
    }
    container.reply.onClick = { [weak self] in self?.composer.cancelReply() }
    container.attachments.onRemove = { [weak self] id in self?.removeAttachment(id: id) }
    container.attachments.onPreview = { [weak self] id in self?.showPreview(id: id) }
    container.inputBar.onAttach = { [weak self] in self?.chooseAttachments() }
    container.inputBar.onSubmit = { [weak self] in self?.submit() }
    container.inputBar.onRecord = { [weak self] in self?.record() }
    container.inputBar.onStop = { [weak self] in self?.voice.stop() }
    container.inputBar.onDiscard = { [weak self] in self?.discardRecording() }
    voice.onChange = { [weak self] in
      guard let self else { return }
      self.synchronizeEditor()
      if self.voice.isActive {
        self.container.window?.makeFirstResponder(self.container.inputBar)
      } else {
        self.composer.requestTextFocus()
      }
    }
    voice.onProgress = { [weak self] time, level in
      self?.container.inputBar.updateLevel(time: time, level: level)
    }
    voice.onError = { [weak self] error in
      self?.showError(String(localized: "Couldn’t record voice message"), error: error)
    }
    container.onWindowChanged = { [weak self] in
      guard let self else { return }
      if self.container.window == nil { self.discardRecording() }
      self.requestFocus()
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(discardRecording), name: NSApplication.willTerminateNotification,
      object: nil)
    editor.onWindowChanged = { [weak self] in self?.requestFocus() }
    observeState()
  }

  func update(fontSize: Int, reduceTransparency: Bool) {
    loadViewIfNeeded()
    self.fontSize = fontSize
    container.updateAppearance(reduceTransparency: reduceTransparency)
    synchronizeEditor()
  }

  private func observeState() {
    guard !isTornDown else { return }
    withObservationTracking {
      _ = composer.text
      _ = composer.reply
      _ = composer.attachments
      _ = composer.isDraftLoaded
      _ = composer.isSending
      _ = composer.focusRequest
      _ = composer.draftRevision
      _ = timeline.timeline
      _ = timeline.room.members
      _ = ContactDirectory.shared.revision
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        self?.observeState()
      }
    }

    synchronizeEditor()
    drafts.synchronize(timeline: timeline.timeline)
  }

  private var placeholder: String {
    guard
      let roomTitle = ContactDirectory.shared.roomTitle(
        roomName: room.displayName(), roomInfo: timeline.room.roomInfo)
    else { return String(localized: "Message") }
    return String(localized: "Message \(roomTitle)")
  }

  /// Only replace externally changed text; ordinary editing preserves selection and undo.
  func synchronizeEditor() {
    let enabled = composer.isDraftLoaded && !voice.isActive
    editorSession.synchronize(
      text: composer.text, enabled: enabled,
      placeholder: placeholder, fontSize: fontSize)
    container.dropDestination.enabled = enabled
    synchronizeInputBar()
    switch composer.reply {
    case .resolved(let target):
      let details = EmbeddedEventDetails.ready(
        content: target.content, sender: target.sender, senderProfile: target.senderProfile,
        timestamp: target.timestamp, eventOrTransactionId: target.eventOrTransactionId)
      container.setReply(details: details)
    case .unresolved:
      container.setReply(
        details: .error(message: String(localized: "The original message isn't loaded.")))
    case nil:
      container.setReply(details: nil)
    }
    synchronizePreviewAttachments()
    container.setAttachments(composer.attachments)
    if container.editor.mentionAutocomplete.query != nil {
      container.editor.updateMentionAutocomplete()
    }
    requestFocus()
  }

  func textDidChange(_ notification: Notification) {
    guard container.editor.isEditable else { return }
    editorSession.textDidChange()
    container.invalidateSizing()
  }

  func requestFocus() {
    editorSession.requestFocus(composer.focusRequest)
  }

  private func synchronizeInputBar() {
    container.attachments.isRemovalEnabled = !composer.isSending
    container.inputBar.update(
      phase: voice.phase, canSend: composer.canSend,
      enabled: composer.isDraftLoaded && timeline.timeline != nil,
      busy: composer.isSending || !importTasks.isEmpty)
    container.invalidateSizing()
  }

  private func record() {
    guard composer.isDraftLoaded, !composer.canSend, !composer.isSending,
      importTasks.isEmpty, timeline.timeline != nil, container.window != nil
    else { return }
    voice.start()
  }

  @objc private func discardRecording() {
    guard voice.isActive else { return }
    container.inputBar.preview.playback.reset()
    voice.discard()
  }

  override func viewWillDisappear() {
    discardRecording()
    super.viewWillDisappear()
  }

  private func showError(_ title: String, error: Error) {
    Logger.composerView.error("\(title): \(error)")
    guard let window = container.window else { return }
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = title
    alert.informativeText = error.localizedDescription
    alert.beginSheetModal(for: window)
  }

  private func submit() {
    guard composer.isDraftLoaded, !composer.isSending, importTasks.isEmpty,
      let inner = timeline.timeline
    else { return }
    let voiceMessage: RecordedVoiceMessage?
    switch voice.phase {
    case .idle: voiceMessage = nil
    case .review(let message):
      container.inputBar.preview.playback.reset()
      voiceMessage = message
    default: return
    }
    let snapshot = composer.captureSubmission(
      content: container.editor.textContent, voiceMessage: voiceMessage)
    let send = composer.submit(timeline: inner, snapshot: snapshot) { [weak self] error in
      if let error {
        if self?.isTornDown == false {
          self?.showError(String(localized: "Couldn’t send message"), error: error)
        } else {
          Logger.composerView.error("Couldn’t send message after leaving the room: \(error)")
        }
      } else if voiceMessage != nil {
        self?.discardRecording()
      }
      self?.synchronizeInputBar()
    }
    guard let send else { return }
    drafts.sending(send)
    synchronizeInputBar()
  }

  private func chooseAttachments() {
    guard composer.isDraftLoaded, !voice.isActive, let window = container.window else { return }
    let panel = NSOpenPanel()
    panel.title = String(localized: "Attach files")
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = true
    panel.beginSheetModal(for: window) { [weak self, weak window] response in
      guard response == .OK, let self, let window, self.container.window === window,
        !self.voice.isActive
      else { return }
      self.importAttachments(panel.urls.map(ComposerAttachmentImporter.Input.file))
    }
  }

  @discardableResult
  func importAttachments(from pasteboard: NSPasteboard) -> Bool {
    guard composer.isDraftLoaded, !voice.isActive else { return false }
    let inputs = ComposerAttachmentInputAdapter.inputs(from: pasteboard)
    guard !inputs.isEmpty else { return false }
    importAttachments(inputs)
    return true
  }

  private func importAttachments(_ inputs: [ComposerAttachmentImporter.Input]) {
    let id = UUID()
    importTasks[id] = Task { [weak self] in
      var attachments: [ComposerAttachment] = []
      var importError: Error?
      for input in inputs {
        guard !Task.isCancelled else { break }
        do { attachments.append(try await ComposerAttachmentImporter.importInput(input)) } catch {
          importError = error
        }
      }
      guard !Task.isCancelled, let self else {
        for attachment in attachments where attachment.storageOwnership == .appOwnedTemporaryFile {
          try? ComposerAttachmentImporter.cleanupTemporaryAttachment(attachment)
        }
        return
      }
      composer.addAttachments(attachments)
      if !attachments.isEmpty { composer.requestTextFocus() }
      importTasks[id] = nil
      synchronizeInputBar()
      if let importError {
        showError(String(localized: "Couldn’t attach file"), error: importError)
      }
    }
    synchronizeInputBar()
  }

  func removeAttachment(id: ComposerAttachment.ID) {
    guard !composer.isSending else { return }
    if previewAttachmentID == id { closePreview() }
    composer.removeAttachment(id: id)
  }

  func tearDown() {
    guard !isTornDown else { return }
    isTornDown = true
    voice.onChange = nil
    discardRecording()
    drafts.tearDown()
    editorSession.tearDown()
    container.editor.endMentionAutocomplete()
    container.editor.mentionCandidateProvider = nil
    container.editor.cancelAvatarLookups()
    for task in importTasks.values { task.cancel() }
    importTasks.removeAll()
    closePreview()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

extension ChatInputViewController: @preconcurrency QLPreviewPanelDataSource {
  func showPreview(id: ComposerAttachment.ID) {
    guard let index = composer.attachments.firstIndex(where: { $0.id == id }),
      let window = container.window, let panel = QLPreviewPanel.shared()
    else { return }
    previewAttachments = composer.attachments
    initialPreviewItemIndex = index
    guard window.makeFirstResponder(container) else {
      closePreview()
      return
    }
    panel.updateController()
    panel.makeKeyAndOrderFront(nil)
    if panel.currentController as AnyObject? === self {
      panel.reloadData()
      panel.currentPreviewItemIndex = index
    }
  }

  private func synchronizePreviewAttachments() {
    guard !previewAttachments.isEmpty,
      previewAttachments.map(\.id) != composer.attachments.map(\.id)
    else { return }
    guard let id = previewAttachmentID,
      let index = composer.attachments.firstIndex(where: { $0.id == id })
    else {
      closePreview()
      return
    }
    previewAttachments = composer.attachments
    initialPreviewItemIndex = index
    if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
      panel.currentController as AnyObject? === self
    {
      panel.reloadData()
      panel.currentPreviewItemIndex = index
    }
  }

  private func closePreview() {
    if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
      panel.currentController as AnyObject? === self
    {
      panel.close()
      if panel.dataSource === self { panel.dataSource = nil }
    }
    previewAttachments = []
    initialPreviewItemIndex = 0
  }

  override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
    MainActor.assumeIsolated { !previewAttachments.isEmpty }
  }

  override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
    MainActor.assumeIsolated {
      panel.dataSource = self
      panel.reloadData()
      panel.currentPreviewItemIndex = initialPreviewItemIndex
    }
  }

  override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
    MainActor.assumeIsolated {
      if panel.dataSource === self { panel.dataSource = nil }
      previewAttachments = []
      initialPreviewItemIndex = 0
    }
  }

  func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewAttachments.count }
  func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
    guard previewAttachments.indices.contains(index) else { return nil }
    return previewAttachments[index].sourceURL as NSURL
  }
}
