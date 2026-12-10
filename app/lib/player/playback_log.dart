// Last modified: 2026-12-10--0746
//
// A plain-text diary of why playback stopped, kept on the phone so it can be
// read without a cable (Files app -> fooplayer -> playback-log.txt).
// Playback on the Duo was dying mid-track with no crash and no device logs
// to hand; every pause/stop source (engine, interruptions, headphones, lock
// screen, lifecycle, memory) writes one line here so the next stop names
// its cause. Only enabled where [PlaybackLog.init] is called (iOS).

import 'dart:io';

class PlaybackLog {
  static File? _file;
  static const _maxBytes = 512 * 1024;

  static void init(String path) {
    final f = File(path);
    try {
      if (f.existsSync() && f.lengthSync() > _maxBytes) {
        final old = File('$path.1');
        if (old.existsSync()) old.deleteSync();
        f.renameSync(old.path);
      }
    } catch (_) {}
    _file = File(path);
    add('---- app start');
  }

  static void add(String line) {
    final f = _file;
    if (f == null) return;
    try {
      f.writeAsStringSync(
        '${DateTime.now().toIso8601String().substring(0, 23)} $line\n',
        mode: FileMode.append,
      );
    } catch (_) {}
  }
}
