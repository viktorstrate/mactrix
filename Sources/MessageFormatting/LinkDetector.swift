import Foundation

/// Attaches `.link` attributes to bare `http`, `https`, and `mailto` URLs without overriding existing links.
@MainActor
public enum LinkDetector {
  private static let detector = try? NSDataDetector(
    types: NSTextCheckingResult.CheckingType.link.rawValue)
  private static let allowedSchemes: Set<String> = ["http", "https", "mailto"]

  public static func linkifyingBareURLs(in text: NSAttributedString) -> NSAttributedString {
    guard let detector, text.length > 0 else { return text }
    let result = NSMutableAttributedString(attributedString: text)
    let whole = NSRange(location: 0, length: result.length)
    for match in detector.matches(in: result.string, range: whole) {
      guard let url = match.url, allowedSchemes.contains(url.scheme?.lowercased() ?? "") else {
        continue
      }
      var hasExistingLink = false
      result.enumerateAttribute(.link, in: match.range) { value, _, stop in
        if value != nil {
          hasExistingLink = true
          stop.pointee = true
        }
      }
      if !hasExistingLink {
        result.addAttribute(.link, value: url, range: match.range)
      }
    }
    return result
  }
}
