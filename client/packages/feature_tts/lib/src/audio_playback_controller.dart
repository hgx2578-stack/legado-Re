import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:core_domain/core_domain.dart';
import 'package:core_network/core_network.dart';
import 'package:feature_tts/src/tts_audio_helpers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:video_player/video_player.dart';

typedef AudioUrlLoader = Future<String?> Function(BookChapter chapter);
typedef AudioChallengeVerifier =
    Future<bool> Function(
      String url,
      String title,
      Map<String, String> headers,
    );

/// Shared playback controller powering both [AudioPlayScreen] and the global
/// [FloatingAudioMiniPlayer] so playback keeps running seamlessly across
/// navigation and can be restored without reloading the active stream.
class AudioPlaybackController extends ChangeNotifier {
  AudioPlaybackController();

  static final AudioPlaybackController instance = AudioPlaybackController();

  static const List<double> speeds = <double>[
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    1.75,
    2.0,
    2.5,
    3.0,
  ];
  static const List<int> sleepOptions = <int>[0, 15, 30, 45, 60];

  AudioPlayer? _audioPlayer;
  VideoPlayerController? _mediaController;
  final Expando<bool> _mediaControllerDisposed = Expando<bool>();
  HttpServer? _proxyServer;
  HttpClient? _proxyClient;

  StreamSubscription<PlayerState>? _stateSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;
  StreamSubscription<void>? _completeSub;
  Timer? _sleepTimer;
  Timer? _sleepTicker;

  Book? _book;
  List<BookChapter> _chapters = const <BookChapter>[];
  AudioUrlLoader? _loadAudioUrl;
  AudioUrlLoader? _onRefreshEpisode;
  Map<String, String> _requestHeaders = const <String, String>{};
  ValueChanged<int>? _onChapterChanged;
  AudioChallengeVerifier? _onVerifyChallenge;

  int _fullScreenDepth = 0;
  int _chapterIndex = 0;
  int _loadGeneration = 0;
  bool _disposed = false;
  bool _loading = false;
  bool _isPlaying = false;
  bool _wasPlaying = false;
  bool _isSeeking = false;
  bool _completionDispatched = false;
  double _speed = 1.0;
  int _sleepMinutes = 0;
  bool _sleepAfterEpisode = false;
  DateTime? _sleepDeadline;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  MediaStreamTarget? _currentTarget;
  String? _errorMessage;
  AntiBotChallengeException? _pendingChallenge;

  bool get _preferMedia3Controller =>
      kIsWeb ||
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.macOS;

  Book? get book => _book;
  List<BookChapter> get chapters => _chapters;
  int get chapterIndex => _chapterIndex;
  BookChapter? get currentChapter =>
      _chapters.isEmpty || _chapterIndex < 0 || _chapterIndex >= _chapters.length
      ? null
      : _chapters[_chapterIndex];
  bool get hasSession => _book != null && _chapters.isNotEmpty;
  bool get isFullScreenOpen => _fullScreenDepth > 0;
  bool get shouldShowMiniPlayer =>
      hasSession && !isFullScreenOpen && (_isPlaying || _loading || _currentTarget != null);
  bool get loading => _loading;
  bool get isPlaying => _isPlaying;
  bool get isSeeking => _isSeeking;
  double get speed => _speed;
  int get sleepMinutes => _sleepMinutes;
  bool get sleepAfterEpisode => _sleepAfterEpisode;
  DateTime? get sleepDeadline => _sleepDeadline;
  bool get hasSleepTimer => _sleepAfterEpisode || _sleepDeadline != null;
  Duration get position => _position;
  Duration get duration => _duration;
  double get progress => _duration.inMilliseconds <= 0
      ? 0.0
      : (_position.inMilliseconds / _duration.inMilliseconds).clamp(0.0, 1.0);
  String? get errorMessage => _errorMessage;
  AntiBotChallengeException? get pendingChallenge => _pendingChallenge;
  bool get hasPrev => _chapterIndex > 0;
  bool get hasNext => _chapterIndex + 1 < _chapters.length;
  bool get canVerifyChallenge =>
      _pendingChallenge != null && _onVerifyChallenge != null;

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _notifySafely() {
    if (_disposed) return;
    final binding = WidgetsBinding.instance;
    if (binding.schedulerPhase == SchedulerPhase.idle ||
        binding.schedulerPhase == SchedulerPhase.postFrameCallbacks) {
      _notify();
      return;
    }
    binding.addPostFrameCallback((_) => _notify());
  }

  void enterFullScreen() {
    _fullScreenDepth++;
    _notifySafely();
  }

  void exitFullScreen() {
    if (_fullScreenDepth > 0) {
      _fullScreenDepth--;
    }
    // If leaving fullscreen after a failed load with no active stream, clear
    // the dead session so no broken mini-player lingers over the bookshelf.
    if (_fullScreenDepth == 0 &&
        !_isPlaying &&
        !_loading &&
        _currentTarget == null &&
        _errorMessage != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed &&
            _fullScreenDepth == 0 &&
            !_isPlaying &&
            !_loading &&
            _currentTarget == null &&
            _errorMessage != null) {
          unawaited(dismiss());
        }
      });
      return;
    }
    _notifySafely();
  }

  /// Attaches a full-screen audio page session. If the exact same book is
  /// already active (e.g. restoring from the mini-player) playback continues
  /// seamlessly without reloading.
  Future<void> attachSession({
    required Book book,
    required List<BookChapter> chapters,
    required int initialChapterIndex,
    required bool autoPlay,
    AudioUrlLoader? loadAudioUrl,
    AudioUrlLoader? onRefreshEpisode,
    Map<String, String> requestHeaders = const <String, String>{},
    ValueChanged<int>? onChapterChanged,
    AudioChallengeVerifier? onVerifyChallenge,
  }) async {
    final safeIdx = chapters.isEmpty
        ? 0
        : initialChapterIndex.clamp(0, chapters.length - 1);
    final sameBook = _book?.id == book.id && chapters.isNotEmpty;
    final hasActivePlayback =
        sameBook && (_isPlaying || _loading || _currentTarget != null);

    _book = book;
    _chapters = chapters;
    _loadAudioUrl = loadAudioUrl;
    _onRefreshEpisode = onRefreshEpisode;
    _requestHeaders = requestHeaders;
    _onChapterChanged = onChapterChanged;
    _onVerifyChallenge = onVerifyChallenge;

    if (chapters.isEmpty) {
      _chapterIndex = 0;
      _notifySafely();
      return;
    }

    if (hasActivePlayback && safeIdx == _chapterIndex) {
      _notifySafely();
      return;
    }

    await loadAndPlayChapter(
      safeIdx,
      autoPlay: autoPlay,
      notifyChapterChange: false,
    );
  }

  /// Stops playback, releases backends/proxy, and hides the mini-player.
  Future<void> dismiss() async {
    _loadGeneration++;
    _clearSleepTimer();
    _book = null;
    _chapters = const <BookChapter>[];
    _loadAudioUrl = null;
    _onRefreshEpisode = null;
    _requestHeaders = const <String, String>{};
    _onChapterChanged = null;
    _onVerifyChallenge = null;
    _chapterIndex = 0;
    _loading = false;
    _isPlaying = false;
    _isSeeking = false;
    _position = Duration.zero;
    _duration = Duration.zero;
    _currentTarget = null;
    _errorMessage = null;
    _pendingChallenge = null;
    _notify();
    await _disposeBackends();
  }

  void setSeeking(bool seeking) {
    if (_isSeeking == seeking) return;
    _isSeeking = seeking;
    _notify();
  }

  Future<void> seekTo(Duration target) async {
    _isSeeking = false;
    _position = target;
    _notify();
    try {
      final media = _mediaController;
      if (media != null && media.value.isInitialized) {
        await media.seekTo(target);
      } else {
        await _audioPlayer?.seek(target);
      }
    } catch (_) {}
  }

  Future<void> seekBy(Duration delta) async {
    if (_duration <= Duration.zero) return;
    final nextMs = (_position + delta).inMilliseconds.clamp(
      0,
      _duration.inMilliseconds,
    );
    await seekTo(Duration(milliseconds: nextMs));
  }

  Future<void> _safeDisposeMediaController(
    VideoPlayerController? controller,
  ) async {
    if (controller == null || _mediaControllerDisposed[controller] == true) {
      return;
    }
    _mediaControllerDisposed[controller] = true;
    controller.removeListener(_onMediaControllerChanged);
    try {
      await controller.dispose();
    } catch (_) {}
  }

  Future<void> _disposeBackends() async {
    _completionDispatched = false;
    _wasPlaying = false;
    final media = _mediaController;
    _mediaController = null;
    await _safeDisposeMediaController(media);

    await _stateSub?.cancel();
    _stateSub = null;
    await _positionSub?.cancel();
    _positionSub = null;
    await _durationSub?.cancel();
    _durationSub = null;
    await _completeSub?.cancel();
    _completeSub = null;

    final audio = _audioPlayer;
    _audioPlayer = null;
    if (audio != null) {
      try {
        await audio.dispose();
      } catch (_) {}
    }

    await _closeProxy();
  }

  Future<void> _closeProxy() async {
    final server = _proxyServer;
    _proxyServer = null;
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (_) {}
    }
    final client = _proxyClient;
    _proxyClient = null;
    client?.close(force: true);
  }

  void _onMediaControllerChanged() {
    final controller = _mediaController;
    if (_disposed || controller == null) {
      return;
    }
    final value = controller.value;
    if (value.hasError && _errorMessage == null) {
      _wasPlaying = false;
      _isPlaying = false;
      _errorMessage = '音频解码失败: ${value.errorDescription ?? '播放异常'}';
      _notify();
      return;
    }
    if (!value.isInitialized) {
      return;
    }
    final duration = value.duration;
    final position = value.position;
    final wasPlaying = _wasPlaying;
    _wasPlaying = value.isPlaying;
    final ended =
        wasPlaying &&
        !_isSeeking &&
        duration > Duration.zero &&
        !value.isPlaying &&
        position >= duration - const Duration(milliseconds: 250);

    _isPlaying = value.isPlaying;
    if (!_isSeeking) {
      _position = position;
    }
    _duration = duration;
    _notify();

    if (ended && !_completionDispatched) {
      _completionDispatched = true;
      _handleTrackCompleted();
    } else if (value.isPlaying) {
      _completionDispatched = false;
    }
  }

  void _handleTrackCompleted() {
    if (_disposed) {
      return;
    }
    if (_sleepAfterEpisode) {
      _clearSleepTimer();
      _isPlaying = false;
      _position = Duration.zero;
      _notify();
      return;
    }
    if (_chapterIndex + 1 < _chapters.length) {
      unawaited(loadAndPlayChapter(_chapterIndex + 1, autoPlay: true));
    } else {
      _isPlaying = false;
      _position = Duration.zero;
      _notify();
    }
  }

  AudioPlayer? _ensureAudioPlayer() {
    if (_audioPlayer != null) {
      return _audioPlayer;
    }
    AudioPlayer? created;
    runZonedGuarded(
      () {
        final instance = AudioPlayer();
        _audioPlayer = instance;
        created = instance;
        _bindAudioPlayerStreams(instance);
      },
      (error, _) {
        if (error is MissingPluginException && !_disposed) {
          _errorMessage = '当前运行环境不支持系统音频播放插件';
          _notify();
        }
      },
    );
    return created;
  }

  void _bindAudioPlayerStreams(AudioPlayer player) {
    try {
      _stateSub = player.onPlayerStateChanged.listen((state) {
        if (_disposed) return;
        _isPlaying = state == PlayerState.playing;
        _notify();
      });
      _positionSub = player.onPositionChanged.listen((pos) {
        if (_disposed || _isSeeking) return;
        _position = pos;
        _notify();
      });
      _durationSub = player.onDurationChanged.listen((dur) {
        if (_disposed) return;
        _duration = dur;
        _notify();
      });
      _completeSub = player.onPlayerComplete.listen((_) {
        _handleTrackCompleted();
      });
    } on MissingPluginException {
      // Ignore missing audio plugin in headless tests.
    } catch (_) {}
  }

  Future<String> _resolveAudioPlayersPlayableUrl(
    MediaStreamTarget target,
  ) async {
    if (target.headers.isEmpty ||
        kIsWeb ||
        (!target.url.startsWith('http://') &&
            !target.url.startsWith('https://'))) {
      return target.url;
    }
    await _closeProxy();
    final client = HttpClient()..autoUncompress = false;
    _proxyClient = client;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _proxyServer = server;
    unawaited(() async {
      await for (final req in server) {
        try {
          final upstreamReq = await client.openUrl(
            req.method,
            Uri.parse(target.url),
          );
          upstreamReq.followRedirects = true;
          target.headers.forEach(upstreamReq.headers.set);
          final range = req.headers.value(HttpHeaders.rangeHeader);
          if (range != null && range.isNotEmpty) {
            upstreamReq.headers.set(HttpHeaders.rangeHeader, range);
          }
          final upstreamRes = await upstreamReq.close();
          req.response.statusCode = upstreamRes.statusCode;
          for (final name in const <String>[
            HttpHeaders.contentTypeHeader,
            HttpHeaders.contentLengthHeader,
            HttpHeaders.contentRangeHeader,
            HttpHeaders.acceptRangesHeader,
          ]) {
            final value = upstreamRes.headers.value(name);
            if (value != null && value.isNotEmpty) {
              req.response.headers.set(name, value);
            }
          }
          await upstreamRes.pipe(req.response);
        } catch (_) {
          try {
            req.response.statusCode = HttpStatus.badGateway;
            await req.response.close();
          } catch (_) {}
        }
      }
    }());
    return 'http://127.0.0.1:${server.port}/stream';
  }

  Future<void> loadAndPlayChapter(
    int index, {
    required bool autoPlay,
    bool notifyChapterChange = true,
    bool forceRefresh = false,
  }) async {
    if (_chapters.isEmpty) {
      return;
    }
    final generation = ++_loadGeneration;
    final safeIdx = index.clamp(0, _chapters.length - 1);
    final chapter = _chapters[safeIdx];

    await _disposeBackends();
    if (_disposed || generation != _loadGeneration) {
      return;
    }

    _chapterIndex = safeIdx;
    _loading = true;
    _isPlaying = false;
    _errorMessage = null;
    _pendingChallenge = null;
    _position = Duration.zero;
    _duration = Duration.zero;
    _currentTarget = null;
    _notifySafely();

    if (notifyChapterChange) {
      _onChapterChanged?.call(safeIdx);
    }

    try {
      String? rawUrl;
      final refreshLoader = _onRefreshEpisode;
      if (forceRefresh && refreshLoader != null) {
        rawUrl = await refreshLoader(chapter);
      } else if (_loadAudioUrl != null) {
        rawUrl = await _loadAudioUrl!(chapter);
      } else if (chapter.url.trim().isNotEmpty) {
        rawUrl = chapter.url.trim();
      }
      if (_disposed || generation != _loadGeneration) {
        return;
      }
      final target = rawUrl == null
          ? null
          : MediaStreamTarget.parse(
              rawUrl,
              baseHeaders: _requestHeaders,
              stripFragment: true,
            );
      if (target == null || target.url.isEmpty) {
        _loading = false;
        _currentTarget = null;
        _errorMessage = '未能解析出本集音频播放地址';
        _notify();
        return;
      }
      _currentTarget = target;
      if (autoPlay) {
        await _prepareAndMaybePlay(
          target,
          autoPlay: true,
          generation: generation,
        );
      } else {
        _loading = false;
        _notify();
      }
    } on AntiBotChallengeException catch (error) {
      if (_disposed || generation != _loadGeneration) {
        return;
      }
      _loading = false;
      _pendingChallenge = error;
      _errorMessage = error.message;
      _notify();
    } catch (error) {
      if (_disposed || generation != _loadGeneration) {
        return;
      }
      _loading = false;
      _errorMessage = '音频地址解析失败: $error';
      _notify();
    }
  }

  Future<void> _prepareAndMaybePlay(
    MediaStreamTarget target, {
    required bool autoPlay,
    required int generation,
  }) async {
    final uri = Uri.tryParse(target.url);
    final isHttp =
        uri != null && (uri.scheme == 'http' || uri.scheme == 'https');

    if (_preferMedia3Controller && isHttp) {
      VideoPlayerController? controller;
      try {
        controller = VideoPlayerController.networkUrl(
          uri,
          httpHeaders: target.headers,
          formatHint: target.isHls ? VideoFormat.hls : null,
          videoPlayerOptions: VideoPlayerOptions(
            allowBackgroundPlayback: true,
          ),
        );
        _mediaController = controller;
        await controller.initialize();
        if (_disposed ||
            generation != _loadGeneration ||
            !identical(_mediaController, controller)) {
          await _safeDisposeMediaController(controller);
          return;
        }
        controller.addListener(_onMediaControllerChanged);
        await controller.setPlaybackSpeed(_speed);
        if (autoPlay) {
          await controller.play();
        }
        _wasPlaying = controller.value.isPlaying;
        _loading = false;
        _duration = controller.value.duration;
        _position = controller.value.position;
        _isPlaying = controller.value.isPlaying;
        _errorMessage = null;
        _notify();
        return;
      } on MissingPluginException {
        if (identical(_mediaController, controller)) {
          _mediaController = null;
        }
        await _safeDisposeMediaController(controller);
      } on UnimplementedError {
        if (identical(_mediaController, controller)) {
          _mediaController = null;
        }
        await _safeDisposeMediaController(controller);
      } catch (error) {
        if (identical(_mediaController, controller)) {
          _mediaController = null;
        }
        await _safeDisposeMediaController(controller);
        if (_disposed || generation != _loadGeneration) {
          return;
        }
        _loading = false;
        _isPlaying = false;
        _errorMessage = '音频播放失败: $error';
        _notify();
        return;
      }
    }

    final player = _ensureAudioPlayer();
    if (player == null) {
      if (!_disposed && generation == _loadGeneration) {
        _loading = false;
        _notify();
      }
      return;
    }
    try {
      await applyTtsAudioContext(
        player,
        backgroundPlay: true,
        allowSimultaneousPlay: false,
      );
      final sourceUrl = await _resolveAudioPlayersPlayableUrl(target);
      if (_disposed || generation != _loadGeneration) {
        await _closeProxy();
        return;
      }
      await player.setPlaybackRate(_speed);
      if (autoPlay) {
        await player.play(UrlSource(sourceUrl));
      } else {
        await player.setSource(UrlSource(sourceUrl));
      }
      if (!_disposed && generation == _loadGeneration) {
        _loading = false;
        _isPlaying = autoPlay;
        _errorMessage = null;
        _notify();
      }
    } on MissingPluginException {
      await _closeProxy();
      if (!_disposed && generation == _loadGeneration) {
        _loading = false;
        _errorMessage = '当前运行环境不支持系统音频播放插件';
        _notify();
      }
    } catch (error) {
      await _closeProxy();
      if (!_disposed && generation == _loadGeneration) {
        _loading = false;
        _errorMessage = '音频播放失败: $error';
        _notify();
      }
    }
  }

  Future<void> _playCurrent() async {
    final target = _currentTarget;
    if (target == null || target.url.isEmpty) {
      await loadAndPlayChapter(_chapterIndex, autoPlay: true);
      return;
    }
    final generation = ++_loadGeneration;
    _loading = true;
    _errorMessage = null;
    _notify();
    await _disposeBackends();
    if (_disposed || generation != _loadGeneration) {
      return;
    }
    await _prepareAndMaybePlay(
      target,
      autoPlay: true,
      generation: generation,
    );
  }

  Future<void> togglePlayPause() async {
    final media = _mediaController;
    if (media != null && media.value.isInitialized) {
      if (media.value.isPlaying) {
        _wasPlaying = false;
        await media.pause();
      } else {
        await media.play();
      }
      return;
    }

    if (_isPlaying) {
      try {
        await _audioPlayer?.pause();
      } catch (_) {}
      if (!_disposed) {
        _isPlaying = false;
        _notify();
      }
      return;
    }
    if (_audioPlayer != null &&
        _position > Duration.zero &&
        _currentTarget != null) {
      try {
        await _audioPlayer!.resume();
        if (!_disposed) {
          _isPlaying = true;
          _notify();
        }
        return;
      } catch (_) {}
    }
    await _playCurrent();
  }

  Future<void> playPrevious() async {
    if (!hasPrev) return;
    await loadAndPlayChapter(_chapterIndex - 1, autoPlay: true);
  }

  Future<void> playNext() async {
    if (!hasNext) return;
    await loadAndPlayChapter(_chapterIndex + 1, autoPlay: true);
  }

  Future<void> setSpeed(double nextSpeed) async {
    _speed = nextSpeed;
    _notify();
    try {
      final media = _mediaController;
      if (media != null && media.value.isInitialized) {
        await media.setPlaybackSpeed(nextSpeed);
      } else {
        await _audioPlayer?.setPlaybackRate(nextSpeed);
      }
    } catch (_) {}
  }

  void _clearSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTicker?.cancel();
    _sleepTicker = null;
    _sleepMinutes = 0;
    _sleepAfterEpisode = false;
    _sleepDeadline = null;
  }

  void applySleepSelection({int minutes = 0, bool afterEpisode = false}) {
    _clearSleepTimer();
    if (afterEpisode) {
      _sleepAfterEpisode = true;
      _notify();
      return;
    }
    if (minutes <= 0) {
      _notify();
      return;
    }
    _sleepMinutes = minutes;
    _sleepDeadline = DateTime.now().add(Duration(minutes: minutes));
    _notify();
    _sleepTimer = Timer(Duration(minutes: minutes), () async {
      _wasPlaying = false;
      try {
        await _mediaController?.pause();
        await _audioPlayer?.pause();
      } catch (_) {}
      if (!_disposed) {
        _isPlaying = false;
        _clearSleepTimer();
        _notify();
      }
    });
    _sleepTicker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (_disposed) return;
      _notify();
    });
  }

  Future<void> verifyAndRetry() async {
    final challenge = _pendingChallenge;
    final verifier = _onVerifyChallenge;
    if (challenge == null || verifier == null) {
      await loadAndPlayChapter(
        _chapterIndex,
        autoPlay: true,
        notifyChapterChange: false,
        forceRefresh: true,
      );
      return;
    }
    final ok = await verifier(
      challenge.challengeUrl,
      '${_book?.title ?? '有声听书'} - 人机验证',
      challenge.headers,
    );
    if (ok && !_disposed) {
      await loadAndPlayChapter(
        _chapterIndex,
        autoPlay: true,
        notifyChapterChange: false,
        forceRefresh: true,
      );
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _loadGeneration++;
    _clearSleepTimer();
    unawaited(_disposeBackends());
    super.dispose();
  }
}
