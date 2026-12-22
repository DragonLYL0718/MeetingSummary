import AVFoundation
import Speech

/// One on-device session, fed the same PCM16 frames that Dart writes to the recording.
@available(iOS 26.0, macOS 26.0, *)
@MainActor
final class SystemTranscriber {
  enum Failure: Error {
    case unsupportedLanguage, invalidAudio, inputUnavailable
  }

  static var isAvailable: Bool { SpeechTranscriber.isAvailable }

  private let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
  private let input = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(1200))
  private var analyzer: SpeechAnalyzer?
  private var results: Task<Void, Never>?
  private var framesSent: Int64 = 0
  private var lastSoundFrame: Int64?
  private var cancelled = false

  func start(
    language: String?,
    vocabulary: [String],
    onResult: @escaping (_ text: String, _ startMs: Int, _ endMs: Int, _ isFinal: Bool) -> Void,
    onError: @escaping (Error) -> Void
  ) async throws {
    let requested = language.flatMap {
      $0.isEmpty ? nil : Locale(identifier: $0.replacingOccurrences(of: "cmn", with: "zh"))
    } ?? .current
    guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
      throw Failure.unsupportedLanguage
    }
    let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
    if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
      try checkCancellation()
      try await request.downloadAndInstall()
    }
    try checkCancellation()

    let analyzer = SpeechAnalyzer(modules: [transcriber])
    self.analyzer = analyzer
    do {
      if !vocabulary.isEmpty {
        let context = AnalysisContext()
        context.contextualStrings[.general] = Array(vocabulary.prefix(100))
        try await analyzer.setContext(context)
      }
      try await analyzer.prepareToAnalyze(in: format)
      try checkCancellation()
      results = Task {
        do {
          for try await result in transcriber.results {
            guard !Task.isCancelled else { return }
            let range = result.range
            let start = CMTimeConvertScale(range.start, timescale: 1000, method: .default)
            let end = CMTimeConvertScale(range.end, timescale: 1000, method: .default)
            onResult(String(result.text.characters), Int(start.value), Int(end.value), result.isFinal)
          }
        } catch {
          if !Task.isCancelled { onError(error) }
        }
      }
      try await analyzer.start(inputSequence: input.stream)
      try checkCancellation()
    } catch {
      cancel()
      throw error
    }
  }

  func append(_ data: Data) throws {
    guard let frames = AVAudioFrameCount(exactly: data.count / 2), frames > 0, data.count.isMultiple(of: 2),
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
          let samples = buffer.int16ChannelData?[0] else { throw Failure.invalidAudio }
    buffer.frameLength = frames
    data.copyBytes(to: UnsafeMutableRawBufferPointer(start: samples, count: data.count))
    let audible = UnsafeBufferPointer(start: samples, count: Int(frames)).contains { $0.magnitude > 256 }
    // Contiguous buffers keep timestamps on the recorded timeline, excluding pauses.
    guard case .enqueued = input.continuation.yield(AnalyzerInput(buffer: buffer)) else {
      throw Failure.inputUnavailable
    }

    // Prompt translation at a natural break (500 ms below -42 dBFS peak).
    // Continuous speech still uses the analyzer's own phrase boundaries.
    framesSent += Int64(frames)
    if audible {
      lastSoundFrame = framesSent
    } else if let lastSoundFrame, framesSent - lastSoundFrame >= 8000, let analyzer {
      self.lastSoundFrame = nil
      let end = CMTime(value: framesSent, timescale: 16000)
      Task { try? await analyzer.finalize(through: end) }
    }
  }

  func finish() async throws {
    input.continuation.finish()
    do {
      try await analyzer?.finalizeAndFinishThroughEndOfInput()
      await results?.value
      results = nil
      analyzer = nil
    } catch {
      cancel()
      throw error
    }
  }

  func cancel() {
    cancelled = true
    input.continuation.finish()
    results?.cancel()
    results = nil
    if let analyzer {
      Task { await analyzer.cancelAndFinishNow() }
      self.analyzer = nil
    }
  }

  private func checkCancellation() throws {
    if cancelled || Task.isCancelled { throw CancellationError() }
  }
}
