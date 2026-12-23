import AppKit
import Testing

@testable import MactrixApp

@MainActor
struct ComposerEditorSessionTests {
  private final class Delegate: NSObject, NSTextViewDelegate {
    let session: ComposerEditorSession

    init(session: ComposerEditorSession) { self.session = session }

    func textDidChange(_ notification: Notification) { session.textDidChange() }
  }

  private let editor = ComposerMentionTextView()
  private let composer = ChatComposerState()
  private let session: ComposerEditorSession
  private let delegate: Delegate

  init() {
    session = ComposerEditorSession(editor: editor, composer: composer)
    delegate = Delegate(session: session)
    editor.delegate = delegate
  }

  @Test func unrelatedUpdatesKeepMarkedText() {
    compose("ni", after: "Hello ")

    synchronize()

    #expect(editor.hasMarkedText())
    #expect(editor.markedRange() == NSRange(location: 6, length: 2))
    #expect(editor.string == "Hello ni")
    #expect(composer.text == "Hello ")
  }

  @Test func committingMarkedTextUpdatesTheComposer() {
    compose("ni", after: "Hello ")
    synchronize()

    editor.insertText("你", replacementRange: editor.markedRange())
    synchronize()

    #expect(!editor.hasMarkedText())
    #expect(editor.string == "Hello 你")
    #expect(composer.text == "Hello 你")
  }

  @Test(arguments: ["", "Restored draft"])
  func composerChangesReplaceMarkedText(text: String) {
    compose("ni", after: "Hello ")

    composer.text = text
    synchronize()

    #expect(!editor.hasMarkedText())
    #expect(editor.string == text)
    #expect(composer.text == text)
  }

  @Test func composerChangesReplaceCommittedText() {
    editor.insertText("Hello", replacementRange: editor.selectedRange())
    #expect(composer.text == "Hello")

    composer.text = ""
    synchronize()

    #expect(editor.string.isEmpty)
  }

  private func compose(_ markedText: String, after text: String) {
    composer.text = text
    synchronize()
    editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
    editor.setMarkedText(
      markedText, selectedRange: NSRange(location: markedText.utf16.count, length: 0),
      replacementRange: editor.selectedRange())
  }

  private func synchronize() {
    session.synchronize(text: composer.text, enabled: true, placeholder: "Message", fontSize: 13)
  }
}
