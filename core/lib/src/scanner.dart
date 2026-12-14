// Last modified: 2026-12-14--1037
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'content_id.dart';
import 'manifest.dart';

const hashCacheName = '.hash_cache.json';
const audioExtensions = {'.mp3', '.flac', '.m4a', '.ogg', '.opus', '.wav'};

class ScannedTrack {
  final String relPath;
  final int size;
  final DateTime mtime;
  final String contentId;
  ScannedTrack(this.relPath, this.size, this.mtime, this.contentId);
}

/// [trustCopies]: for a library that is a COPY of another (the phone's
/// mirror of the NAS). Copying gives every file a new mtime, so the normal
/// size+mtime cache check misses on every file and the whole library --
/// tens of GB -- is SHA-256'd again. On iOS that ran at 100% CPU until the
/// rescan timed out (before the cache was ever saved), on every launch:
/// the phone ran hot, and iOS killed the backgrounded app for CPU use.
/// With it, a cached entry whose SIZE matches is trusted, and a file with
/// no cache entry takes the ID the root's manifest lists for its path
/// (when exactly one does). The content ID covers only the audio bytes, so
/// a same-size change to them is not a realistic case.
///
/// [throttle]: after each file actually hashed, idle for as long as the
/// hash took -- caps the scan near 50% of one core.
///
/// Hashed results are saved every [saveEvery] hashes, not only at the end,
/// so a scan that is killed or times out still keeps its progress.
Future<List<ScannedTrack>> scanLibrary(
  Directory root, {
  void Function(int done, int total)? onProgress,
  bool trustCopies = false,
  bool throttle = false,
  int saveEvery = 50,
}) async {
  final cacheFile = File('${root.path}/$hashCacheName');
  final cache = _loadCache(cacheFile);
  final idByPath = trustCopies ? _manifestIdsByPath(root) : <String, String>{};

  final files = <File>[];
  await for (final e in root.list(recursive: true, followLinks: false)) {
    if (e is! File) continue;
    if (p.basename(e.path).startsWith('.')) continue;
    if (!audioExtensions.contains(p.extension(e.path).toLowerCase())) continue;
    files.add(e);
  }

  final tracks = <ScannedTrack>[];
  final newCache = <String, dynamic>{};
  var done = 0;
  var hashed = 0;
  for (final f in files) {
    final rel = p.relative(f.path, from: root.path).replaceAll('\\', '/');
    final stat = f.statSync();
    final mtimeMs = stat.modified.millisecondsSinceEpoch;
    final cached = cache[rel];
    final String id;
    if (cached != null && _isCacheHit(cached, stat.size, mtimeMs)) {
      id = cached['id'] as String;
    } else if (trustCopies && _isSizeHit(cached, stat.size)) {
      id = cached['id'] as String;
    } else if (trustCopies && cached == null && idByPath[rel] != null) {
      id = idByPath[rel]!;
    } else {
      final sw = Stopwatch()..start();
      id = await contentIdForFile(f);
      if (throttle) {
        await Future<void>.delayed(sw.elapsed);
      }
      if (++hashed % saveEvery == 0) {
        _saveCache(cacheFile, {...cache, ...newCache, rel: {'size': stat.size, 'mtimeMs': mtimeMs, 'id': id}});
      }
    }
    newCache[rel] = {'size': stat.size, 'mtimeMs': mtimeMs, 'id': id};
    tracks.add(ScannedTrack(rel, stat.size, stat.modified, id));
    onProgress?.call(++done, files.length);
  }

  _saveCache(cacheFile, newCache);
  tracks.sort((a, b) => a.relPath.compareTo(b.relPath));
  return tracks;
}

void _saveCache(File cacheFile, Map<String, dynamic> cache) {
  // Temp + rename: a kill mid-write must not leave a truncated cache.
  final tmp = File('${cacheFile.path}.tmp');
  tmp.writeAsStringSync(jsonEncode(cache));
  tmp.renameSync(cacheFile.path);
}

/// relPath -> content ID from the root's manifest, for paths listed under
/// exactly one ID (an ambiguous path is left out: it falls back to hashing).
Map<String, String> _manifestIdsByPath(Directory root) {
  final Manifest m;
  try {
    m = loadManifest(root);
  } catch (_) {
    return {};
  }
  final out = <String, String>{};
  final dup = <String>{};
  m.tracks.forEach((id, e) {
    for (final path in e.paths) {
      if (out.containsKey(path)) dup.add(path);
      out[path] = id;
    }
  });
  dup.forEach(out.remove);
  return out;
}

Map<String, dynamic> _loadCache(File cacheFile) {
  if (!cacheFile.existsSync()) {
    return <String, dynamic>{};
  }
  try {
    final decoded = jsonDecode(cacheFile.readAsStringSync());
    if (decoded is Map<String, dynamic>) {
      return decoded;
    }
  } catch (e) {
    // Corrupted or invalid JSON: treat as empty cache
  }
  return <String, dynamic>{};
}

bool _isSizeHit(dynamic cached, int fileSize) =>
    cached is Map<String, dynamic> &&
    cached['size'] == fileSize &&
    cached['id'] is String;

bool _isCacheHit(dynamic cached, int fileSize, int mtimeMs) {
  if (cached is! Map<String, dynamic>) return false;
  return cached['size'] == fileSize &&
      cached['mtimeMs'] == mtimeMs &&
      cached['id'] is String;
}
