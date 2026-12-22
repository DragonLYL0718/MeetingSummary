import AVFoundation
import Flutter

enum AudioDecoder {
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "meeting_summary/audio_decode", binaryMessenger: registrar.messenger())
    // The extension can run alongside the app in Split View without a lifecycle change.
    let watcher = watchInbox(channel)
    channel.setMethodCallHandler { call, result in
      _ = watcher
      switch call.method {
      case "listShared", "removeShared":
        do {
          let inbox = try AudioInbox.shared()
          if call.method == "listShared" {
            result(try inbox.list())
          } else {
            try inbox.remove(call.arguments as? String ?? "")
            result(nil)
          }
        } catch {
          result(FlutterError(code: "inbox", message: error.localizedDescription, details: nil))
        }
      case "decode":
        guard let args = call.arguments as? [String: String], let src = args["src"], let dst = args["dst"] else {
          result(FlutterError(code: "invalid", message: nil, details: nil))
          return
        }
        Task.detached(priority: .userInitiated) {
          do {
            try await decode(URL(fileURLWithPath: src), to: URL(fileURLWithPath: dst))
            DispatchQueue.main.async { result(nil) }
          } catch {
            DispatchQueue.main.async {
              result(FlutterError(code: "failed", message: error.localizedDescription, details: nil))
            }
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func watchInbox(_ channel: FlutterMethodChannel) -> DispatchSourceFileSystemObject? {
    guard let directory = try? AudioInbox.shared().directory else { return nil }
    let descriptor = open(directory.path, O_EVTONLY)
    guard descriptor >= 0 else { return nil }
    let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
    watcher.setEventHandler { channel.invokeMethod("sharedChanged", arguments: nil) }
    watcher.setCancelHandler { close(descriptor) }
    watcher.resume()
    return watcher
  }

  /// Match the PCM format used by the microphone, the WAV store and Gemini.
  static func decode(_ src: URL, to dst: URL) async throws {
    let asset = AVURLAsset(url: src)
    guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
      // An empty stream lets the common importer show the localized "No audio" message.
      try Data().write(to: dst, options: .withoutOverwriting)
      return
    }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
      AVFormatIDKey: kAudioFormatLinearPCM,
      AVSampleRateKey: 16000,
      AVNumberOfChannelsKey: 1,
      AVLinearPCMBitDepthKey: 16,
      AVLinearPCMIsFloatKey: false,
      AVLinearPCMIsBigEndianKey: false,
      AVLinearPCMIsNonInterleaved: false,
    ])
    guard reader.canAdd(output) else { throw CocoaError(.fileReadCorruptFile) }
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
    guard FileManager.default.createFile(atPath: dst.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
    let out = try FileHandle(forWritingTo: dst)
    defer { try? out.close() }
    while let sample = output.copyNextSampleBuffer() {
      guard let block = CMSampleBufferGetDataBuffer(sample) else { throw CocoaError(.fileReadCorruptFile) }
      let size = CMBlockBufferGetDataLength(block)
      if size == 0 { continue }
      var data = Data(count: size)
      let status = data.withUnsafeMutableBytes {
        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: $0.baseAddress!)
      }
      guard status == kCMBlockBufferNoErr else { throw CocoaError(.fileReadCorruptFile) }
      try out.write(contentsOf: data)
    }
    guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadUnknown) }
  }
}
