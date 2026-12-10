// Last modified: 2026-12-10--1317
// The playback engine behind PlayerService. media_kit (libmpv) everywhere
// except iOS, where just_audio (AVPlayer) is used: mpv's iOS audio output
// manages the AVAudioSession itself (Playback + MixWithOthers, deactivated
// on teardown), which fights audio_service and stopped background playback.
// AVPlayer is the path Apple supports for background audio.
import 'dart:async';
import 'dart:io';

import 'package:just_audio/just_audio.dart' as ja;
import 'package:media_kit/media_kit.dart' as mk;

abstract class AudioEngine {
  factory AudioEngine.forPlatform({required void Function(String) log}) =>
      Platform.isIOS ? JustAudioEngine(log) : MediaKitEngine(log);

  Stream<Duration> get position;
  Stream<Duration> get duration;
  Stream<bool> get playing;
  /// Fires once each time the current track plays to its end.
  Stream<void> get completed;

  Future<void> open(String path);
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration d);
  /// 0..1
  Future<void> setVolume(double v);
  Future<void> dispose();
}

class MediaKitEngine implements AudioEngine {
  MediaKitEngine(void Function(String) log)
      : _p = mk.Player(
          configuration: const mk.PlayerConfiguration(
            logLevel: mk.MPVLogLevel.warn,
          ),
        ) {
    _p.stream.error.listen((e) => log('engine ERROR $e'));
    _p.stream.buffering.listen((b) {
      if (b) log('engine buffering');
    });
    _p.stream.log.listen(
      (l) => log('mpv [${l.level}] ${l.prefix}: ${l.text.trim()}'),
    );
  }

  final mk.Player _p;

  @override
  Stream<Duration> get position => _p.stream.position;
  @override
  Stream<Duration> get duration => _p.stream.duration;
  @override
  Stream<bool> get playing => _p.stream.playing;
  @override
  Stream<void> get completed => _p.stream.completed.where((d) => d);

  @override
  Future<void> open(String path) => _p.open(mk.Media(path), play: true);
  @override
  Future<void> play() => _p.play();
  @override
  Future<void> pause() => _p.pause();
  @override
  Future<void> stop() => _p.stop();
  @override
  Future<void> seek(Duration d) => _p.seek(d);
  @override
  Future<void> setVolume(double v) => _p.setVolume(v * 100);
  @override
  Future<void> dispose() => _p.dispose();
}

class JustAudioEngine implements AudioEngine {
  JustAudioEngine(this._log) {
    _p.playbackEventStream.listen(
      (_) {},
      onError: (Object e, StackTrace _) => _log('engine ERROR $e'),
    );
    _p.processingStateStream.listen((s) {
      if (s == ja.ProcessingState.completed) _completed.add(null);
    });
  }

  final void Function(String) _log;
  final _p = ja.AudioPlayer();
  final _completed = StreamController<void>.broadcast();

  @override
  Stream<Duration> get position => _p.positionStream;
  @override
  Stream<Duration> get duration =>
      _p.durationStream.where((d) => d != null).cast<Duration>();
  @override
  Stream<bool> get playing => _p.playingStream;
  @override
  Stream<void> get completed => _completed.stream;

  @override
  Future<void> open(String path) async {
    try {
      await _p.setFilePath(path);
    } catch (e) {
      _log('engine open FAILED $e');
      rethrow;
    }
    // just_audio's play() future only completes when playback stops; never
    // await it.
    unawaited(_p.play());
  }

  @override
  Future<void> play() async => unawaited(_p.play());
  @override
  Future<void> pause() => _p.pause();
  @override
  Future<void> stop() => _p.stop();
  @override
  Future<void> seek(Duration d) => _p.seek(d);
  @override
  Future<void> setVolume(double v) => _p.setVolume(v);
  @override
  Future<void> dispose() async {
    await _completed.close();
    await _p.dispose();
  }
}
