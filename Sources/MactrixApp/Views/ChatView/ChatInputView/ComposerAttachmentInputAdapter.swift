import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Selects supported representations; the importer validates and stores their bytes.
@MainActor
enum ComposerAttachmentInputAdapter {
  static var dragTypes: [NSPasteboard.PasteboardType] {
    ([
      UTType.fileURL.identifier, UTType.pdf.identifier, UTType.audio.identifier,
      UTType.movie.identifier, UTType.video.identifier,
    ]
      + (CGImageSourceCopyTypeIdentifiers() as? [String] ?? []))
      .map { NSPasteboard.PasteboardType($0) }
  }

  static func attachmentOperation(
    from pasteboard: NSPasteboard, sourceOperations: NSDragOperation, enabled: Bool
  ) -> NSDragOperation {
    enabled && sourceOperations.contains(.copy) && canImportAttachments(from: pasteboard)
      ? .copy : []
  }

  private static func rawTypes(_ identifiers: [String]) -> [UTType] {
    let all = identifiers.compactMap(ComposerAttachmentImporter.supportedRawType)
    // Prefer a movie or audio stream over an accompanying poster image.
    let media = all.filter(ComposerAttachmentImporter.isAudiovisual)
    let types = all.filter { !ComposerAttachmentImporter.isAudiovisual($0) }
    return media + types.filter { $0 == .pdf } + types.filter { $0 == .png }
      + types.filter { $0 != .pdf && $0 != .png && $0 != .tiff }
      + types.filter { $0 == .tiff }
  }

  private static func containsText(_ identifiers: [String]) -> Bool {
    // Only plain text competes with attachments, the editor rejects HTML and RTF.
    identifiers.contains { UTType($0)?.conforms(to: .plainText) == true }
  }

  private static func canImport(_ identifiers: [String]) -> Bool {
    if identifiers.contains(UTType.fileURL.identifier) { return true }
    return !containsText(identifiers) && !rawTypes(identifiers).isEmpty
  }

  /// Validation uses advertised types only: no data requests, decoding, or file access.
  static func canImportAttachments(from pasteboard: NSPasteboard) -> Bool {
    canImport(advertisedTypes(from: pasteboard))
  }

  private static func advertisedTypes(from pasteboard: NSPasteboard) -> [String] {
    (pasteboard.types ?? []).map(\.rawValue)
      + (pasteboard.pasteboardItems ?? []).flatMap { $0.types.map(\.rawValue) }
  }

  /// Capture supported bytes before another copy can replace the pasteboard.
  static func inputs(from pasteboard: NSPasteboard)
    -> [ComposerAttachmentImporter.Input]
  {
    let identifiers = advertisedTypes(from: pasteboard)
    if identifiers.contains(UTType.fileURL.identifier) {
      let urls =
        pasteboard.readObjects(
          forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
      return urls.map { ComposerAttachmentImporter.captureFile(at: $0) }
    }
    guard !containsText(identifiers) else { return [] }
    let items = pasteboard.pasteboardItems ?? []
    let inputs = items.compactMap { item in
      rawInput(types: item.types, data: item.data(forType:))
    }
    guard inputs.isEmpty, items.count <= 1 else { return inputs }
    return rawInput(types: pasteboard.types ?? [], data: pasteboard.data(forType:)).map { [$0] }
      ?? []
  }

  private static func rawInput(
    types: [NSPasteboard.PasteboardType], data: (NSPasteboard.PasteboardType) -> Data?
  ) -> ComposerAttachmentImporter.Input? {
    var representations: [ComposerAttachmentImporter.RawRepresentation] = []
    for type in rawTypes(types.map(\.rawValue)) {
      guard let bytes = data(.init(type.identifier)), !bytes.isEmpty else { continue }
      representations.append(.init(data: bytes, type: type))
      // Avoid materializing alternate encodings and poster images for a movie.
      // Only image representations need a fallback when their headers don't match.
      if ComposerAttachmentImporter.isAudiovisual(type) || type == .pdf { break }
    }
    return representations.isEmpty ? nil : .rawRepresentations(representations)
  }

}
