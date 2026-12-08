import Flutter
import UIKit
import CryptoKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
                      options connectionOptions: UIScene.ConnectionOptions) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    ExternalOpenFiles.shared.receive(connectionOptions.urlContexts.map(\.url))
  }
  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    ExternalOpenFiles.shared.receive(URLContexts.map(\.url))
    let other = Set(URLContexts.filter { !$0.url.isFileURL })
    if !other.isEmpty { super.scene(scene, openURLContexts: other) }
  }
}

/// Security-scoped URLs are copied before their grants expire. File IO has its
/// own worker and never occupies the camera transport or the main thread.
final class ExternalOpenFiles {
  static let shared = ExternalOpenFiles()
  private let worker = DispatchQueue(label: "cc.huevia.open-files", qos: .userInitiated)
  private var channel: FlutterMethodChannel?
  private var pending = [[String: Any]]()
  private var outstanding = 0
  func bind(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "cc.huevia/open-files", binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, reply in
      guard call.method == "take" else { reply(FlutterMethodNotImplemented); return }
      guard let self = self, !self.pending.isEmpty else { reply(nil); return }
      reply(self.pending.removeFirst())
    }
  }
  func receive(_ urls: [URL]) {
    let files = Array(Set(urls.filter(\.isFileURL)))
    guard !files.isEmpty else { return }
    guard files.count <= 32, outstanding < 8 else {
      enqueue([["error": "待打开文件较多，请稍后重试（一次最多 32 个文件）。"]]); return
    }
    outstanding += 1
    let scopes = files.map { ($0, $0.startAccessingSecurityScopedResource()) }
    worker.async {
      var items = [[String: Any]]()
      for (url, scoped) in scopes {
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do { items.append(try Self.copy(url)) }
        catch { items.append(["error": "文件打开失败：\(error.localizedDescription)"] ) }
      }
      DispatchQueue.main.async { self.outstanding -= 1; self.enqueue(items) }
    }
  }
  private func enqueue(_ items: [[String: Any]]) {
    pending.append(["id": UUID().uuidString.lowercased(), "items": items])
    channel?.invokeMethod("available", arguments: nil)
  }
  private static func copy(_ url: URL) throws -> [String: Any] {
    let name = url.lastPathComponent
    let ext = url.pathExtension.lowercased()
    let preset = ["ncp", "np2", "np3"].contains(ext)
    let photos = ["jpg", "jpeg", "png", "heic", "heif", "hif", "webp", "nef", "nrw", "dng", "arw", "cr2", "cr3", "raf", "rw2", "orf", "pef", "srw"]
    guard preset || photos.contains(ext), !name.isEmpty, name.count <= 240 else {
      throw NSError(domain: "HueviaOpenFiles", code: 1, userInfo: [NSLocalizedDescriptionKey: "请选择受支持的照片或 NCP、NP2、NP3 预设。"])
    }
    let limit: Int64 = preset ? 1_048_576 : 1_073_741_824
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let directory = support.appendingPathComponent("Huevia").appendingPathComponent(preset ? "incoming" : "originals")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                          attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
    let folder = directory.resolvingSymlinksInPath()
    let temp = folder.appendingPathComponent(UUID().uuidString + ".part")
    guard FileManager.default.createFile(atPath: temp.path, contents: nil,
      attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]) else {
      throw CocoaError(.fileWriteUnknown)
    }
    defer { try? FileManager.default.removeItem(at: temp) }
    let input = try FileHandle(forReadingFrom: url)
    defer { try? input.close() }
    let output = try FileHandle(forWritingTo: temp)
    defer { try? output.close() }
    var digest = SHA256(), size: Int64 = 0
    while let bytes = try input.read(upToCount: 65_536), !bytes.isEmpty {
      size += Int64(bytes.count)
      guard size <= limit else { throw CocoaError(.fileReadTooLarge) }
      digest.update(data: bytes); try output.write(contentsOf: bytes)
    }
    guard size > 0 else { throw CocoaError(.fileReadCorruptFile) }
    try output.synchronize()
    let sha = digest.finalize().map { String(format: "%02x", $0) }.joined()
    let target = folder.appendingPathComponent(sha + "." + ext)
    if FileManager.default.fileExists(atPath: target.path) {
      let existing = try FileHandle(forReadingFrom: target)
      defer { try? existing.close() }
      var check = SHA256()
      while let bytes = try existing.read(upToCount: 65_536), !bytes.isEmpty { check.update(data: bytes) }
      guard check.finalize().map({ String(format: "%02x", $0) }).joined() == sha else {
        throw CocoaError(.fileReadCorruptFile)
      }
    } else { try FileManager.default.moveItem(at: temp, to: target) }
    return ["kind": preset ? "preset" : "photo", "path": target.path,
            "name": name, "sha256": sha, "bytes": size]
  }
}
