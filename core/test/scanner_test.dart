import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:fooplayer_core/src/scanner.dart';

void main() {
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('scan');
    Directory('${root.path}/albums/A').createSync(recursive: true);
    File('${root.path}/albums/A/one.mp3').writeAsBytesSync(List.filled(100, 1));
    File('${root.path}/two.flac').writeAsBytesSync(List.filled(200, 2));
    File('${root.path}/notes.txt').writeAsStringSync('not audio');
    File('${root.path}/.library.json').writeAsStringSync('{}'); // dot-file: skipped
  });
  tearDown(() async => root.delete(recursive: true));

  test('finds only audio files, relative forward-slash paths, sorted', () async {
    final tracks = await scanLibrary(root);
    expect(tracks.map((t) => t.relPath).toList(), ['albums/A/one.mp3', 'two.flac']);
    expect(tracks.first.size, 100);
    expect(tracks.first.contentId, hasLength(64));
  });

  test('second scan reuses cache for unchanged files', () async {
    await scanLibrary(root);
    final cacheFile = File('${root.path}/.hash_cache.json');
    expect(cacheFile.existsSync(), isTrue);

    // Poison the cached ID; unchanged file must keep the poisoned value (cache hit).
    final cache = jsonDecode(cacheFile.readAsStringSync()) as Map<String, dynamic>;
    (cache['albums/A/one.mp3'] as Map<String, dynamic>)['id'] = 'poisoned';
    cacheFile.writeAsStringSync(jsonEncode(cache));

    final tracks = await scanLibrary(root);
    expect(tracks.firstWhere((t) => t.relPath == 'albums/A/one.mp3').contentId, 'poisoned');
  });

  test('changed file is re-hashed', () async {
    await scanLibrary(root);
    File('${root.path}/albums/A/one.mp3').writeAsBytesSync(List.filled(150, 9));
    final tracks = await scanLibrary(root);
    final t = tracks.firstWhere((t) => t.relPath == 'albums/A/one.mp3');
    expect(t.size, 150);
    expect(t.contentId, isNot('poisoned'));
  });

  test('malformed cache id (non-string) is treated as a cache miss', () async {
    await scanLibrary(root);
    final cacheFile = File('${root.path}/.hash_cache.json');

    // Poison the cached id with a non-string value, but keep size/mtimeMs correct.
    final cache = jsonDecode(cacheFile.readAsStringSync()) as Map<String, dynamic>;
    (cache['albums/A/one.mp3'] as Map<String, dynamic>)['id'] = 123;
    cacheFile.writeAsStringSync(jsonEncode(cache));

    final tracks = await scanLibrary(root);
    final t = tracks.firstWhere((t) => t.relPath == 'albums/A/one.mp3');
    expect(t.contentId, hasLength(64));
  });

  test('tolerates corrupted cache file and rebuilds', () async {
    // First scan creates cache
    await scanLibrary(root);

    // Corrupt the cache file with invalid JSON
    File('${root.path}/.hash_cache.json').writeAsStringSync('{not json');

    // Second scan should succeed despite corrupted cache
    final tracks = await scanLibrary(root);
    expect(tracks.map((t) => t.relPath).toList(), ['albums/A/one.mp3', 'two.flac']);
    expect(tracks.first.size, 100);
    expect(tracks.first.contentId, hasLength(64));

    // Cache file should be rewritten as valid JSON
    final cacheFile = File('${root.path}/.hash_cache.json');
    final cacheContent = cacheFile.readAsStringSync();
    final cache = jsonDecode(cacheContent) as Map<String, dynamic>;
    expect(cache.containsKey('albums/A/one.mp3'), isTrue);
  });

  group('trustCopies (phone mirror: every mtime changed by the copy)', () {
    void touchAll() {
      final later = DateTime.now().add(const Duration(days: 3));
      for (final f in ['albums/A/one.mp3', 'two.flac']) {
        File('${root.path}/$f').setLastModifiedSync(later);
      }
    }

    test('size-matching cache entry is reused despite a new mtime', () async {
      await scanLibrary(root);
      final cacheFile = File('${root.path}/.hash_cache.json');
      final cache = jsonDecode(cacheFile.readAsStringSync()) as Map<String, dynamic>;
      (cache['albums/A/one.mp3'] as Map<String, dynamic>)['id'] = 'from-nas';
      cacheFile.writeAsStringSync(jsonEncode(cache));
      touchAll();

      final trusted = await scanLibrary(root, trustCopies: true);
      expect(trusted.firstWhere((t) => t.relPath == 'albums/A/one.mp3').contentId, 'from-nas');
    });

    test('without trustCopies a new mtime still re-hashes', () async {
      await scanLibrary(root);
      final cacheFile = File('${root.path}/.hash_cache.json');
      final cache = jsonDecode(cacheFile.readAsStringSync()) as Map<String, dynamic>;
      (cache['albums/A/one.mp3'] as Map<String, dynamic>)['id'] = 'from-nas';
      cacheFile.writeAsStringSync(jsonEncode(cache));
      touchAll();

      final tracks = await scanLibrary(root);
      expect(tracks.firstWhere((t) => t.relPath == 'albums/A/one.mp3').contentId, hasLength(64));
    });

    test('size mismatch is re-hashed even when trusting copies', () async {
      await scanLibrary(root);
      final cacheFile = File('${root.path}/.hash_cache.json');
      final cache = jsonDecode(cacheFile.readAsStringSync()) as Map<String, dynamic>;
      (cache['albums/A/one.mp3'] as Map<String, dynamic>)['id'] = 'from-nas';
      cacheFile.writeAsStringSync(jsonEncode(cache));
      File('${root.path}/albums/A/one.mp3').writeAsBytesSync(List.filled(150, 9));

      final tracks = await scanLibrary(root, trustCopies: true);
      expect(tracks.firstWhere((t) => t.relPath == 'albums/A/one.mp3').contentId, hasLength(64));
    });

    test('no cache: takes the manifest ID for an unambiguous path', () async {
      File('${root.path}/.library.json').writeAsStringSync(jsonEncode({
        'schema': 1,
        'tracks': {
          'id-one': {'date_added': '2026-01-01T00:00:00Z', 'paths': ['albums/A/one.mp3']},
          'id-x': {'date_added': '2026-01-01T00:00:00Z', 'paths': ['two.flac']},
          'id-y': {'date_added': '2026-01-01T00:00:00Z', 'paths': ['two.flac']},
        },
        'playlists': [],
      }));
      final tracks = await scanLibrary(root, trustCopies: true);
      expect(tracks.firstWhere((t) => t.relPath == 'albums/A/one.mp3').contentId, 'id-one');
      // two.flac is listed under two IDs: ambiguous, so it is hashed.
      expect(tracks.firstWhere((t) => t.relPath == 'two.flac').contentId, hasLength(64));
    });

    test('progress is saved during the scan, not only at the end', () async {
      for (var i = 0; i < 5; i++) {
        File('${root.path}/x$i.mp3').writeAsBytesSync(List.filled(50 + i, i));
      }
      final cacheFile = File('${root.path}/.hash_cache.json');
      var sawMidScanSave = false;
      await scanLibrary(root, saveEvery: 2, onProgress: (done, total) {
        if (done < total && cacheFile.existsSync()) sawMidScanSave = true;
      });
      expect(sawMidScanSave, isTrue);
      expect(File('${cacheFile.path}.tmp').existsSync(), isFalse);
    });
  });
}
