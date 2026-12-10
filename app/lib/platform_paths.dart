import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// The Windows-only default library root, used as-is on Windows and as the
/// (unreachable-in-practice) fallback default elsewhere. Kept here, not
/// inlined in [defaultLibraryRoots], purely so the literal has one home.
const _windowsDefaultLibraryRoot = r'L:\music (original structure)';

/// Returns the app's persistent data directory (config, metadata cache),
/// creating nothing itself -- callers create it on first write, exactly as
/// the pre-Android code did.
///
/// - Windows: `%APPDATA%\fooplayer` -- byte-identical to the app's original
///   (Windows-only) behavior, so existing users' `config.json` and
///   `meta_cache.json` are found at the same path they always have been.
/// - Other platforms (Android): the app's private application-support
///   directory via [path_provider], since there's no `%APPDATA%` equivalent
///   and the app must stay within its sandbox.
Future<Directory> appDataDir() async {
  if (Platform.isWindows) {
    return Directory(p.join(Platform.environment['APPDATA']!, 'fooplayer'));
  }
  return getApplicationSupportDirectory();
}

/// Returns the library root(s) a first-run config should default to.
///
/// - Windows: the original hardcoded network-share path -- unchanged.
/// - Other platforms (Android): a single app-private `music/` directory
///   under [appDataDir], created here if it doesn't already exist. Android
///   has no shared network drive to point at, and per the Android
///   test-build scope this app requests no storage permissions, so the
///   (small, seeded) test library lives inside the app's own sandbox.
Future<List<String>> defaultLibraryRoots() async {
  if (Platform.isWindows) {
    return [_windowsDefaultLibraryRoot];
  }
  // iOS: `Documents/music`, because Documents is the folder the app exposes
  // through USB file sharing (UIFileSharingEnabled) and the Files app -- the
  // music is pushed in over USB (Finder's Files tab, or afcclient), there is
  // no NAS sync on iOS yet.
  if (Platform.isIOS) {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'music'));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return [dir.path];
  }
  final dir = Directory(p.join((await appDataDir()).path, 'music'));
  if (!dir.existsSync()) {
    dir.createSync(recursive: true);
  }
  return [dir.path];
}

/// iOS only: re-anchors saved library roots to the CURRENT app container.
///
/// iOS can move an app's data container (the UUID in
/// `/var/mobile/Containers/Data/Application/<UUID>/`) when the app is
/// updated, so an absolute root saved by an earlier build would point at a
/// container that no longer exists -- an empty library with no error. Any
/// root under a `/Documents/` directory is rewritten onto today's Documents
/// path; everything else (and every non-iOS platform) passes through as-is.
Future<Map<String, dynamic>> reanchorIosRoots(Map<String, dynamic> config) async {
  if (!Platform.isIOS) return config;
  final roots = config['libraryRoots'];
  if (roots is! List) return config;
  final docs = (await getApplicationDocumentsDirectory()).path;
  config['libraryRoots'] = [
    for (final r in roots)
      if (r is String && r.contains('/Documents/'))
        docs + r.substring(r.indexOf('/Documents/') + '/Documents'.length)
      else
        r,
  ];
  return config;
}
