// Last modified: 2026-12-10--1310
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    FileProtectionFixer.start()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}

/// Music copied into Documents can carry Data Protection class "Complete",
/// which makes the files unreadable ~10 s after the phone locks. mpv then
/// plays only what it already buffered and stops. Downgrade every file under
/// Documents to "complete until first user authentication" (readable while
/// locked, once unlocked after boot), and log what was found.
enum FileProtectionFixer {
  static let target = FileProtectionType.completeUntilFirstUserAuthentication

  static func start() {
    let center = NotificationCenter.default
    center.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
                       object: nil, queue: nil) { _ in log("protected data -> UNAVAILABLE (locked)") }
    center.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification,
                       object: nil, queue: nil) { _ in log("protected data -> available") }
    DispatchQueue.global(qos: .utility).async { fixAll() }
  }

  static var docs: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
  }

  static func fixAll() {
    let fm = FileManager.default
    var counts: [String: Int] = [:]
    var changed = 0, failed = 0
    var paths = [docs.path]
    if let e = fm.enumerator(atPath: docs.path) {
      while let rel = e.nextObject() as? String { paths.append(docs.appendingPathComponent(rel).path) }
    }
    for p in paths {
      let cur = (try? fm.attributesOfItem(atPath: p)[.protectionKey] as? FileProtectionType) ?? nil
      let name = cur?.rawValue.replacingOccurrences(of: "NSFileProtection", with: "") ?? "nil"
      counts[name, default: 0] += 1
      if cur == target || cur == FileProtectionType.none { continue }
      do { try fm.setAttributes([.protectionKey: target], ofItemAtPath: p); changed += 1 }
      catch { failed += 1 }
    }
    log("file protection scan: \(paths.count) items \(counts) changed=\(changed) failed=\(failed)")
  }

  static func log(_ line: String) {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS"
    let data = "\(f.string(from: Date())) [native] \(line)\n".data(using: .utf8)!
    let url = docs.appendingPathComponent("playback-log.txt")
    if let h = try? FileHandle(forWritingTo: url) {
      h.seekToEndOfFile(); h.write(data); try? h.close()
    } else {
      try? data.write(to: url)
    }
  }
}
