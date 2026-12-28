import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:feature_tts/feature_tts.dart';
import 'package:flutter/foundation.dart';

/// Bridges [AudioPlaybackController] with the OS media session
/// (`audio_service` + `audio_session`) on Android and iOS so audiobooks keep
/// playing in the background and with the screen locked, exposing lock-screen
/// and notification controls without adding startup cost for non-audio users.
class AudioBackgroundBridge {
  AudioBackgroundBridge._();

  static final AudioBackgroundBridge instance = AudioBackgroundBridge._();

  AudioPlaybackController? _controller;
  _LegadoAudioHandler? _handler;
  Future<void>? _initFuture;
  AudioSession? _session;
  StreamSubscription<void>? _noisySub;
  StreamSubscription<AudioInterruptionEvent>? _interruptionSub;

  String? _lastMediaKey;
  Duration? _lastDuration;
  bool? _lastPlaying;
  bool? _lastLoading;
  double? _lastSpeed;
  bool? _lastHasPrev;
  bool? _lastHasNext;
  Duration _lastPushedPosition = Duration.zero;
  DateTime _lastPositionPushAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _resumeAfterInterruption = false;

  bool get _isMobilePlatform =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  void attach(AudioPlaybackController controller) {
    if (!_isMobilePlatform || identical(_controller, controller)) return;
    _controller?.removeListener(_onControllerChanged);
    _controller = controller;
    controller.addListener(_onControllerChanged);
    _onControllerChanged();
  }

  void detach() {
    _controller?.removeListener(_onControllerChanged);
    _controller = null;
    unawaited(_noisySub?.cancel());
    _noisySub = null;
    unawaited(_interruptionSub?.cancel());
    _interruptionSub = null;
  }

  Future<void> _ensureInitialized() {
    if (_handler != null) return Future<void>.value();
    return _initFuture ??= _init();
  }

  Future<void> _init() async {
    try {
      final session = await AudioSession.instance;
      _session = session;
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        await session.configure(const AudioSessionConfiguration.speech());
        _interruptionSub = session.interruptionEventStream.listen((event) {
          final ctrl = _controller;
          if (ctrl == null) return;
          if (event.begin) {
            if (ctrl.isPlaying) {
              _resumeAfterInterruption =
                  event.type == AudioInterruptionType.pause ||
                  event.type == AudioInterruptionType.duck;
              unawaited(ctrl.togglePlayPause());
            }
          } else if (_resumeAfterInterruption) {
            _resumeAfterInterruption = false;
            if (!ctrl.isPlaying && ctrl.hasSession) {
              unawaited(ctrl.togglePlayPause());
            }
          }
        });
      }
      _noisySub = session.becomingNoisyEventStream.listen((_) {
        final ctrl = _controller;
        if (ctrl != null && ctrl.isPlaying) {
          unawaited(ctrl.togglePlayPause());
        }
      });
    } catch (error) {
      debugPrint('LegadoAudio: AudioSession setup failed: $error');
    }

    try {
      _handler = await AudioService.init(
        builder: () => _LegadoAudioHandler(this),
        config: const AudioServiceConfig(
          androidNotificationChannelId: 'io.legado.reader_app.audio',
          androidNotificationChannelName: '有声听书播放控制',
          androidNotificationOngoing: true,
          androidStopForegroundOnPause: true,
        ),
      );
    } catch (error) {
      debugPrint('LegadoAudio: AudioService init failed: $error');
      _initFuture = null;
    }
  }

  void _onControllerChanged() {
    final ctrl = _controller;
    if (ctrl == null) return;
    if (!ctrl.hasSession) {
      _resetSnapshot();
      final handler = _handler;
      if (handler != null) {
        handler.clearToIdle();
      }
      return;
    }
    // Lazily spin up the OS foreground service only when audio playback begins.
    if (_handler == null) {
      if (ctrl.isPlaying || ctrl.loading) {
        unawaited(_ensureInitialized().then((_) => _syncToHandler()));
      }
      return;
    }
    _syncToHandler();
  }

  void _resetSnapshot() {
    _lastMediaKey = null;
    _lastDuration = null;
    _lastPlaying = null;
    _lastLoading = null;
    _lastSpeed = null;
    _lastHasPrev = null;
    _lastHasNext = null;
    _lastPushedPosition = Duration.zero;
    _lastPositionPushAt = DateTime.fromMillisecondsSinceEpoch(0);
    _resumeAfterInterruption = false;
  }

  void _syncToHandler() {
    final ctrl = _controller;
    final handler = _handler;
    if (ctrl == null || handler == null || !ctrl.hasSession) return;

    final book = ctrl.book!;
    final chapter = ctrl.currentChapter;
    final mediaKey = '${book.id}|${ctrl.chapterIndex}|${chapter?.title ?? ''}';
    final duration = ctrl.duration > Duration.zero ? ctrl.duration : null;

    if (mediaKey != _lastMediaKey || duration != _lastDuration) {
      _lastMediaKey = mediaKey;
      _lastDuration = duration;
      final cover = book.effectiveCoverUrl?.trim() ?? '';
      final artUri =
          (cover.startsWith('http://') || cover.startsWith('https://'))
          ? Uri.tryParse(cover)
          : null;
      handler.updateMediaItem(
        MediaItem(
          id: mediaKey,
          title: (chapter?.title.trim().isNotEmpty ?? false)
              ? chapter!.title.trim()
              : book.title,
          album: book.title,
          artist: book.author.trim().isNotEmpty ? book.author : book.originName,
          artUri: artUri,
          duration: duration,
        ),
      );
    }

    final now = DateTime.now();
    final stateChanged =
        ctrl.isPlaying != _lastPlaying ||
        ctrl.loading != _lastLoading ||
        ctrl.speed != _lastSpeed ||
        ctrl.hasPrev != _lastHasPrev ||
        ctrl.hasNext != _lastHasNext;
    final posDelta = (ctrl.position - _lastPushedPosition).inMilliseconds.abs();
    final periodicDue =
        now.difference(_lastPositionPushAt) >= const Duration(seconds: 5);

    if (!stateChanged && posDelta < 2000 && !periodicDue) {
      return;
    }

    _lastPlaying = ctrl.isPlaying;
    _lastLoading = ctrl.loading;
    _lastSpeed = ctrl.speed;
    _lastHasPrev = ctrl.hasPrev;
    _lastHasNext = ctrl.hasNext;
    _lastPushedPosition = ctrl.position;
    _lastPositionPushAt = now;

    // On Android, Media3 / AudioPlayer already acquire and manage audio focus;
    // calling audio_session.setActive(true) triggers a competing
    // AUDIOFOCUS_GAIN in the same process and immediately dispatches
    // AUDIOFOCUS_LOSS (-1) back to the player.
    if (ctrl.isPlaying && defaultTargetPlatform == TargetPlatform.iOS) {
      unawaited(_session?.setActive(true));
    }

    final processingState = ctrl.loading
        ? AudioProcessingState.loading
        : AudioProcessingState.ready;
    final controls = <MediaControl>[
      if (ctrl.hasPrev) MediaControl.skipToPrevious,
      ctrl.isPlaying ? MediaControl.pause : MediaControl.play,
      if (ctrl.hasNext) MediaControl.skipToNext,
      MediaControl.stop,
    ];
    final compactIndices = <int>[
      for (var i = 0; i < controls.length && i < 3; i++) i,
    ];

    handler.playbackState.add(
      PlaybackState(
        controls: controls,
        systemActions: const <MediaAction>{
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
        },
        androidCompactActionIndices: compactIndices,
        processingState: processingState,
        playing: ctrl.isPlaying,
        updatePosition: ctrl.position,
        speed: ctrl.speed,
      ),
    );
  }
}

class _LegadoAudioHandler extends BaseAudioHandler with SeekHandler {
  _LegadoAudioHandler(this._bridge);

  final AudioBackgroundBridge _bridge;

  AudioPlaybackController? get _ctrl => _bridge._controller;

  void clearToIdle() {
    playbackState.add(
      PlaybackState(
        controls: const <MediaControl>[],
        processingState: AudioProcessingState.idle,
        playing: false,
      ),
    );
  }

  @override
  Future<void> play() async {
    final ctrl = _ctrl;
    if (ctrl != null && ctrl.hasSession && !ctrl.isPlaying) {
      await ctrl.togglePlayPause();
    }
  }

  @override
  Future<void> pause() async {
    final ctrl = _ctrl;
    if (ctrl != null && ctrl.isPlaying) {
      await ctrl.togglePlayPause();
    }
  }

  @override
  Future<void> stop() async {
    final ctrl = _ctrl;
    if (ctrl != null) {
      await ctrl.dismiss();
    }
    clearToIdle();
    await super.stop();
  }

  @override
  Future<void> seek(Duration position) async {
    final ctrl = _ctrl;
    if (ctrl != null) {
      await ctrl.seekTo(position);
    }
  }

  @override
  Future<void> fastForward() async {
    final ctrl = _ctrl;
    if (ctrl != null) {
      await ctrl.seekBy(const Duration(seconds: 10));
    }
  }

  @override
  Future<void> rewind() async {
    final ctrl = _ctrl;
    if (ctrl != null) {
      await ctrl.seekBy(const Duration(seconds: -10));
    }
  }

  @override
  Future<void> skipToNext() async {
    final ctrl = _ctrl;
    if (ctrl != null && ctrl.hasNext) {
      await ctrl.playNext();
    }
  }

  @override
  Future<void> skipToPrevious() async {
    final ctrl = _ctrl;
    if (ctrl != null && ctrl.hasPrev) {
      await ctrl.playPrevious();
    }
  }

  @override
  Future<void> setSpeed(double speed) async {
    final ctrl = _ctrl;
    if (ctrl != null) {
      await ctrl.setSpeed(speed);
    }
  }
}
