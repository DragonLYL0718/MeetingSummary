import AVFoundation
import FlutterMacOS
import ScreenCaptureKit

/// Streams what the Mac is playing to Dart as PCM16 mono 16 kHz.
///
/// Method channel `start`/`stop`; samples arrive on the event channel as byte arrays.
final class SystemAudio: NSObject, FlutterStreamHandler {
  private static var instance: SystemAudio?
  private var sink: FlutterEventSink?
  private var capture: AnyObject?

  static func register(with registrar: FlutterPluginRegistrar) {
    let plugin = SystemAudio()
    instance = plugin
    FlutterMethodChannel(name: "meeting_summary/system_audio", binaryMessenger: registrar.messenger)
      .setMethodCallHandler(plugin.handle)
    FlutterEventChannel(name: "meeting_summary/system_audio/pcm", binaryMessenger: registrar.messenger)
      .setStreamHandler(plugin)
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard #available(macOS 13.0, *) else {
      result(FlutterError(code: "unsupported", message: "ScreenCaptureKit audio needs macOS 13", details: nil))
      return
    }
    switch call.method {
    case "start":
      (capture as? Capture)?.stop()
      let cap = Capture { [weak self] data in
        DispatchQueue.main.async { self?.sink?(FlutterStandardTypedData(bytes: data)) }
      } onError: { [weak self] error in
        DispatchQueue.main.async { self?.sink?(Self.flutterError(error)) }
      }
      capture = cap
      Task {
        do {
          try await cap.start()
          DispatchQueue.main.async { result(nil) }
        } catch {
          DispatchQueue.main.async { result(Self.flutterError(error)) }
        }
      }
    case "stop":
      (capture as? Capture)?.stop()
      capture = nil
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func flutterError(_ error: Error) -> FlutterError {
    let e = error as NSError
    if #available(macOS 13.0, *), e.domain == SCStreamErrorDomain, e.code == SCStreamError.userDeclined.rawValue {
      return FlutterError(code: "permission", message: e.localizedDescription, details: nil)
    }
    return FlutterError(code: "failed", message: e.localizedDescription, details: nil)
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    sink = nil
    return nil
  }
}

@available(macOS 13.0, *)
private final class Capture: NSObject, SCStreamOutput, SCStreamDelegate {
  private let onData: (Data) -> Void
  private let onError: (Error) -> Void
  private let queue = DispatchQueue(label: "meeting_summary.system_audio")
  private let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
  private var stream: SCStream?
  private var converter: AVAudioConverter?

  init(onData: @escaping (Data) -> Void, onError: @escaping (Error) -> Void) {
    self.onData = onData
    self.onError = onError
  }

  func start() async throws {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    guard let display = content.displays.first else {
      throw NSError(domain: "SystemAudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "No display to capture"])
    }
    let config = SCStreamConfiguration()
    config.capturesAudio = true
    config.sampleRate = 16000
    config.channelCount = 1
    config.excludesCurrentProcessAudio = true
    // A display stream always carries video; keep it tiny and slow since only audio is used.
    config.width = 2
    config.height = 2
    config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
    let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
    let stream = SCStream(filter: filter, configuration: config, delegate: self)
    try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
    try await stream.startCapture()
    self.stream = stream
  }

  func stop() {
    stream?.stopCapture { _ in }
    stream = nil
  }

  func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .audio, sampleBuffer.isValid, let data = convert(sampleBuffer) else { return }
    onData(data)
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) {
    onError(error)
  }

  /// Converts whatever format arrives to PCM16 mono 16 kHz.
  private func convert(_ sampleBuffer: CMSampleBuffer) -> Data? {
    guard let desc = sampleBuffer.formatDescription else { return nil }
    let inFormat = AVAudioFormat(cmAudioFormatDescription: desc)
    let frames = AVAudioFrameCount(sampleBuffer.numSamples)
    guard frames > 0, let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: frames) else { return nil }
    input.frameLength = frames
    guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
      sampleBuffer, at: 0, frameCount: Int32(frames), into: input.mutableAudioBufferList
    ) == noErr else { return nil }

    if converter?.inputFormat != inFormat {
      converter = AVAudioConverter(from: inFormat, to: outFormat)
    }
    guard let converter else { return nil }
    let capacity = AVAudioFrameCount(Double(frames) * outFormat.sampleRate / inFormat.sampleRate) + 32
    guard let output = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return nil }
    var fed = false
    var error: NSError?
    converter.convert(to: output, error: &error) { _, status in
      if fed {
        status.pointee = .noDataNow
        return nil
      }
      fed = true
      status.pointee = .haveData
      return input
    }
    guard error == nil, output.frameLength > 0, let samples = output.int16ChannelData else { return nil }
    return Data(bytes: samples[0], count: Int(output.frameLength) * 2)
  }
}
