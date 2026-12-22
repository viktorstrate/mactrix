import AVFoundation
import Foundation

@MainActor
protocol VoiceRecorder: AnyObject {
  var url: URL { get }
  var isRecording: Bool { get }
  var currentTime: TimeInterval { get }
  func record() -> Bool
  func updateMeters()
  func averagePower(forChannel channelNumber: Int) -> Float
  func stop()
}

extension AVAudioRecorder: VoiceRecorder {}

/// A recording isn't a regular audio draft or a gallery item. Keep its temporary file
/// alive through the SDK's enqueue operation, even if the room closes during submission.
final class RecordedVoiceMessage: Sendable {
  let attachment: ComposerAttachment
  let waveform: [Float]

  init(attachment: ComposerAttachment, waveform: [Float]) {
    self.attachment = attachment
    self.waveform = waveform
  }

  deinit { try? ComposerAttachmentImporter.cleanupTemporaryAttachment(attachment) }
}

@MainActor
final class VoiceRecordingSession {
  enum Phase {
    case idle, requestingPermission
    case recording(any VoiceRecorder)
    case preparing(URL)
    case review(RecordedVoiceMessage)
  }

  enum RecordingError: LocalizedError {
    case permissionDenied, alreadyRecording, cannotRecord, interrupted, tooShort

    var errorDescription: String? {
      switch self {
      case .permissionDenied:
        String(
          localized:
            "Allow Mactrix to use the microphone in System Settings under Privacy & Security → Microphone."
        )
      case .alreadyRecording:
        String(localized: "Stop recording in the other chat before starting a new voice message.")
      case .cannotRecord:
        String(localized: "Check that a microphone is connected and available.")
      case .interrupted:
        String(localized: "Recording stopped unexpectedly. Check your microphone and try again.")
      case .tooShort:
        String(localized: "The recording was too short. Try recording a longer message.")
      }
    }
  }

  var onChange: (() -> Void)?
  var onProgress: ((TimeInterval, Float) -> Void)?
  var onError: ((Error) -> Void)?
  private(set) var phase: Phase = .idle {
    didSet { onChange?() }
  }
  var isActive: Bool {
    if case .idle = phase { return false }
    return true
  }

  private static weak var microphoneOwner: VoiceRecordingSession?
  private let requestAccess: () async -> Bool
  private let makeRecorder: (URL) throws -> any VoiceRecorder
  private var task: Task<Void, Never>?
  private var samples: [Float] = []

  init(
    requestAccess: @escaping () async -> Bool = {
      await AVCaptureDevice.requestAccess(for: .audio)
    },
    makeRecorder: @escaping (URL) throws -> any VoiceRecorder = { url in
      let recorder = try AVAudioRecorder(
        url: url,
        settings: [
          AVFormatIDKey: kAudioFormatMPEG4AAC,
          AVNumberOfChannelsKey: 1,
          AVSampleRateKey: 44100,
          AVEncoderBitRateKey: 64000,
        ])
      recorder.isMeteringEnabled = true
      return recorder
    }
  ) {
    self.requestAccess = requestAccess
    self.makeRecorder = makeRecorder
  }

  func start() {
    guard !isActive else { return }
    guard Self.microphoneOwner == nil else {
      onError?(RecordingError.alreadyRecording)
      return
    }
    Self.microphoneOwner = self
    phase = .requestingPermission
    task = Task { [weak self, requestAccess] in
      guard !Task.isCancelled else { return }
      let allowed = await requestAccess()
      guard let self, !Task.isCancelled else { return }
      guard allowed else {
        self.fail(RecordingError.permissionDenied)
        return
      }
      do {
        try self.beginRecording()
      } catch {
        self.fail(error)
      }
    }
  }

  private func beginRecording() throws {
    let url = try ComposerAttachmentImporter.makeTemporaryURL(filename: "Voice message.m4a")
    do {
      let recorder = try makeRecorder(url)
      MediaPlayback.pauseCurrent()
      guard recorder.record() else { throw RecordingError.cannotRecord }
      phase = .recording(recorder)
    } catch {
      try? ComposerAttachmentImporter.removeTemporaryFile(at: url)
      throw error
    }
    task = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(20))
        guard !Task.isCancelled, let self else { return }
        self.sample()
      }
    }
  }

  private func sample() {
    guard case .recording(let recorder) = phase else { return }
    guard recorder.isRecording else {
      fail(RecordingError.interrupted)
      return
    }
    recorder.updateMeters()
    let level = AudioWaveform.level(decibels: recorder.averagePower(forChannel: 0))
    samples.append(level)
    onProgress?(recorder.currentTime, level)
  }

  func stop() {
    guard case .recording = phase else { return }
    sample()
    guard case .recording(let recorder) = phase else { return }
    task?.cancel()
    let url = recorder.url
    recorder.stop()
    Self.microphoneOwner = nil
    let waveform = AudioWaveform.peaks(samples)
    samples = []
    phase = .preparing(url)
    // AVAudioRecorder resets its clock on stop. Read the actual encoded duration.
    task = Task { [weak self] in
      do {
        let attachment = try await ComposerAttachmentImporter.importFile(
          at: url, storageOwnership: .appOwnedTemporaryFile, mimeType: "audio/mp4", kind: .audio)
        guard !Task.isCancelled, let self else { return }
        guard let duration = attachment.duration, duration > 0, (attachment.byteCount ?? 0) > 0
        else { throw RecordingError.tooShort }
        self.phase = .review(RecordedVoiceMessage(attachment: attachment, waveform: waveform))
      } catch {
        guard !Task.isCancelled else { return }
        self?.fail(error)
      }
    }
  }

  func discard() {
    if Self.microphoneOwner === self { Self.microphoneOwner = nil }
    task?.cancel()
    task = nil
    switch phase {
    case .recording(let recorder):
      recorder.stop()
      try? ComposerAttachmentImporter.removeTemporaryFile(at: recorder.url)
    case .preparing(let url):
      // App termination may not give the inspection task another turn.
      try? ComposerAttachmentImporter.removeTemporaryFile(at: url)
    case .idle, .requestingPermission, .review: break
    }
    samples = []
    phase = .idle
  }

  private func fail(_ error: Error) {
    discard()
    onError?(error)
  }

  isolated deinit {
    onChange = nil
    discard()
  }
}
