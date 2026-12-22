import AVFoundation
import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ComposerAttachmentImporter {
  enum ImportError: LocalizedError {
    case notFileURL(URL)
    case notReadableRegularFile(URL)
    case invalidDraftSource(String)
    case cleanupRefused(URL)
    case invalidRawRepresentation

    var errorDescription: String? {
      switch self {
      case .notFileURL, .notReadableRegularFile, .invalidDraftSource:
        String(localized: "The attachment is no longer available.")
      case .cleanupRefused(let url): "Refusing to remove externally-owned attachment: \(url.path)"
      case .invalidRawRepresentation:
        String(localized: "The attachment's file type isn't recognized.")
      }
    }
  }

  private static let temporaryDirectoryName = "MactrixComposerAttachments"
  private static let previewMaximumPixelSize = 512

  /// Imports one readable regular file. This method performs file and media work off the main actor.
  @concurrent static func importFile(
    at url: URL,
    storageOwnership: ComposerAttachment.StorageOwnership = .externalUserFile,
    mimeType: String? = nil, typeIdentifier: String? = nil,
    kind: ComposerAttachment.Kind? = nil
  ) async throws -> ComposerAttachment {
    try Task.checkCancellation()
    if storageOwnership == .appOwnedTemporaryFile { try requireTemporaryFile(url) }
    return try await inspectFile(
      at: url, storageOwnership: storageOwnership,
      mimeType: mimeType, typeIdentifier: typeIdentifier, kind: kind)
  }

  enum Input: Sendable {
    case file(URL)
    case capturedFile(Result<FileHandle, Error>, filename: String)
    case rawRepresentations([RawRepresentation])
  }

  struct RawRepresentation: Sendable {
    let data: Data
    let type: UTType
  }

  @concurrent static func importInput(_ input: Input) async throws -> ComposerAttachment {
    try Task.checkCancellation()
    switch input {
    case .file(let url):
      return try await storeFile(openFile(at: url), filename: url.lastPathComponent)
    case .capturedFile(let file, let filename):
      return try await storeFile(file.get(), filename: filename)
    case .rawRepresentations(let representations):
      for representation in representations {
        do {
          return try await importRawData(representation)
        } catch ImportError.invalidRawRepresentation {
          continue
        }
      }
      throw ImportError.invalidRawRepresentation
    }
  }

  private static let imageTypeIdentifiers = Set(
    CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])

  static func supportedRawType(for identifier: String) -> UTType? {
    guard let type = UTType(identifier),
      type == .pdf || isAudiovisual(type)
        || (type.conforms(to: .image) && imageTypeIdentifiers.contains(type.identifier)),
      type.preferredMIMEType != nil, type.preferredFilenameExtension != nil
    else { return nil }
    return type
  }

  static func isAudiovisual(_ type: UTType) -> Bool {
    type.conforms(to: .audio) || type.conforms(to: .movie) || type.conforms(to: .video)
  }

  /// Inspect image headers for representation fallback, without requiring a successful decode.
  /// PDFs are opaque file attachments: encryption or renderability must not gate uploading.
  private static func rawImageSource(_ data: Data, advertisedType: UTType) throws -> CGImageSource?
  {
    guard !data.isEmpty, supportedRawType(for: advertisedType.identifier) != nil else {
      throw ImportError.invalidRawRepresentation
    }
    if advertisedType == .pdf || isAudiovisual(advertisedType) { return nil }
    guard let source = CGImageSourceCreateWithData(data as CFData, imageSourceOptions),
      let identifier = CGImageSourceGetType(source), UTType(identifier as String) == advertisedType
    else { throw ImportError.invalidRawRepresentation }
    return source
  }

  private static func importRawData(_ representation: RawRepresentation) async throws
    -> ComposerAttachment
  {
    let type = representation.type
    let source = try rawImageSource(representation.data, advertisedType: type)
    return try await storeData(
      representation.data, filename: nil,
      mimeType: type.preferredMIMEType, typeIdentifier: type.identifier, kind: nil,
      imageSource: source)
  }

  /// Stores the selected encoded representation verbatim. Decoding is optional.
  @concurrent static func importData(
    _ data: Data, filename: String? = nil, mimeType: String? = nil,
    typeIdentifier: String? = nil, kind: ComposerAttachment.Kind? = nil
  ) async throws -> ComposerAttachment {
    try Task.checkCancellation()
    let declared = declaredType(mimeType: mimeType, typeIdentifier: typeIdentifier)
    let source =
      shouldInspectImage(declaredType: declared, kind: kind)
      ? CGImageSourceCreateWithData(data as CFData, imageSourceOptions) : nil
    return try await storeData(
      data, filename: filename, mimeType: mimeType, typeIdentifier: typeIdentifier, kind: kind,
      imageSource: source)
  }

  private static func storeData(
    _ data: Data, filename: String?, mimeType: String?, typeIdentifier: String?,
    kind: ComposerAttachment.Kind?, imageSource: CGImageSource?
  ) async throws -> ComposerAttachment {
    let type =
      declaredType(mimeType: mimeType, typeIdentifier: typeIdentifier)
      ?? imageSource.flatMap { CGImageSourceGetType($0) }.flatMap { UTType($0 as String) }
    let proposedName =
      filename
      ?? "Attachment \(SHA256.hash(data: data).prefix(6).map { String(format: "%02x", $0) }.joined())"
      + (type?.preferredFilenameExtension.map { "." + $0 } ?? "")
    let url = try makeTemporaryURL(filename: proposedName)
    do {
      try Task.checkCancellation()
      try data.write(to: url, options: .atomic)
      return try await inspectFile(
        at: url, storageOwnership: .appOwnedTemporaryFile,
        mimeType: mimeType, typeIdentifier: typeIdentifier, kind: kind,
        data: data, imageSource: imageSource)
    } catch {
      try? removeTemporaryFile(at: url)
      throw error
    }
  }

  static func makeTemporaryURL(filename: String) throws -> URL {
    let basename = try sanitizedFilename(filename)
    let directory = temporaryDirectoryURL().appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appendingPathComponent(basename)
  }

  /// Drag access can expire when performDragOperation returns. Open the source now
  /// and stream it off the main actor, even if the provider removes its temporary URL.
  static func captureFile(at url: URL) -> Input {
    // Preserve failures so a mixed drop reports missing items along with the successes.
    .capturedFile(Result { try openFile(at: url) }, filename: url.lastPathComponent)
  }

  private static func openFile(at url: URL) throws -> FileHandle {
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    return try FileHandle(forReadingFrom: readableRegularFile(at: url).url)
  }

  private static func storeFile(_ file: FileHandle, filename: String) async throws
    -> ComposerAttachment
  {
    defer { try? file.close() }
    let copy = try makeTemporaryURL(filename: filename)
    do {
      guard FileManager.default.createFile(atPath: copy.path, contents: nil) else {
        throw CocoaError(.fileWriteUnknown)
      }
      let output = try FileHandle(forWritingTo: copy)
      let digest = try contentDigest(of: file, filename: filename, copyingTo: output)
      try output.close()
      return try await inspectFile(
        at: copy, storageOwnership: .appOwnedTemporaryFile, mimeType: nil, typeIdentifier: nil,
        kind: nil, copiedDigest: digest)
    } catch {
      try? removeTemporaryFile(at: copy)
      throw error
    }
  }

  private static func sanitizedFilename(_ filename: String) throws -> String {
    let basename = (filename as NSString).lastPathComponent
    guard !basename.isEmpty, basename != ".", basename != "..", !basename.contains("\0") else {
      throw ImportError.invalidDraftSource(filename)
    }
    return basename
  }

  private static func filenameDigest(_ filename: String) -> SHA256 {
    var digest = SHA256()
    // Retain the filename+bytes identity, including bytes-only identities for legacy clipboard drafts.
    if !filename.hasPrefix("Clipboard Image ") {
      digest.update(data: Data(filename.utf8))
      digest.update(data: Data([0]))
    }
    return digest
  }

  private static func contentDigest(_ data: Data, filename: String) -> String {
    var digest = filenameDigest(filename)
    digest.update(data: data)
    return digest.finalize().map { String(format: "%02x", $0) }.joined()
  }

  private static func contentDigest(
    of file: FileHandle, filename: String, copyingTo output: FileHandle
  )
    throws -> String
  {
    var digest = filenameDigest(filename)
    while let chunk = try file.read(upToCount: 1_048_576), !chunk.isEmpty {
      try Task.checkCancellation()
      try output.write(contentsOf: chunk)
      digest.update(data: chunk)
    }
    return digest.finalize().map { String(format: "%02x", $0) }.joined()
  }

  /// File import and receiver eligibility use the same resolved-file rules.
  static func readableRegularFile(at inputURL: URL) throws -> (url: URL, values: URLResourceValues)
  {
    guard inputURL.isFileURL else { throw ImportError.notFileURL(inputURL) }
    var url = inputURL.standardizedFileURL.resolvingSymlinksInPath()
    url.removeAllCachedResourceValues()
    guard FileManager.default.isReadableFile(atPath: url.path),
      let values = try? url.resourceValues(forKeys: [
        .isRegularFileKey, .fileSizeKey, .fileResourceIdentifierKey,
      ]),
      values.isRegularFile == true
    else { throw ImportError.notReadableRegularFile(inputURL) }
    return (url, values)
  }

  static func validateSource(_ attachment: ComposerAttachment) throws -> Int64 {
    var url = attachment.sourceURL
    url.removeAllCachedResourceValues()
    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard url.isFileURL, values.isRegularFile == true,
      FileManager.default.isReadableFile(atPath: url.path), let size = values.fileSize
    else { throw ImportError.notReadableRegularFile(url) }
    return Int64(size)
  }

  static func cleanupTemporaryAttachment(_ attachment: ComposerAttachment) throws {
    guard attachment.storageOwnership == .appOwnedTemporaryFile else {
      throw ImportError.cleanupRefused(attachment.sourceURL)
    }
    try removeTemporaryFile(at: attachment.sourceURL)
  }

  private static func requireTemporaryFile(_ url: URL) throws {
    guard
      url.standardizedFileURL.path.hasPrefix(temporaryDirectoryURL().standardizedFileURL.path + "/")
    else {
      throw ImportError.cleanupRefused(url)
    }
  }

  static func removeTemporaryFile(at url: URL) throws {
    try requireTemporaryFile(url)
    if FileManager.default.fileExists(atPath: url.path) {
      try FileManager.default.removeItem(at: url)
    }
    let parent = url.deletingLastPathComponent()
    if parent.deletingLastPathComponent().standardizedFileURL
      == temporaryDirectoryURL().standardizedFileURL,
      UUID(uuidString: parent.lastPathComponent) != nil,
      (try? FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty) == true
    {
      try? FileManager.default.removeItem(at: parent)
    }
  }

  private static func temporaryDirectoryURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(temporaryDirectoryName, isDirectory: true)
  }

  private static var imageSourceOptions: CFDictionary {
    [kCGImageSourceShouldCache: false] as CFDictionary
  }

  private static func declaredType(mimeType: String?, typeIdentifier: String?) -> UTType? {
    mimeType.flatMap { UTType(mimeType: $0) } ?? typeIdentifier.flatMap { UTType($0) }
  }

  private static func shouldInspectImage(
    declaredType: UTType?, kind: ComposerAttachment.Kind?
  ) -> Bool {
    declaredType == nil || declaredType?.conforms(to: .image) == true || kind == .image
  }

  private static func inspectFile(
    at inputURL: URL,
    storageOwnership: ComposerAttachment.StorageOwnership,
    mimeType: String?, typeIdentifier: String?, kind requestedKind: ComposerAttachment.Kind?,
    data: Data? = nil, imageSource capturedSource: CGImageSource? = nil, copiedDigest: String? = nil
  ) async throws -> ComposerAttachment {
    try Task.checkCancellation()
    let (url, values) = try readableRegularFile(at: inputURL)
    let declared = declaredType(mimeType: mimeType, typeIdentifier: typeIdentifier)
    // Byte inputs have already been inspected. Don't ask ImageIO to open a large
    // movie or interpret audio cover art as an image attachment.
    let fileType = UTType(filenameExtension: url.pathExtension)
    let fallbackMIME = mediaMIMEType(forExtension: url.pathExtension)
    let mediaFile = fileType.map(isAudiovisual) == true || fallbackMIME != nil
    let source =
      data != nil
      ? capturedSource
      : (!mediaFile && shouldInspectImage(declaredType: declared, kind: requestedKind)
        ? CGImageSourceCreateWithURL(url as CFURL, imageSourceOptions) : nil)
    let detected =
      declared?.preferredMIMEType == nil
      ? source.flatMap { CGImageSourceGetType($0) }.flatMap { UTType($0 as String) } : nil
    let type = declared ?? detected ?? fileType ?? .data
    var resolvedMIME =
      mimeType ?? declared?.preferredMIMEType ?? detected?.preferredMIMEType
      ?? fallbackMIME ?? type.preferredMIMEType ?? "application/octet-stream"
    var kind = requestedKind ?? attachmentKind(for: type, mimeType: resolvedMIME)
    let identity: ComposerAttachment.DeduplicationIdentity
    if let copiedDigest {
      identity = .contentDigest(copiedDigest)
    } else if let data {
      identity = .contentDigest(contentDigest(data, filename: inputURL.lastPathComponent))
    } else {
      identity = deduplicationIdentity(for: url, resourceIdentifier: values.fileResourceIdentifier)
    }
    let metadata = await mediaMetadata(
      for: url, kind: kind, mimeType: resolvedMIME, imageSource: source)
    // Audio-only MPEG-4 and WebM files share their extension with movies.
    if requestedKind == nil, metadata.audioOnly {
      kind = .audio
      if resolvedMIME.hasPrefix("video/") {
        resolvedMIME = "audio/" + resolvedMIME.dropFirst("video/".count)
      }
    }

    return ComposerAttachment(
      sourceURL: url,
      filename: inputURL.lastPathComponent,
      contentType: type,
      byteCount: values.fileSize.map(Int64.init),
      kind: kind,
      storageOwnership: storageOwnership,
      deduplicationIdentity: identity,
      pixelWidth: metadata.width,
      pixelHeight: metadata.height,
      duration: metadata.duration,
      preview: metadata.preview,
      mimeType: resolvedMIME
    )
  }

  // Some of these types are dynamic or have no preferred MIME type on older systems.
  private static func mediaMIMEType(forExtension ext: String) -> String? {
    switch ext.lowercased() {
    case "m4a", "m4b": "audio/mp4"
    case "ogg", "oga", "opus": "audio/ogg"
    case "weba": "audio/webm"
    case "wav": "audio/wav"
    case "flac": "audio/flac"
    case "caf": "audio/x-caf"
    case "ogv": "video/ogg"
    case "mkv": "video/x-matroska"
    case "webm": "video/webm"
    default: nil
    }
  }

  private static func attachmentKind(for type: UTType, mimeType: String) -> ComposerAttachment.Kind
  {
    if mimeType.hasPrefix("audio/") { return .audio }
    if mimeType.hasPrefix("video/") { return .video }
    if type.conforms(to: .image) { return .image }
    if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
    if type.conforms(to: .audio) { return .audio }
    return .file
  }

  private static func deduplicationIdentity(for url: URL, resourceIdentifier: Any?)
    -> ComposerAttachment.DeduplicationIdentity
  {
    if let resourceIdentifier {
      return .fileSystemResourceIdentifier(String(describing: resourceIdentifier))
    }
    let canonicalURL = url.standardizedFileURL.resolvingSymlinksInPath()
    if canonicalURL.isFileURL { return .canonicalURL(canonicalURL.absoluteString) }
    return .absolutePath(canonicalURL.path)
  }

  private struct MediaMetadata {
    var width: Int?
    var height: Int?
    var duration: TimeInterval?
    var preview: NSImage?
    var audioOnly = false
  }

  private static func mediaMetadata(
    for url: URL, kind: ComposerAttachment.Kind, mimeType: String, imageSource: CGImageSource?
  ) async -> MediaMetadata {
    switch kind {
    case .image:
      return imageMetadata(from: imageSource)
    case .video, .audio:
      if mimeType == "audio/webm" || mimeType == "video/webm",
        let metadata = WebMMetadata(url: url)
      {
        return MediaMetadata(
          width: metadata.width, height: metadata.height, duration: metadata.duration,
          audioOnly: metadata.audioOnly)
      }
      let asset = AVURLAsset(attachmentURL: url)
      let duration = (try? await asset.load(.duration).seconds).flatMap {
        $0.isFinite && $0 > 0 ? $0 : nil
      }
      guard kind == .video else { return MediaMetadata(duration: duration) }
      guard let track = try? await asset.loadTracks(withMediaType: .video).first else {
        let audioOnly = (try? await asset.loadTracks(withMediaType: .audio).isEmpty) == false
        return MediaMetadata(duration: duration, audioOnly: audioOnly)
      }
      let size = try? await track.load(.naturalSize)
      let transform = (try? await track.load(.preferredTransform)) ?? .identity
      let displaySize = size?.applying(transform)
      return MediaMetadata(
        width: displaySize.flatMap { Int(exactly: abs($0.width).rounded()) },
        height: displaySize.flatMap { Int(exactly: abs($0.height).rounded()) },
        duration: duration, preview: await videoPreview(for: asset))
    case .file:
      return MediaMetadata()
    }
  }

  private static func imageMetadata(from source: CGImageSource?) -> MediaMetadata {
    guard let source else { return MediaMetadata() }
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let width = properties?[kCGImagePropertyPixelWidth] as? Int
    let height = properties?[kCGImagePropertyPixelHeight] as? Int
    let preview =
      (try? source.orientedBitmap(maximumPixelSize: previewMaximumPixelSize))
      .map { NSImage(cgImage: $0, size: .zero) }
    return MediaMetadata(width: width, height: height, preview: preview)
  }

  private static func videoPreview(for asset: AVAsset) async -> NSImage? {
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: previewMaximumPixelSize, height: previewMaximumPixelSize)
    guard let image = try? await generator.image(at: .zero).image else { return nil }
    return NSImage(cgImage: image, size: .zero)
  }

}
