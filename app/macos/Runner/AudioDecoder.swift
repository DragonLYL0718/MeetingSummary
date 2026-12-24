import AVFoundation
import FlutterMacOS

/// Decodes an audio or video file into raw PCM16 mono 16 kHz for importing.
///
/// Method channel `decode` with `src` and `dst` paths; AVAssetReader resamples and downmixes.
enum AudioDecoder {
  static func register(with registrar: FlutterPluginRegistrar) {
    FlutterMethodChannel(name: "meeting_summary/audio_decode", binaryMessenger: registrar.messenger)
      .setMethodCallHandler { call, result in
        if call.method == "installationId" {
          let bundle = Bundle.main.bundleURL
          guard let volume = try? bundle.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString,
                !volume.isEmpty,
                let attributes = try? FileManager.default.attributesOfItem(atPath: bundle.path),
                let inode = attributes[.systemFileNumber] as? NSNumber, inode.uint64Value != 0
          else {
            result(FlutterError(code: "unavailable", message: "Cannot identify app bundle", details: nil))
            return
          }
          result("\(volume):\(inode)")
          return
        }
        guard call.method == "decode", let args = call.arguments as? [String: String],
              let src = args["src"], let dst = args["dst"]
        else {
          result(FlutterMethodNotImplemented)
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
      }
  }

  private static func decode(_ src: URL, to dst: URL) async throws {
    let asset = AVURLAsset(url: src)
    guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
      throw NSError(domain: "AudioDecoder", code: 1, userInfo: [NSLocalizedDescriptionKey: "No audio track in this file"])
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
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }

    FileManager.default.createFile(atPath: dst.path, contents: nil)
    let out = try FileHandle(forWritingTo: dst)
    defer { try? out.close() }
    while let buffer = output.copyNextSampleBuffer() {
      guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
      let length = CMBlockBufferGetDataLength(block)
      var data = Data(count: length)
      let status = data.withUnsafeMutableBytes {
        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!)
      }
      if status == kCMBlockBufferNoErr { try out.write(contentsOf: data) }
    }
    if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
  }
}
