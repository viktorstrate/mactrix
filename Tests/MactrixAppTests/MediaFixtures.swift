import AVFoundation
import CoreVideo
import Foundation
import Testing

@testable import MactrixApp

/// Small local fixtures without microphone access, bundled media, or network dependencies.
enum MediaFixtures {
  static func writeAudio(to url: URL) throws {
    let output = try AVAudioFile(
      forWriting: url,
      settings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100,
        AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000,
      ])
    let samples = try #require(
      AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: 88200))
    samples.frameLength = samples.frameCapacity
    let channel = try #require(samples.floatChannelData?[0])
    channel.update(repeating: 0, count: Int(samples.frameLength))
    try output.write(from: samples)
    output.close()
  }

  /// The recorded frame is bright on the left, which becomes the top once rotated upright.
  @MainActor static func writePortraitVideo(to url: URL) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 96,
      ])
    input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 96, ty: 0)
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: nil)
    writer.add(input)
    try #require(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    var pixelBuffer: CVPixelBuffer?
    let result = CVPixelBufferCreate(nil, 160, 96, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
    try #require(result == kCVReturnSuccess)
    let buffer = try #require(pixelBuffer)
    CVPixelBufferLockBaseAddress(buffer, [])
    let pixels = try #require(CVPixelBufferGetBaseAddress(buffer))
    let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
    for row in 0..<96 {
      memset(pixels + row * rowBytes, 0xe0, 80 * 4)
      memset(pixels + row * rowBytes + 80 * 4, 0x20, 80 * 4)
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    try await waitFor { input.isReadyForMoreMediaData }
    try #require(adaptor.append(buffer, withPresentationTime: .zero))
    writer.endSession(atSourceTime: CMTime(seconds: 2, preferredTimescale: 600))
    input.markAsFinished()
    await writer.finishWriting()
    try #require(writer.status == .completed)
  }

  /// Describes a clip for views that never open the file.
  static func voiceMessage(duration: TimeInterval = 2) -> RecordedVoiceMessage {
    let url = URL(fileURLWithPath: "/tmp/clip.m4a")
    let clip = ComposerAttachment(
      sourceURL: url, filename: "clip.m4a", contentType: .mpeg4Audio, byteCount: 123, kind: .audio,
      storageOwnership: .externalUserFile, deduplicationIdentity: .absolutePath(url.path),
      duration: duration)
    return RecordedVoiceMessage(attachment: clip, waveform: [0.2, 0.6, 0.3])
  }

  @MainActor
  static func waitFor(
    sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool
  ) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !condition() && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(condition(), "Timed out after 5 seconds", sourceLocation: sourceLocation)
  }
}
