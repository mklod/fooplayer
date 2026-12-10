// Last modified: 2026-12-10--0853
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:path/path.dart' as p;
import '../model/track.dart';
import 'playback_log.dart';
import 'queue_controller.dart';

class PlayerService extends ChangeNotifier {
  final QueueController queueController = QueueController();
  final _rng = Random();

  Player? _player; // lazy: never constructed in widget tests
  bool playing = false;
  Duration position = Duration.zero;
  Duration? duration;
  double volume = 1.0;

  /// The contentId [_openCurrent] confirmed the engine has *finished*
  /// opening -- i.e. the only track [handleDurationChange] will attribute an
  /// observed duration to. Recorded only once `player.open()` for that
  /// track resolves (not when the track becomes [queueController]'s
  /// `current`, which happens synchronously and *earlier*, at the top of
  /// [_openCurrent]).
  ///
  /// That ordering is what closes the race this guards against: rapid
  /// next/next/next (A->B->C) advances `current` synchronously well ahead
  /// of the engine, so a `duration` stream event for B that's merely
  /// delayed (media_kit/mpv hadn't finished probing it before the user
  /// skipped again) can otherwise arrive after `current == C` and get
  /// misattributed to C -- permanently, since [handleDurationChange]'s
  /// `durationMs == null` gate then blocks any future correction. media_kit
  /// serializes every `Player.open()` call through an internal lock and
  /// each one *starts* by stopping/tearing down whatever was previously
  /// loaded, so a stale event genuinely belonging to a previous track is
  /// always delivered before the next open() resolves -- i.e. before this
  /// field advances past that track's id. Comparing against `current`
  /// instead (which already flips the instant a skip is requested, not once
  /// the engine catches up) would not detect this: it would already equal
  /// whatever's newly current by the time the stale event arrives.
  String? _openedContentId;

  /// On-play duration backfill hook: invoked (when set) each time the
  /// engine reports a real, nonzero duration for the current track *and*
  /// that track's library metadata has no [Track.durationMs] of its own --
  /// i.e. exactly the tracks whose Time column is blank because the tag
  /// parser couldn't derive a duration at scan time (e.g. an MP3 whose
  /// APEv2 tag routes it to a parser with no stream-duration logic; see
  /// metadata/tags.dart's `_readRawTags` dispatch). main.dart wires this to
  /// [LibraryModel.updateDuration] so any such track permanently gains its
  /// duration the first time it's played. Tracks that already have a
  /// durationMs never re-invoke this -- the engine's value would just
  /// restate what the library already knows.
  void Function(String contentId, Duration duration)? onObservedDuration;

  PlayerService();

  Track? get current => queueController.current;
  bool get shuffle => queueController.shuffle;

  String _fmtPos() =>
      '${position.inMinutes}:${(position.inSeconds % 60).toString().padLeft(2, '0')}'
      ' / ${duration?.inMinutes ?? '?'}m (${current?.title ?? '-'})';

  Player _ensurePlayer() {
    if (_player != null) return _player!;
    final player = Player(
      configuration: PlayerConfiguration(
        logLevel: MPVLogLevel.warn,
        // mpv's demuxer cache, held in RAM on iOS (its on-disk cache can't be
        // created there). Large on iOS so a whole track is read ahead: if the
        // file becomes unreadable while the phone is locked (Data Protection),
        // playback still runs from the buffer.
        bufferSize: Platform.isIOS ? 64 * 1024 * 1024 : 32 * 1024 * 1024,
      ),
    );
    player.stream.position.listen(handlePositionChange);
    player.stream.duration.listen(handleDurationChange);
    player.stream.playing.listen((v) {
      PlaybackLog.add('engine playing=$v at ${_fmtPos()}');
      handlePlayingChange(v);
    });
    player.stream.completed.listen((done) {
      if (done) {
        PlaybackLog.add('engine completed at ${_fmtPos()}');
        next();
      }
    });
    player.stream.error.listen((e) => PlaybackLog.add('engine ERROR $e'));
    player.stream.buffering.listen((b) {
      if (b) PlaybackLog.add('engine buffering at ${_fmtPos()}');
    });
    player.stream.log.listen(
      (l) => PlaybackLog.add('mpv [${l.level}] ${l.prefix}: ${l.text.trim()}'),
    );
    _player = player;
    return player;
  }

  /// The engine's `position` stream. mpv reports it many times a second;
  /// every listener (now-playing UI, the OS media session) rebuilding at that
  /// rate kept the phone's CPU busy for nothing -- a progress bar needs a few
  /// updates a second. Jumps (a seek, a new track) always go through.
  @visibleForTesting
  void handlePositionChange(Duration d) {
    final moved = d - _notifiedPosition;
    position = d;
    if (moved.isNegative || moved >= positionNotifyStep) {
      _notifiedPosition = d;
      notifyListeners();
    }
  }

  static const positionNotifyStep = Duration(milliseconds: 250);
  Duration _notifiedPosition = Duration.zero;

  /// The engine's `playing` stream, with one deliberate asymmetry: `true`
  /// applies immediately, `false` is debounced by [_pauseDebounce].
  ///
  /// mpv emits a transient playing=false at every end-of-file, BEFORE
  /// `completed` fires and the next track's `open(play: true)` flips it
  /// back -- so every auto-advance used to broadcast a pause+play flicker
  /// through the media session. With the audio service configured to drop
  /// out of the foreground on pause (see audio_handler.dart's config,
  /// since changed), that flicker while backgrounded handed Android a
  /// window to demote the process: audio then died "randomly early in the
  /// song" until a notification pause/play (a MediaSession command, exempt
  /// from background foreground-start limits) restored it. A false that
  /// survives the debounce window is a real pause and is broadcast
  /// normally; one erased by a quick true (the next track starting) never
  /// escapes this class at all.
  @visibleForTesting
  void handlePlayingChange(bool v) {
    if (v) {
      _pauseBroadcast?.cancel();
      _pauseBroadcast = null;
      _setPlaying(true);
      return;
    }
    _pauseBroadcast?.cancel();
    _pauseBroadcast = Timer(_pauseDebounce, () {
      _pauseBroadcast = null;
      _setPlaying(false);
    });
  }

  /// How long a `playing=false` from the engine must persist before it is
  /// believed. Longer than any local-file track-to-track open (tens of ms);
  /// far shorter than anything a human would notice on a genuine pause --
  /// and [pause]/[togglePlayPause] set the flag optimistically anyway, so
  /// user-initiated pauses never wait on this at all.
  static const _pauseDebounce = Duration(milliseconds: 400);
  Timer? _pauseBroadcast;

  void _setPlaying(bool v) {
    if (playing == v) return;
    playing = v;
    notifyListeners();
  }

  /// The `player.stream.duration` listener body (see [_ensurePlayer]),
  /// extracted so tests can drive duration changes directly -- constructing
  /// a real media_kit [Player] needs natives no test environment here has.
  /// Mirrors the engine's duration into [duration] and, when it's a real
  /// (nonzero) value for a current track the library has no duration for,
  /// reports it via [onObservedDuration] (see its doc for why that gate).
  @visibleForTesting
  void handleDurationChange(Duration d) {
    duration = d;
    final t = queueController.current;
    if (d > Duration.zero &&
        t != null &&
        t.durationMs == null &&
        t.contentId == _openedContentId) {
      onObservedDuration?.call(t.contentId, d);
    }
    notifyListeners();
  }

  /// Test-only hook mirroring what a real [_openCurrent] call records once
  /// its `player.open()` resolves (see [_openedContentId]'s doc) -- lets
  /// tests drive [handleDurationChange] realistically without a real
  /// media_kit [Player], which needs natives no test environment here has.
  @visibleForTesting
  void debugMarkOpened(String? contentId) {
    _openedContentId = contentId;
  }

  Future<void> _openCurrent() async {
    final t = queueController.current;
    if (t == null) {
      _openedContentId = null;
      await _player?.stop();
      return;
    }
    final path = p.join(t.rootPath, t.relPath);
    PlaybackLog.add('open ${t.relPath}');
    if (Platform.isIOS) {
      // iOS keeps a backgrounded app running only while its audio session
      // is ACTIVE in the playback category; nothing activated it before.
      // Set the category HERE, right before playing, rather than trusting
      // the media-session setup to have done it: if that setup failed,
      // the session stays in iOS's default (SoloAmbient) and the app is
      // suspended -- music stopping -- shortly after going to background.
      try {
        final session = await AudioSession.instance;
        await session.configure(const AudioSessionConfiguration.music());
        final ok = await session.setActive(true);
        PlaybackLog.add('audio session music/playback active=$ok');
      } catch (e) {
        PlaybackLog.add('audio session setup FAILED $e');
      }
    }
    await _ensurePlayer().open(Media(path), play: true);
    // Only now -- once the engine has actually finished switching to this
    // track -- does it become the one a duration event can be attributed
    // to. See [_openedContentId]'s doc for why the timing matters.
    _openedContentId = t.contentId;
    notifyListeners();
  }

  Future<void> playFrom(List<Track> tracks, int index) async {
    queueController.setQueue(tracks, index);
    await _openCurrent();
  }

  Future<void> togglePlayPause() async {
    if (_player == null) return;
    // Explicit rather than playOrPause: routes through [play]/[pause] so
    // the optimistic flag update below applies on both halves.
    if (playing) {
      await pause();
    } else {
      await play();
    }
  }

  /// Explicit transport, for callers that know which they mean.
  ///
  /// The lock screen and notification send `play` and `pause` as distinct
  /// commands, and Android may send either when it thinks state has drifted.
  /// Answering both with a toggle turns a redundant "play" into a pause --
  /// the button does the opposite of what it says.
  /// Optimistic on both: the flag flips before the engine confirms, so the
  /// UI's play/pause glyphs never lag the tap behind [handlePlayingChange]'s
  /// pause debounce. The engine's stream then merely re-states the value.
  Future<void> play() async {
    if (_player == null) return;
    PlaybackLog.add('play() at ${_fmtPos()}');
    _setPlaying(true);
    await _player!.play();
  }

  Future<void> pause() async {
    if (_player == null) return;
    PlaybackLog.add('pause() at ${_fmtPos()}\n    ${StackTrace.current.toString().split('\n').skip(1).take(4).join('\n    ')}');
    _setPlaying(false);
    await _player!.pause();
  }

  Future<void> next() async {
    if (queueController.advance() != null) {
      await _openCurrent();
    } else {
      PlaybackLog.add('queue ended -> stop');
      await _player?.stop();
      playing = false;
      notifyListeners();
    }
  }

  Future<void> previous() async {
    queueController.previous();
    await _openCurrent();
  }

  Future<void> seek(Duration d) async => _player?.seek(d);

  Future<void> setVolume(double v01) async {
    volume = v01.clamp(0.0, 1.0);
    await _player?.setVolume(volume * 100);
    notifyListeners();
  }

  void toggleShuffle() {
    queueController.toggleShuffle(_rng.nextInt);
    notifyListeners();
  }

  // --- The queue as a scratch playlist ------------------------------------
  //
  // Adding never interrupts what is playing: that is the whole difference
  // between "play next" and "play". If nothing is playing at all, the first
  // added track starts, because queueing into silence and getting silence is
  // not what anyone means.

  Future<void> playNext(List<Track> tracks) async {
    final wasIdle = queueController.current == null;
    queueController.insertNext(tracks);
    notifyListeners();
    if (wasIdle) await _openCurrent();
  }

  Future<void> addToQueue(List<Track> tracks) async {
    final wasIdle = queueController.current == null;
    queueController.append(tracks);
    notifyListeners();
    if (wasIdle) await _openCurrent();
  }

  /// Jumps to a position in the queue and plays it.
  Future<void> playQueueIndex(int i) async {
    if (i < 0 || i >= queueController.queue.length) return;
    queueController.setIndex(i);
    await _openCurrent();
  }

  bool removeFromQueue(int i) {
    final removed = queueController.removeAt(i);
    if (removed) notifyListeners();
    return removed;
  }

  bool moveInQueue(int from, int to) {
    final moved = queueController.move(from, to);
    if (moved) notifyListeners();
    return moved;
  }

  void clearUpcoming() {
    queueController.clearUpcoming();
    notifyListeners();
  }

  @override
  Future<void> dispose() async {
    _pauseBroadcast?.cancel();
    await _player?.dispose();
    super.dispose();
  }
}
