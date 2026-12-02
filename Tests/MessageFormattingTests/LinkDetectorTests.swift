import Foundation
import MessageFormatting
import Testing

@MainActor
struct LinkDetectorTests {
  private func linkRanges(in text: NSAttributedString) -> [String] {
    var matches: [String] = []
    text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) {
      value, range, _ in
      if value != nil {
        matches.append((text.string as NSString).substring(with: range))
      }
    }
    return matches
  }

  @Test func detectsBareHTTPAndWWWLinks() {
    let input = NSAttributedString(string: "See https://example.org/docs and www.example.com ok")
    let out = LinkDetector.linkifyingBareURLs(in: input)
    #expect(linkRanges(in: out) == ["https://example.org/docs", "www.example.com"])
  }

  @Test func leavesPlainTextUnchanged() {
    let out = LinkDetector.linkifyingBareURLs(in: NSAttributedString(string: "no links here"))
    #expect(linkRanges(in: out).isEmpty)
  }

  @Test func preservesExistingLinkTarget() {
    let input = NSMutableAttributedString(string: "see https://a.example")
    let range = NSRange(location: 4, length: 17)
    let original = URL(string: "https://b.example")!
    input.addAttribute(.link, value: original, range: range)

    let out = LinkDetector.linkifyingBareURLs(in: input)
    #expect(out.attribute(.link, at: 5, effectiveRange: nil) as? URL == original)
  }
}
