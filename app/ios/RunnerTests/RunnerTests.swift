import AVFoundation
import Testing
import UniformTypeIdentifiers
@testable import Runner

struct RunnerTests {
  // A one-second stereo tone, deliberately different from the destination format.
  private func tone(at url: URL) throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000))
    buffer.frameLength = buffer.frameCapacity
    let channels = try #require(buffer.floatChannelData)
    for frame in 0..<Int(buffer.frameLength) {
      let sample = Float(sin(Double(frame) * 2 * .pi * 440 / 48000)) * 0.3
      channels[0][frame] = sample
      channels[1][frame] = sample
    }
    var settings = format.settings
    settings[AVLinearPCMIsNonInterleaved] = false
    let file = try AVAudioFile(forWriting: url, settings: settings)
    try file.write(from: buffer)
  }

  @Test func sharedFileDecodesToMonoPCM16AndOnlyItsCopyIsRemoved() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let inbox = try AudioInbox(container: root)
    let source = root.appendingPathComponent("test.wav")
    try tone(at: source)
    try inbox.stage(source, suggestedName: "../../Meeting")
    let files = try inbox.list()
    #expect(files.count == 1)
    let copy = URL(fileURLWithPath: try #require(files.first?["path"]))
    let id = try #require(files.first?["id"])
    #expect(copy.lastPathComponent == "Meeting.wav")
    #expect(copy.deletingLastPathComponent().lastPathComponent == id)
    let output = root.appendingPathComponent("test.pcm")
    try await AudioDecoder.decode(copy, to: output)
    let pcm = try Data(contentsOf: output)
    #expect(abs(pcm.count - 32000) < 128)
    #expect(pcm.contains(where: { $0 != 0 }))
    try inbox.remove(id)
    #expect(try inbox.list().isEmpty)
    #expect(FileManager.default.fileExists(atPath: source.path))
  }

  @Test func inboxIsolatesDuplicateNamesAndRejectsInvalidDeletion() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let inbox = try AudioInbox(container: root)
    let source = root.appendingPathComponent("test.wav")
    try tone(at: source)
    try inbox.stage(source, suggestedName: nil)
    try inbox.stage(source, suggestedName: nil)
    let link = root.appendingPathComponent("link.wav")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
    #expect(throws: Error.self) { try inbox.stage(link, suggestedName: nil) }
    #expect(throws: Error.self) { try inbox.remove("../test.wav") }
    let files = try inbox.list()
    #expect(files.count == 2)
    try inbox.remove(try #require(files.first?["id"]))
    #expect(try inbox.list().count == 1)
    #expect(FileManager.default.fileExists(atPath: source.path))
  }

  @Test func onlyOldUnpublishedCopiesArePruned() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? files.removeItem(at: root) }
    let inbox = try AudioInbox(container: root)
    let expired = inbox.directory.appendingPathComponent("." + UUID().uuidString)
    let active = inbox.directory.appendingPathComponent("." + UUID().uuidString)
    try files.createDirectory(at: expired, withIntermediateDirectories: false)
    try files.createDirectory(at: active, withIntermediateDirectories: false)
    try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -90000)], ofItemAtPath: expired.path)
    #expect(try inbox.list().isEmpty)
    #expect(!files.fileExists(atPath: expired.path))
    #expect(files.fileExists(atPath: active.path))
  }

  @Test func shareProviderAcceptsOnlyMediaAndOutlivesTemporaryInput() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let inbox = try AudioInbox(container: root)
    let source = root.appendingPathComponent("test.wav")
    try tone(at: source)
    let provider = NSItemProvider()
    provider.suggestedName = "Meeting"
    provider.registerFileRepresentation(forTypeIdentifier: UTType.wav.identifier, fileOptions: [], visibility: .all) { send in
      send(source, false, nil)
      return nil
    }
    let copied = await withCheckedContinuation { continuation in
      inbox.stage(provider) { continuation.resume(returning: $0) }
    }
    #expect(copied)
    try? FileManager.default.removeItem(at: source)
    let text = NSItemProvider(object: "No audio" as NSString)
    let acceptedText = await withCheckedContinuation { continuation in
      inbox.stage(text) { continuation.resume(returning: $0) }
    }
    #expect(!acceptedText)
    let files = try inbox.list()
    #expect(files.count == 1)
    let copy = URL(fileURLWithPath: try #require(files.first?["path"]))
    #expect(copy.lastPathComponent == "Meeting.wav")
    #expect(try Data(contentsOf: copy).count > 48000)
  }
}
