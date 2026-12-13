import Foundation

struct AppVersion {
  let displayVersion: String
  let build: String
  /// Build details for the About panel, e.g.
  /// "Local Debug build · 2026-12-13 14:02 · Xcode 27.0 (27A266a) · macOS 27.0 SDK".
  let credits: String

  init(info: [String: Any], timeZone: TimeZone = .current) {
    let version = info["CFBundleShortVersionString"] as? String
    let commit = Self.setting(info["MactrixGitCommit"])
    let label = version.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Development")
    if let commit {
      var shortCommit = commit == "local" ? commit : String(commit.prefix(7))
      if info["MactrixGitDirty"] as? Bool == true {
        shortCommit += "-dirty"
      }
      displayVersion = "\(label) (\(shortCommit))"
    } else {
      displayVersion = label
    }
    build = info["CFBundleVersion"] as? String ?? ""

    var details: [String] = []
    if let configuration = Self.setting(info["MactrixBuildConfiguration"]) {
      if info["MactrixBuildLocal"] as? Bool == true {
        details.append(String(localized: "Local \(configuration) build"))
      } else {
        details.append(String(localized: "\(configuration) build"))
      }
    }
    if let date = Self.sourceDate(info["MactrixSourceDate"], timeZone: timeZone) {
      details.append(date)
    }
    if let xcode = Self.xcodeVersion(info["DTXcode"]) {
      if let xcodeBuild = info["DTXcodeBuild"] as? String, !xcodeBuild.isEmpty {
        details.append("Xcode \(xcode) (\(xcodeBuild))")
      } else {
        details.append("Xcode \(xcode)")
      }
    }
    if let sdk = info["DTSDKName"] as? String, sdk.hasPrefix("macosx"), sdk.count > 6 {
      details.append("macOS \(sdk.dropFirst(6)) SDK")
    }
    credits = details.joined(separator: " · ")
  }

  /// A build setting substituted into Info.plist, or nil when it's empty or wasn't substituted.
  private static func setting(_ value: Any?) -> String? {
    guard let value = value as? String, !value.isEmpty, !value.contains("$(") else { return nil }
    return value
  }

  private static func sourceDate(_ value: Any?, timeZone: TimeZone) -> String? {
    guard let value = value as? String, let date = try? Date(value, strategy: .iso8601) else {
      return nil
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return formatter.string(from: date)
  }

  /// Formats Xcode's `DTXcode` value, e.g. "2700" as "27.0" and "1641" as "16.4.1".
  private static func xcodeVersion(_ value: Any?) -> String? {
    guard let value = value as? String, value.count >= 3, value.allSatisfy(\.isNumber),
      let major = Int(value.dropLast(2))
    else { return nil }
    let minor = value.dropFirst(value.count - 2).prefix(1)
    let patch = value.suffix(1)
    return patch == "0" ? "\(major).\(minor)" : "\(major).\(minor).\(patch)"
  }
}
