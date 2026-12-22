import Foundation

/// AVFoundation doesn't expose WebM tracks on all supported systems. Read only the
/// leading EBML metadata, without scanning encoded frames or trusting element sizes.
struct WebMMetadata {
  let audioOnly: Bool
  var width: Int?
  var height: Int?
  var duration: TimeInterval?

  init?(url: URL) {
    guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? file.close() }
    guard let header = try? file.read(upToCount: 256 * 1024) else { return nil }
    var document = Elements(bytes: ArraySlice(header))
    guard document.next()?.id == 0x1A45_DFA3,
      let segment = document.first(where: { $0.id == 0x1853_8067 })
    else { return nil }

    var hasAudio = false
    var hasVideo = false
    for element in segment {
      if element.id == 0x1F43_B675 { break }  // Cluster
      if element.id == 0x1549_A966 {  // Info
        let scale = element.integer(0x2AD7B1) ?? 1_000_000
        if let ticks = element.first(where: { $0.id == 0x4489 })?.float {
          let seconds = ticks * Double(scale) / 1_000_000_000
          if seconds > 0, seconds < Double(Int.max) { duration = seconds }
        }
      } else if element.id == 0x1654_AE6B {  // Tracks
        for entry in element where entry.id == 0xAE {
          switch entry.integer(0x83) {  // TrackType
          case 1:
            hasVideo = true
            let video = entry.first { $0.id == 0xE0 }
            width = video?.integer(0xB0)
            height = video?.integer(0xBA)
          case 2: hasAudio = true
          default: break
          }
        }
      }
    }
    guard hasAudio || hasVideo else { return nil }
    audioOnly = hasAudio && !hasVideo
  }

  /// EBML IDs retain their length marker. Sizes omit it. Only the Segment may
  /// extend beyond the prefix we read, including streams of unknown length.
  private struct Elements: Sequence, IteratorProtocol {
    var id = 0
    var bytes: ArraySlice<UInt8>

    mutating func next() -> Elements? {
      guard let id = readVInt(isID: true), let size = readVInt(isID: false),
        size <= bytes.count || id == 0x1853_8067
      else { return nil }
      let payload = bytes.prefix(Swift.min(size, bytes.count))
      bytes = bytes.dropFirst(payload.count)
      return Elements(id: id, bytes: payload)
    }

    private mutating func readVInt(isID: Bool) -> Int? {
      guard let first = bytes.popFirst() else { return nil }
      let extraBytes = first.leadingZeroBitCount
      guard extraBytes < (isID ? 4 : 8), extraBytes <= bytes.count else { return nil }
      var value = Int(isID ? first : first & (0x7F >> extraBytes))
      for _ in 0..<extraBytes { value = (value << 8) | Int(bytes.removeFirst()) }
      // An all-ones size is the EBML sentinel for a stream of unknown length.
      if !isID, value == (1 << (7 * (extraBytes + 1))) - 1 { return Int.max }
      return value
    }

    func integer(_ id: Int) -> Int? {
      guard let value = first(where: { $0.id == id }), (1...8).contains(value.bytes.count)
      else { return nil }
      return Int(exactly: value.bits)
    }

    private var bits: UInt64 { bytes.reduce(0) { ($0 << 8) | UInt64($1) } }

    var float: Double? {
      switch bytes.count {
      case 4: Double(Float(bitPattern: UInt32(bits)))
      case 8: Double(bitPattern: bits)
      default: nil
      }
    }
  }
}
