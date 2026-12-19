import AppKit

/// Shared metrics for both timeline rendering and row measurement.
@MainActor
enum TimelineTypography {
  static let compactMessagesKey = "timelineCompactMessages"

  static var fontSize: CGFloat {
    CGFloat(UserDefaults.standard.object(forKey: "fontSize") as? Int ?? 13)
  }

  static var isCompact: Bool {
    UserDefaults.standard.bool(forKey: compactMessagesKey)
  }

  static var timestampColumnWidth: CGFloat { scaled(48) }

  static var messageVerticalPadding: CGFloat { isCompact ? 1 : 4 }

  static func messageSectionSpacing(_ regular: CGFloat) -> CGFloat {
    isCompact ? 4 : regular
  }

  static func scaled(_ size: CGFloat) -> CGFloat {
    size * fontSize / 13
  }
}
