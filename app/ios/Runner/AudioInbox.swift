import Foundation
import UniformTypeIdentifiers

/// Files stay on this device until the user chooses a library and project or discards the copy.
struct AudioInbox {
  private let files = FileManager.default
  let directory: URL

  static func shared() throws -> AudioInbox {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "SharedAudioGroup") as? String,
          let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    else { throw CocoaError(.fileReadNoPermission) }
    return try AudioInbox(container: container)
  }

  init(container: URL) throws {
    var root = container.appendingPathComponent("AudioInbox", isDirectory: true)
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try root.setResourceValues(values)
    directory = root
  }

  func stage(_ provider: NSItemProvider, completion: @escaping (Bool) -> Void) {
    guard let type = provider.registeredTypeIdentifiers.compactMap({ UTType($0) })
      .first(where: { $0.conforms(to: .audio) || $0.conforms(to: .movie) })
    else { completion(false); return }
    let name = provider.suggestedName
    // The URL is valid only for the duration of the provider's completion handler.
    provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
      guard let url else { completion(false); return }
      do {
        try stage(url, suggestedName: name)
        completion(true)
      } catch {
        completion(false)
      }
    }
  }

  /// Publish the whole directory atomically, so the host never sees a partial copy.
  func stage(_ source: URL, suggestedName: String?) throws {
    guard source.isFileURL, try regularFile(source) else { throw CocoaError(.fileReadInvalidFileName) }
    let id = UUID().uuidString
    let pending = directory.appendingPathComponent("." + id, isDirectory: true)
    try files.createDirectory(at: pending, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: pending) }
    let leaf = ((suggestedName ?? "") as NSString).lastPathComponent
    var name = leaf.isEmpty || leaf.hasPrefix(".") || leaf == "/" ? source.lastPathComponent : leaf
    if (name as NSString).pathExtension.lowercased() != source.pathExtension.lowercased() && !source.pathExtension.isEmpty {
      name += "." + source.pathExtension
    }
    if name.hasPrefix(".") || name.utf8.count > 255 { name = "Recording." + source.pathExtension }
    let copy = pending.appendingPathComponent(name)
    try files.copyItem(at: source, to: copy)
    guard try regularFile(copy) else { throw CocoaError(.fileReadCorruptFile) }
    #if os(iOS)
    try files.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: copy.path)
    #endif
    try files.moveItem(at: pending, to: directory.appendingPathComponent(id, isDirectory: true))
  }

  func list() throws -> [[String: String]] {
    let contents = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])
    // An extension can be terminated mid-copy. Reap only our abandoned staging
    // directories, leaving concurrent imports and published files untouched.
    let children = contents.filter { url in
      let name = url.lastPathComponent
      guard name.hasPrefix(".") else { return true }
      if UUID(uuidString: String(name.dropFirst())) != nil,
         let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
         date.timeIntervalSinceNow < -86400 {
        try? files.removeItem(at: url)
      }
      return false
    }
    let ordered = children.sorted {
      (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
        < (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
    }
    return try ordered.compactMap { folder in
      guard UUID(uuidString: folder.lastPathComponent) != nil,
            try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { return nil }
      let contents = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
      guard let file = contents.first(where: { (try? regularFile($0)) == true }) else { return nil }
      return ["id": folder.lastPathComponent, "path": file.path]
    }
  }

  func remove(_ id: String) throws {
    guard let uuid = UUID(uuidString: id) else { throw CocoaError(.fileReadInvalidFileName) }
    try files.removeItem(at: directory.appendingPathComponent(uuid.uuidString, isDirectory: true))
  }

  private func regularFile(_ file: URL) throws -> Bool {
    let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    return values.isRegularFile == true && values.isSymbolicLink != true
  }
}
