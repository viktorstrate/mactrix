import Foundation
import MatrixRustSDK
import Testing

@testable import MactrixApp

@MainActor
struct MessageImageContentViewStickerTests {
  @Test func stickerMapsToImageContentWithoutCaption() throws {
    let source = try MediaSource.fromUrl(url: "mxc://example.org/sticker")
    let info = ImageInfo(
      height: 256, width: 256, mimetype: "image/webp", size: nil, thumbnailInfo: nil,
      thumbnailSource: nil, blurhash: nil, isAnimated: nil)
    let content = MsgLikeContent(
      kind: .sticker(body: "Waving cat", info: info, source: source), inReplyTo: nil,
      threadRoot: nil, threadSummary: nil)

    #expect(MessageImageContentView.supports(content: content))
    let image = try #require(MessageImageContentView.image(from: content))
    #expect(image.filename == "Waving cat")
    #expect(image.source.url() == "mxc://example.org/sticker")
    #expect(image.info?.width == 256)
    #expect(image.caption == nil)
    #expect(MessageImageContentView().height(for: content, width: 300) > 0)
  }
}
