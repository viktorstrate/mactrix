import AppKit
import Foundation
import MatrixRustSDK

struct PreparedMediaUpload {
  let parameters: UploadParameters
  let media: AttachmentKind

  var asGalleryItemInfo: GalleryItemInfo {
    get throws {
      switch self.media {
      case .voice:
        // The SDK only supports standalone voice messages.
        throw CocoaError(.featureUnsupported)
      case .audio(let audio):
        GalleryItemInfo.audio(
          audioInfo: audio,
          source: parameters.source,
          caption: parameters.caption,
          formattedCaption: nil,
        )
      case .file(let file):
        GalleryItemInfo.file(
          fileInfo: file,
          source: parameters.source,
          caption: parameters.caption,
          formattedCaption: nil,
        )
      case .image(let image, let thumbnailSource):
        GalleryItemInfo.image(
          imageInfo: image,
          source: parameters.source,
          caption: parameters.caption,
          formattedCaption: nil,
          thumbnailSource: thumbnailSource,
        )
      case .video(let video, let thumbnailSource):
        GalleryItemInfo.video(
          videoInfo: video,
          source: parameters.source,
          caption: parameters.caption,
          formattedCaption: nil,
          thumbnailSource: thumbnailSource,
        )
      }
    }
  }
}

enum ComposerMediaPreparation {
  /// Validate the source without discarding the selected representation metadata.
  @concurrent static func prepare(
    attachment: ComposerAttachment, caption: String, replyID: String?, mentions: Mentions? = nil,
    voiceWaveform: [Float]? = nil
  ) async throws -> PreparedMediaUpload {
    try Task.checkCancellation()
    let size = UInt64(try ComposerAttachmentImporter.validateSource(attachment))
    let source = UploadSource.file(filename: attachment.sourceURL.path)
    let parameters = UploadParameters(
      source: source,
      caption: caption.isEmpty ? nil : caption,
      formattedCaption: nil,
      mentions: mentions,
      inReplyTo: replyID,
      extraContentJson: nil)
    let media: AttachmentKind
    switch attachment.kind {
    case .image:
      media = .image(
        imageInfo: ImageInfo(
          height: attachment.pixelHeight.map(UInt64.init),
          width: attachment.pixelWidth.map(UInt64.init),
          mimetype: attachment.mimeType, size: size, thumbnailInfo: nil, thumbnailSource: nil,
          blurhash: nil, isAnimated: nil),
        thumbnailSource: nil)
    case .video:
      let thumbnail = videoThumbnail(attachment.preview)
      media = .video(
        videoInfo: VideoInfo(
          duration: attachment.duration, height: attachment.pixelHeight.map(UInt64.init),
          width: attachment.pixelWidth.map(UInt64.init), mimetype: attachment.mimeType, size: size,
          thumbnailInfo: thumbnail?.info, thumbnailSource: nil, blurhash: nil),
        thumbnailSource: thumbnail?.source)
    case .audio:
      let info = AudioInfo(duration: attachment.duration, size: size, mimetype: attachment.mimeType)
      media = voiceWaveform.map { .voice(audioInfo: info, waveform: $0) } ?? .audio(audioInfo: info)
    case .file:
      media = .file(
        fileInfo: FileInfo(
          mimetype: attachment.mimeType, size: size, thumbnailInfo: nil, thumbnailSource: nil))
    }
    return PreparedMediaUpload(parameters: parameters, media: media)
  }

  private static func videoThumbnail(_ preview: NSImage?) -> (
    info: ThumbnailInfo, source: UploadSource
  )? {
    guard let bitmap = preview?.cgImage(forProposedRect: nil, context: nil, hints: nil),
      let data = NSBitmapImageRep(cgImage: bitmap).representation(
        using: .jpeg, properties: [.compressionFactor: 0.8])
    else { return nil }
    let info = ThumbnailInfo(
      height: UInt64(bitmap.height), width: UInt64(bitmap.width), mimetype: "image/jpeg",
      size: UInt64(data.count))
    return (info, .data(bytes: data, filename: "thumbnail.jpg"))
  }
}
