import Foundation

enum AudioWaveform {
  /// Map the recorder's average power in dBFS onto the SDK's unit interval.
  static func level(decibels: Float) -> Float {
    guard decibels.isFinite else { return 0 }
    return min(1, max(0, (decibels + 60) / 60))
  }

  /// Preserve short peaks in each time bucket, even in a long recording.
  static func peaks(_ samples: [Float], limit: Int = 100) -> [Float] {
    guard limit > 0 else { return [] }
    guard samples.count > limit else { return samples }
    return (0..<limit).map { index in
      let start = index * samples.count / limit
      let end = (index + 1) * samples.count / limit
      return samples[start..<end].max() ?? 0
    }
  }

  static func received(_ samples: [UInt16]) -> [Float] {
    peaks(samples.map { min(1, Float($0) / 1024) })
  }
}

enum MediaDuration {
  /// Metadata can be a few milliseconds short of a full second after encoding.
  static func length(_ duration: TimeInterval?) -> String {
    guard let duration, duration > 0 else { return text(duration) }
    return text(max(1, duration.rounded()))
  }

  static func text(_ duration: TimeInterval?) -> String {
    guard let duration, duration >= 0, let seconds = Int(exactly: duration.rounded(.down)) else {
      return "–:––"
    }
    if seconds >= 3600 {
      return String(format: "%ld:%02ld:%02ld", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
    return String(format: "%ld:%02ld", seconds / 60, seconds % 60)
  }
}
