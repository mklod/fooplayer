// Last modified: 2026-12-12--0958
import Flutter
import MetricKit
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    FileProtectionFixer.start()
    CpuSampler.start()
    DiagnosticsReceiver.shared.start()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let reg = engineBridge.pluginRegistry.registrar(forPlugin: "FooFiles") {
      FilesChannel.register(messenger: reg.messenger())
    }
  }
}

/// `fooplayer/files`: hand a track to the system: show its folder in the
/// Files app, or offer it to other apps (VLC etc.) via the Open In menu.
enum FilesChannel {
  static var docController: UIDocumentInteractionController?

  static func register(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "fooplayer/files", binaryMessenger: messenger)
    ch.setMethodCallHandler { call, result in
      guard let path = (call.arguments as? [String: Any])?["path"] as? String else {
        result(false); return
      }
      switch call.method {
      case "showInFiles": showInFiles(path, result)
      case "openIn": openIn(path, result)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  static func showInFiles(_ filePath: String, _ result: @escaping FlutterResult) {
    let folder = (filePath as NSString).deletingLastPathComponent
    guard let enc = folder.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
          let url = URL(string: "shareddocuments://" + enc) else { result(false); return }
    UIApplication.shared.open(url) { ok in result(ok) }
  }

  static func openIn(_ filePath: String, _ result: @escaping FlutterResult) {
    guard let vc = topViewController() else { result(false); return }
    let dc = UIDocumentInteractionController(url: URL(fileURLWithPath: filePath))
    docController = dc
    let v = vc.view!
    let rect = CGRect(x: v.bounds.midX, y: v.bounds.maxY - 1, width: 1, height: 1)
    result(dc.presentOptionsMenu(from: rect, in: v, animated: true))
  }

  static func topViewController() -> UIViewController? {
    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
    var vc = (windows.first { $0.isKeyWindow } ?? windows.first)?.rootViewController
    while let p = vc?.presentedViewController { vc = p }
    return vc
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

/// Every 10 s: whole-process CPU % and the 3 busiest threads (by name), into
/// the playback log. iOS kills a BACKGROUND app that averages >80% CPU over
/// 60 s; the app was dying ~60 s after backgrounding while still playing.
enum CpuSampler {
  static var prev: [UInt64: Double] = [:]   // thread id -> cpu seconds
  static var prevTotal: Double = 0
  static var prevAt = Date()
  static var timer: DispatchSourceTimer?

  static func start() {
    let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
    t.schedule(deadline: .now() + 10, repeating: 10)
    t.setEventHandler { sample() }
    t.resume()
    timer = t
  }

  static func sample() {
    var list: thread_act_array_t?
    var count: mach_msg_type_number_t = 0
    guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return }
    defer {
      for i in 0..<Int(count) { mach_port_deallocate(mach_task_self_, list[i]) }
      vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)),
                    vm_size_t(Int(count) * MemoryLayout<thread_t>.stride))
    }
    let now = Date()
    let dt = now.timeIntervalSince(prevAt)
    var cur: [UInt64: Double] = [:]
    var rows: [(String, Double)] = []
    var total = 0.0
    for i in 0..<Int(count) {
      let th = list[i]
      var info = thread_basic_info()
      var n = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
      let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
          thread_info(th, thread_flavor_t(THREAD_BASIC_INFO), $0, &n)
        }
      }
      guard kr == KERN_SUCCESS else { continue }
      var idInfo = thread_identifier_info()
      var n2 = mach_msg_type_number_t(MemoryLayout<thread_identifier_info>.size / MemoryLayout<integer_t>.size)
      _ = withUnsafeMutablePointer(to: &idInfo) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(n2)) {
          thread_info(th, thread_flavor_t(THREAD_IDENTIFIER_INFO), $0, &n2)
        }
      }
      let secs = Double(info.user_time.seconds + info.system_time.seconds)
        + Double(info.user_time.microseconds + info.system_time.microseconds) / 1e6
      cur[idInfo.thread_id] = secs
      total += secs
      let d = secs - (prev[idInfo.thread_id] ?? secs)
      if d > 0.05 {
        var name = "?"
        if let pt = pthread_from_mach_thread_np(th) {
          var buf = [CChar](repeating: 0, count: 64)
          pthread_getname_np(pt, &buf, 64)
          let s = String(cString: buf); if !s.isEmpty { name = s }
        }
        rows.append((name, d / dt * 100))
      }
    }
    let pct = prev.isEmpty ? 0 : (total - prevTotal) / dt * 100
    prev = cur; prevTotal = total; prevAt = now
    let top = rows.sorted { $0.1 > $1.1 }.prefix(4)
      .map { "\($0.0)=\(Int($0.1))%" }.joined(separator: " ")
    let bg = DispatchQueue.main.sync { UIApplication.shared.applicationState == .background }
    FileProtectionFixer.log("cpu \(Int(pct))% threads=\(count)\(bg ? " BG" : "") top: \(top)")
  }
}

/// MetricKit: crash / CPU-exception / hang reports for previous runs, which
/// iOS delivers on a later launch. Summarised into the playback log, full
/// JSON next to it as Documents/diag-*.json.
final class DiagnosticsReceiver: NSObject, MXMetricManagerSubscriber {
  static let shared = DiagnosticsReceiver()

  func start() {
    MXMetricManager.shared.add(self)
    for p in MXMetricManager.shared.pastDiagnosticPayloads { save(p) }
  }

  func didReceive(_ payloads: [MXDiagnosticPayload]) {
    for p in payloads { save(p) }
  }

  func save(_ p: MXDiagnosticPayload) {
    let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
    let name = "diag-\(f.string(from: p.timeStampEnd)).json"
    try? p.jsonRepresentation().write(to: FileProtectionFixer.docs.appendingPathComponent(name))
    var parts: [String] = []
    for c in p.crashDiagnostics ?? [] {
      parts.append("CRASH exc=\(c.exceptionType?.stringValue ?? "-") sig=\(c.signal?.stringValue ?? "-") reason=\(c.terminationReason ?? "-")")
    }
    for c in p.cpuExceptionDiagnostics ?? [] {
      parts.append("CPU-EXCEPTION cpu=\(c.totalCPUTime) sampled=\(c.totalSampledTime)")
    }
    for h in p.hangDiagnostics ?? [] { parts.append("HANG \(h.hangDuration)") }
    for d in p.diskWriteExceptionDiagnostics ?? [] { parts.append("DISK-WRITES \(d.totalWritesCaused)") }
    FileProtectionFixer.log("diagnostics \(name): " + (parts.isEmpty ? "(none)" : parts.joined(separator: "; ")))
  }
}
