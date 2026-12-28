import 'dart:async';

import 'package:core_domain/core_domain.dart';
import 'package:core_network/core_network.dart';
import 'package:design_system/design_system.dart';
import 'package:feature_video/src/video_episode_directory.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

enum _VideoFitMode {
  contain('适应', BoxFit.contain),
  cover('填充', BoxFit.cover),
  fill('拉伸', BoxFit.fill);

  const _VideoFitMode(this.label, this.boxFit);

  final String label;
  final BoxFit boxFit;
}

class VideoPlayerScreen extends StatefulWidget {
  const VideoPlayerScreen({
    super.key,
    required this.book,
    this.chapters = const <BookChapter>[],
    this.initialChapterIndex = 0,
    this.loadVideoUrl,
    this.onRefreshEpisode,
    this.httpHeaders = const <String, String>{},
    this.onChapterChanged,
    this.inBookshelf = true,
    this.onToggleShelf,
    this.onVerifyChallenge,
  });

  final Book book;
  final List<BookChapter> chapters;
  final int initialChapterIndex;
  final Future<String?> Function(BookChapter chapter)? loadVideoUrl;
  final Future<String?> Function(BookChapter chapter)? onRefreshEpisode;
  final Map<String, String> httpHeaders;
  final ValueChanged<int>? onChapterChanged;
  final bool inBookshelf;
  final VoidCallback? onToggleShelf;
  final Future<bool> Function(
    String url,
    String title,
    Map<String, String> headers,
  )?
  onVerifyChallenge;

  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends State<VideoPlayerScreen>
    with SingleTickerProviderStateMixin {
  static const List<double> _speeds = <double>[
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    2.0,
    3.0,
  ];
  static const double _longPressBoostSpeed = 2.0;

  late final TabController _tabController;
  final GlobalKey _speedButtonKey = GlobalKey();
  VideoPlayerController? _controller;
  final Expando<bool> _controllerDisposed = Expando<bool>();

  late int _chapterIndex;
  int _loadGeneration = 0;
  bool _loadingStream = false;
  bool _showControls = true;
  bool _fullscreen = false;
  bool _episodeDrawerOpen = false;
  double _playbackSpeed = 1.0;
  double? _speedBeforeLongPress;
  bool _longPressBoosting = false;
  _VideoFitMode _fitMode = _VideoFitMode.contain;
  String? _streamUrl;
  String? _errorMessage;
  AntiBotChallengeException? _pendingChallenge;
  Timer? _autoHideTimer;
  Timer? _gestureHintTimer;
  String? _gestureHint;
  bool _isSeeking = false;
  double _seekDraftMs = 0.0;
  bool _wasPlaying = false;
  bool _autoAdvancing = false;

  bool get _hasPrev => widget.chapters.isNotEmpty && _chapterIndex > 0;
  bool get _hasNext =>
      widget.chapters.isNotEmpty && _chapterIndex + 1 < widget.chapters.length;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _chapterIndex = widget.chapters.isEmpty
        ? 0
        : widget.initialChapterIndex.clamp(0, widget.chapters.length - 1);
    if (widget.chapters.isNotEmpty) {
      unawaited(
        _loadEpisode(
          _chapterIndex,
          autoPlay: true,
          notifyChapterChange: false,
        ),
      );
    }
  }

  void _scheduleAutoHide() {
    _autoHideTimer?.cancel();
    final controller = _controller;
    if (!_showControls ||
        _episodeDrawerOpen ||
        controller == null ||
        !controller.value.isInitialized ||
        !controller.value.isPlaying) {
      return;
    }
    _autoHideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _showControls && !_isSeeking && !_episodeDrawerOpen) {
        setState(() => _showControls = false);
      }
    });
  }

  void _showTransientGestureHint(String message) {
    _gestureHintTimer?.cancel();
    if (!mounted) return;
    setState(() => _gestureHint = message);
    _gestureHintTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) {
        setState(() => _gestureHint = null);
      }
    });
  }

  @override
  void dispose() {
    _autoHideTimer?.cancel();
    _gestureHintTimer?.cancel();
    _loadGeneration++;
    if (_fullscreen) {
      unawaited(
        SystemChrome.setPreferredOrientations(const <DeviceOrientation>[]),
      );
      unawaited(
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge),
      );
    }
    _disposeController();
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _safeDisposeController(VideoPlayerController? controller) async {
    if (controller == null || _controllerDisposed[controller] == true) {
      return;
    }
    _controllerDisposed[controller] = true;
    controller.removeListener(_onControllerTick);
    try {
      await controller.dispose();
    } catch (_) {}
  }

  void _disposeController() {
    final old = _controller;
    _controller = null;
    _wasPlaying = false;
    unawaited(_safeDisposeController(old));
  }

  void _onControllerTick() {
    final controller = _controller;
    if (!mounted || controller == null) {
      return;
    }
    if (controller.value.hasError && _errorMessage == null) {
      _wasPlaying = false;
      setState(() {
        _errorMessage = '视频播放错误: ${controller.value.errorDescription ?? '无法解码流'}';
      });
      return;
    }
    final dur = controller.value.duration;
    final pos = controller.value.position;
    final isPlaying = controller.value.isPlaying;
    final wasPlaying = _wasPlaying;
    _wasPlaying = isPlaying;
    if (!_autoAdvancing &&
        wasPlaying &&
        !isPlaying &&
        !_isSeeking &&
        controller.value.isInitialized &&
        dur > Duration.zero &&
        pos >= dur - const Duration(milliseconds: 300) &&
        _chapterIndex + 1 < widget.chapters.length) {
      _autoAdvancing = true;
      final nextIndex = _chapterIndex + 1;
      unawaited(
        _loadEpisode(nextIndex, autoPlay: true).whenComplete(() {
          _autoAdvancing = false;
        }),
      );
      return;
    }
    if (!_isSeeking) {
      setState(() {});
    }
  }

  Future<void> _loadEpisode(
    int index, {
    required bool autoPlay,
    bool notifyChapterChange = true,
    bool forceRefresh = false,
  }) async {
    if (widget.chapters.isEmpty) {
      return;
    }
    final generation = ++_loadGeneration;
    final safeIdx = index.clamp(0, widget.chapters.length - 1);
    final chapter = widget.chapters[safeIdx];
    _disposeController();
    setState(() {
      _chapterIndex = safeIdx;
      _loadingStream = true;
      _errorMessage = null;
      _pendingChallenge = null;
      _streamUrl = null;
      _longPressBoosting = false;
      _speedBeforeLongPress = null;
    });

    if (notifyChapterChange) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && generation == _loadGeneration) {
          widget.onChapterChanged?.call(safeIdx);
        }
      });
    }

    try {
      String? url;
      final refreshLoader = widget.onRefreshEpisode;
      if (forceRefresh && refreshLoader != null) {
        url = await refreshLoader(chapter);
      } else if (widget.loadVideoUrl != null) {
        url = await widget.loadVideoUrl!(chapter);
      } else if (chapter.url.trim().isNotEmpty) {
        url = chapter.url.trim();
      }
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      final target = url == null
          ? null
          : MediaStreamTarget.parse(
              url,
              baseHeaders: widget.httpHeaders,
              stripFragment: true,
            );
      if (target == null || target.url.isEmpty) {
        setState(() {
          _loadingStream = false;
          _errorMessage = '未能解析出本集视频播放地址';
        });
        return;
      }

      final uri = Uri.tryParse(target.url);
      if (uri == null || !uri.hasScheme) {
        setState(() {
          _loadingStream = false;
          _errorMessage = '无效的视频播放地址: ${target.url}';
        });
        return;
      }

      final controller = VideoPlayerController.networkUrl(
        uri,
        httpHeaders: target.headers,
        formatHint: target.isHls ? VideoFormat.hls : null,
      );
      _controller = controller;
      _streamUrl = target.url;
      await controller.initialize();
      if (!mounted ||
          generation != _loadGeneration ||
          !identical(_controller, controller)) {
        await _safeDisposeController(controller);
        return;
      }
      controller.addListener(_onControllerTick);
      await controller.setPlaybackSpeed(_playbackSpeed);
      if (autoPlay) {
        await controller.play();
      }
      _wasPlaying = controller.value.isPlaying;
      setState(() => _loadingStream = false);
      _scheduleAutoHide();
    } on AntiBotChallengeException catch (error) {
      final failed = _controller;
      _controller = null;
      unawaited(_safeDisposeController(failed));
      if (mounted && generation == _loadGeneration) {
        setState(() {
          _loadingStream = false;
          _pendingChallenge = error;
          _errorMessage = error.message;
        });
      }
    } on MissingPluginException {
      final failed = _controller;
      _controller = null;
      unawaited(_safeDisposeController(failed));
      if (mounted && generation == _loadGeneration) {
        setState(() {
          _loadingStream = false;
          _errorMessage = '当前运行环境不支持系统视频播放插件';
        });
      }
    } catch (error) {
      final failed = _controller;
      _controller = null;
      unawaited(_safeDisposeController(failed));
      if (mounted && generation == _loadGeneration) {
        setState(() {
          _loadingStream = false;
          _errorMessage = '视频加载失败: $error';
        });
      }
    }
  }

  Future<void> _verifyAndRetry() async {
    final challenge = _pendingChallenge;
    final verifier = widget.onVerifyChallenge;
    if (challenge == null || verifier == null) {
      await _loadEpisode(
        _chapterIndex,
        autoPlay: true,
        notifyChapterChange: false,
        forceRefresh: true,
      );
      return;
    }
    final ok = await verifier(
      challenge.challengeUrl,
      '${widget.book.title} - 人机验证',
      challenge.headers,
    );
    if (ok && mounted) {
      await _loadEpisode(
        _chapterIndex,
        autoPlay: true,
        notifyChapterChange: false,
        forceRefresh: true,
      );
    }
  }

  Future<void> _togglePlayPause() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      return;
    }
    if (controller.value.isPlaying) {
      _wasPlaying = false;
      _autoHideTimer?.cancel();
      await controller.pause();
    } else {
      await controller.play();
      _scheduleAutoHide();
    }
  }

  Future<void> _seekBy(Duration delta) async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      return;
    }
    final dur = controller.value.duration;
    if (dur <= Duration.zero) return;
    final raw = controller.value.position + delta;
    final clamped = raw < Duration.zero
        ? Duration.zero
        : (raw > dur ? dur : raw);
    await controller.seekTo(clamped);
    _showTransientGestureHint(
      delta.isNegative
          ? '« 快退 ${delta.inSeconds.abs()} 秒'
          : '快进 ${delta.inSeconds} 秒 »',
    );
  }

  Future<void> _setSpeed(double speed) async {
    setState(() => _playbackSpeed = speed);
    final controller = _controller;
    if (controller != null && controller.value.isInitialized) {
      await controller.setPlaybackSpeed(speed);
    }
  }

  void _startLongPressBoost() {
    final controller = _controller;
    if (controller == null ||
        !controller.value.isInitialized ||
        controller.value.hasError) {
      return;
    }
    final boost = _playbackSpeed >= _longPressBoostSpeed
        ? 3.0
        : _longPressBoostSpeed;
    _speedBeforeLongPress = _playbackSpeed;
    _autoHideTimer?.cancel();
    unawaited(HapticFeedback.selectionClick());
    setState(() => _longPressBoosting = true);
    unawaited(controller.setPlaybackSpeed(boost));
  }

  void _endLongPressBoost() {
    if (!_longPressBoosting) return;
    final restore = _speedBeforeLongPress ?? _playbackSpeed;
    _speedBeforeLongPress = null;
    setState(() => _longPressBoosting = false);
    final controller = _controller;
    if (controller != null && controller.value.isInitialized) {
      unawaited(controller.setPlaybackSpeed(restore));
    }
    _scheduleAutoHide();
  }

  void _handleDoubleTap(double localX, double width) {
    final controller = _controller;
    if (controller == null ||
        !controller.value.isInitialized ||
        controller.value.hasError ||
        width <= 0) {
      return;
    }
    final ratio = localX / width;
    if (ratio < 0.33) {
      unawaited(_seekBy(const Duration(seconds: -10)));
    } else if (ratio > 0.67) {
      unawaited(_seekBy(const Duration(seconds: 10)));
    } else {
      unawaited(_togglePlayPause());
    }
  }

  void _cycleFitMode() {
    final nextIdx = (_fitMode.index + 1) % _VideoFitMode.values.length;
    setState(() => _fitMode = _VideoFitMode.values[nextIdx]);
    _showTransientGestureHint('画面：${_fitMode.label}');
    _scheduleAutoHide();
  }

  Future<void> _openSpeedPicker() async {
    _autoHideTimer?.cancel();
    final anchorContext = _speedButtonKey.currentContext;
    final anchorObject = anchorContext?.findRenderObject();
    if (anchorObject is! RenderBox || !anchorObject.hasSize) {
      _scheduleAutoHide();
      return;
    }

    final navigator = Navigator.of(context, rootNavigator: true);
    final overlayObject = navigator.context.findRenderObject();
    final ancestor = overlayObject is RenderBox ? overlayObject : null;
    final anchorRect =
        anchorObject.localToGlobal(Offset.zero, ancestor: ancestor) &
        anchorObject.size;
    final accent = context.tokens.accent;
    final reduceMotion = AppMotion.reduced(context);

    final chosen = await showGeneralDialog<double>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭倍速选择',
      barrierColor: Colors.transparent,
      transitionDuration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 140),
      pageBuilder: (dialogCtx, animation, _) {
        final mediaSize = MediaQuery.sizeOf(dialogCtx);
        final safe = MediaQuery.paddingOf(dialogCtx);
        const menuWidth = 92.0;
        const maxMenuHeight = 184.0;
        const gap = 8.0;
        const margin = 8.0;

        final left = (anchorRect.center.dx - menuWidth / 2).clamp(
          safe.left + margin,
          mediaSize.width - safe.right - margin - menuWidth,
        );
        final spaceAbove = anchorRect.top - safe.top - margin - gap;
        final openAbove = spaceAbove >= 108.0;
        final effectiveMaxHeight = (openAbove
                ? spaceAbove
                : (mediaSize.height - safe.bottom - margin - anchorRect.bottom - gap))
            .clamp(92.0, maxMenuHeight);
        final top = openAbove
            ? (anchorRect.top - gap - effectiveMaxHeight).clamp(
                safe.top + margin,
                mediaSize.height - safe.bottom - margin - effectiveMaxHeight,
              )
            : (anchorRect.bottom + gap).clamp(
                safe.top + margin,
                mediaSize.height - safe.bottom - margin - effectiveMaxHeight,
              );

        return Stack(
          children: <Widget>[
            Positioned(
              left: left,
              top: top,
              width: menuWidth,
              child: ScaleTransition(
                alignment: openAbove
                    ? Alignment.bottomCenter
                    : Alignment.topCenter,
                scale: CurvedAnimation(
                  parent: animation,
                  curve: Curves.easeOutCubic,
                ).drive(Tween<double>(begin: 0.92, end: 1.0)),
                child: Material(
                  color: const Color(0xEB181A1F),
                  clipBehavior: Clip.antiAlias,
                  elevation: 10,
                  shadowColor: Colors.black54,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(
                      color: Colors.white.withValues(alpha: 0.14),
                      width: 0.8,
                    ),
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: effectiveMaxHeight),
                    child: ListView.builder(
                      key: const ValueKey('video-speed-menu-list'),
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      itemCount: _speeds.length,
                      itemBuilder: (_, index) {
                        final s = _speeds[index];
                        final selected = (_playbackSpeed - s).abs() < 0.01;
                        return InkWell(
                          onTap: () => Navigator.of(dialogCtx).pop(s),
                          child: Container(
                            height: 36,
                            alignment: Alignment.center,
                            color: selected
                                ? accent.withValues(alpha: 0.22)
                                : Colors.transparent,
                            child: Text(
                              '${s}x',
                              style: TextStyle(
                                color: selected ? accent : Colors.white,
                                fontSize: 13,
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                fontFeatures: const <FontFeature>[
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
    if (chosen != null && mounted) {
      await _setSpeed(chosen);
    }
    _scheduleAutoHide();
  }

  Future<void> _openEpisodePicker() async {
    if (widget.chapters.isEmpty) return;
    _autoHideTimer?.cancel();
    if (_fullscreen) {
      setState(() => _episodeDrawerOpen = true);
      return;
    }
    await showFloatingSheet<void>(
      context: context,
      title: '快速选集',
      builder: (sheetCtx) => SizedBox(
        height: (MediaQuery.sizeOf(sheetCtx).height * 0.52).clamp(280.0, 480.0),
        child: Column(
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: MinimalPill(
                    label: '上一集',
                    icon: Icons.skip_previous_rounded,
                    onTap: _hasPrev
                        ? () {
                            Navigator.of(sheetCtx).pop();
                            unawaited(
                              _loadEpisode(_chapterIndex - 1, autoPlay: true),
                            );
                          }
                        : null,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: MinimalPill(
                    label: '下一集',
                    icon: Icons.skip_next_rounded,
                    selected: true,
                    onTap: _hasNext
                        ? () {
                            Navigator.of(sheetCtx).pop();
                            unawaited(
                              _loadEpisode(_chapterIndex + 1, autoPlay: true),
                            );
                          }
                        : null,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Expanded(
              child: VideoEpisodeDirectory(
                chapters: widget.chapters,
                currentIndex: _chapterIndex,
                compact: true,
                onSelect: (index) {
                  Navigator.of(sheetCtx).pop();
                  unawaited(_loadEpisode(index, autoPlay: true));
                },
              ),
            ),
          ],
        ),
      ),
    );
    _scheduleAutoHide();
  }

  Future<void> _toggleFullscreen() async {
    final next = !_fullscreen;
    setState(() {
      _fullscreen = next;
      _episodeDrawerOpen = false;
    });
    try {
      if (next) {
        await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      } else {
        await SystemChrome.setPreferredOrientations(const <DeviceOrientation>[]);
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      }
    } catch (_) {
      // Orientation APIs may throw in unit tests.
    }
    _scheduleAutoHide();
  }

  String _formatDuration(Duration d) {
    final total = d.inSeconds;
    final hours = total ~/ 3600;
    final mins = ((total % 3600) ~/ 60).toString().padLeft(2, '0');
    final secs = (total % 60).toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$mins:$secs' : '$mins:$secs';
  }

  String _speedBadgeText(double speed) {
    if (speed == speed.roundToDouble()) {
      return '${speed.toInt()}.0x';
    }
    return '${speed}x';
  }

  Widget _buildViewport() {
    final controller = _controller;
    final initialized = controller != null && controller.value.isInitialized;
    final position = initialized ? controller.value.position : Duration.zero;
    final duration = initialized ? controller.value.duration : Duration.zero;
    final maxMs = duration.inMilliseconds > 0
        ? duration.inMilliseconds.toDouble()
        : 1.0;
    final curMs = _isSeeking
        ? _seekDraftMs.clamp(0.0, maxMs)
        : position.inMilliseconds.clamp(0, maxMs.toInt()).toDouble();
    final displayedPosition = _isSeeking
        ? Duration(milliseconds: curMs.round())
        : position;
    final isBuffering =
        initialized &&
        controller.value.isBuffering &&
        controller.value.isPlaying &&
        !controller.value.hasError;
    final boostSpeed = _playbackSpeed >= _longPressBoostSpeed
        ? 3.0
        : _longPressBoostSpeed;
    final episodeTitle = widget.chapters.isEmpty
        ? widget.book.title
        : widget.chapters[_chapterIndex].title;

    return ColoredBox(
      color: Colors.black,
      child: LayoutBuilder(
        builder: (context, constraints) {
          return Stack(
            alignment: Alignment.center,
            children: <Widget>[
              if (initialized && !controller.value.hasError)
                Positioned.fill(
                  child: ClipRect(
                    child: FittedBox(
                      fit: _fitMode.boxFit,
                      child: SizedBox(
                        width: controller.value.size.width > 0
                            ? controller.value.size.width
                            : 1280,
                        height: controller.value.size.height > 0
                            ? controller.value.size.height
                            : 720,
                        child: VideoPlayer(controller),
                      ),
                    ),
                  ),
                ),
              // Keep tap / double-tap / long-press strictly behind interactive
              // buttons and sliders so controls never wait on the double-tap arena.
              Positioned.fill(
                child: GestureDetector(
                  key: const ValueKey('video-player-gesture-surface'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    if (_episodeDrawerOpen) {
                      setState(() => _episodeDrawerOpen = false);
                      _scheduleAutoHide();
                      return;
                    }
                    setState(() => _showControls = !_showControls);
                    _scheduleAutoHide();
                  },
                  onDoubleTapDown: (details) => _handleDoubleTap(
                    details.localPosition.dx,
                    constraints.maxWidth,
                  ),
                  onDoubleTap: () {},
                  onLongPressStart: (_) => _startLongPressBoost(),
                  onLongPressEnd: (_) => _endLongPressBoost(),
                  onLongPressCancel: _endLongPressBoost,
                  child: const SizedBox.expand(),
                ),
              ),
              if (_showControls && !_episodeDrawerOpen)
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: <Color>[
                            Colors.black.withValues(alpha: 0.58),
                            Colors.transparent,
                            Colors.transparent,
                            Colors.black.withValues(alpha: 0.72),
                          ],
                          stops: const <double>[0.0, 0.28, 0.62, 1.0],
                        ),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: <Widget>[
                          // Top bar
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 4,
                            ),
                            child: Row(
                              children: <Widget>[
                                IconButton(
                                  tooltip: '返回',
                                  onPressed: () {
                                    if (_fullscreen) {
                                      unawaited(_toggleFullscreen());
                                    } else {
                                      Navigator.of(context).maybePop();
                                    }
                                  },
                                  icon: const Icon(
                                    Icons.arrow_back_rounded,
                                    color: Colors.white,
                                  ),
                                ),
                                Expanded(
                                  child: GestureDetector(
                                    onTap: widget.chapters.isNotEmpty
                                        ? () => unawaited(_openEpisodePicker())
                                        : null,
                                    child: Text(
                                      '${widget.book.title} - $episodeTitle',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                                if (_fullscreen)
                                  TextButton(
                                    onPressed: _cycleFitMode,
                                    style: TextButton.styleFrom(
                                      foregroundColor: Colors.white,
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                      ),
                                    ),
                                    child: Text(
                                      _fitMode.label,
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          // Center transport controls
                          if (initialized && !controller.value.hasError)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                if (widget.chapters.length > 1)
                                  IconButton(
                                    tooltip: '上一集',
                                    onPressed: _hasPrev
                                        ? () => unawaited(
                                            _loadEpisode(
                                              _chapterIndex - 1,
                                              autoPlay: true,
                                            ),
                                          )
                                        : null,
                                    icon: Icon(
                                      Icons.skip_previous_rounded,
                                      color: _hasPrev
                                          ? Colors.white
                                          : Colors.white38,
                                      size: 30,
                                    ),
                                  ),
                                const SizedBox(width: 10),
                                IconButton(
                                  tooltip: controller.value.isPlaying
                                      ? '暂停'
                                      : '播放',
                                  onPressed: () =>
                                      unawaited(_togglePlayPause()),
                                  icon: Icon(
                                    controller.value.isPlaying
                                        ? Icons.pause_circle_filled_rounded
                                        : Icons.play_circle_filled_rounded,
                                    color: Colors.white,
                                    size: 50,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                if (widget.chapters.length > 1)
                                  IconButton(
                                    tooltip: '下一集',
                                    onPressed: _hasNext
                                        ? () => unawaited(
                                            _loadEpisode(
                                              _chapterIndex + 1,
                                              autoPlay: true,
                                            ),
                                          )
                                        : null,
                                    icon: Icon(
                                      Icons.skip_next_rounded,
                                      color: _hasNext
                                          ? Colors.white
                                          : Colors.white38,
                                      size: 30,
                                    ),
                                  ),
                              ],
                            ),
                          // Bottom bar
                          Padding(
                            padding: const EdgeInsets.fromLTRB(12, 0, 8, 6),
                            child: Row(
                              children: <Widget>[
                                Text(
                                  _formatDuration(displayedPosition),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontFeatures: <FontFeature>[
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                                Expanded(
                                  child: SliderTheme(
                                    data: SliderTheme.of(context).copyWith(
                                      thumbShape: const RoundSliderThumbShape(
                                        enabledThumbRadius: 5.5,
                                      ),
                                      overlayShape:
                                          const RoundSliderOverlayShape(
                                            overlayRadius: 12,
                                          ),
                                      trackHeight: 2.5,
                                    ),
                                    child: Slider(
                                      value: curMs,
                                      min: 0,
                                      max: maxMs,
                                      activeColor: context.tokens.accent,
                                      inactiveColor: Colors.white30,
                                      onChangeStart:
                                          initialized &&
                                              duration.inMilliseconds > 0
                                          ? (v) {
                                              _autoHideTimer?.cancel();
                                              setState(() {
                                                _isSeeking = true;
                                                _seekDraftMs = v;
                                              });
                                            }
                                          : null,
                                      onChanged:
                                          initialized &&
                                              duration.inMilliseconds > 0
                                          ? (v) =>
                                                setState(() => _seekDraftMs = v)
                                          : null,
                                      onChangeEnd:
                                          initialized &&
                                              duration.inMilliseconds > 0
                                          ? (v) {
                                              setState(
                                                () => _isSeeking = false,
                                              );
                                              unawaited(
                                                controller.seekTo(
                                                  Duration(
                                                    milliseconds: v.round(),
                                                  ),
                                                ),
                                              );
                                              _scheduleAutoHide();
                                            }
                                          : null,
                                    ),
                                  ),
                                ),
                                Text(
                                  _formatDuration(duration),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontFeatures: <FontFeature>[
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                if (widget.chapters.isNotEmpty) ...<Widget>[
                                  _OverlayPillButton(
                                    key: const ValueKey('video-open-episodes'),
                                    label: '选集',
                                    onTap: () => unawaited(_openEpisodePicker()),
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                Container(
                                  key: _speedButtonKey,
                                  child: _OverlayPillButton(
                                    key: const ValueKey('video-speed-button'),
                                    label: _speedBadgeText(_playbackSpeed),
                                    onTap: () => unawaited(_openSpeedPicker()),
                                  ),
                                ),
                                IconButton(
                                  tooltip: _fullscreen ? '退出全屏' : '全屏播放',
                                  onPressed: () =>
                                      unawaited(_toggleFullscreen()),
                                  icon: Icon(
                                    _fullscreen
                                        ? Icons.fullscreen_exit_rounded
                                        : Icons.fullscreen_rounded,
                                    color: Colors.white,
                                    size: 20,
                                  ),
                                  visualDensity: VisualDensity.compact,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                // Long-press boost badge
                if (_longPressBoosting)
                  Positioned(
                    top: 16,
                    child: IgnorePointer(
                      child: Container(
                        key: const ValueKey('video-longpress-speed-badge'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: Colors.white24,
                            width: 0.8,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              Icons.fast_forward_rounded,
                              size: 16,
                              color: context.tokens.accent,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '${_speedBadgeText(boostSpeed)} 倍速播放中',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                // Seek preview / double-tap / fit mode transient badge
                if (!_longPressBoosting && (_isSeeking || _gestureHint != null))
                  Positioned(
                    top: 16,
                    child: IgnorePointer(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.68),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          _isSeeking
                              ? '${_formatDuration(displayedPosition)} / ${_formatDuration(duration)}'
                              : _gestureHint!,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            fontFeatures: <FontFeature>[
                              FontFeature.tabularFigures(),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                if (isBuffering)
                  const Positioned.fill(
                    child: IgnorePointer(
                      child: CenteredLoading(
                        color: Colors.white,
                        semanticLabel: '正在缓冲视频',
                      ),
                    ),
                  ),
                if ((!initialized || controller.value.hasError) &&
                    _loadingStream)
                  const Positioned.fill(
                    child: IgnorePointer(
                      child: CenteredLoading(
                        color: Colors.white,
                        semanticLabel: '正在加载视频',
                      ),
                    ),
                  )
                else if (!initialized || controller.value.hasError)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 40,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        const Icon(
                          Icons.play_circle_outline_rounded,
                          size: 40,
                          color: Colors.white54,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          _errorMessage ??
                              (widget.chapters.isEmpty
                                  ? '暂无视频剧集'
                                  : '点击播放或选择下方剧集'),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12.5,
                          ),
                        ),
                        if (_errorMessage != null && widget.chapters.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 10),
                            child: MinimalPill(
                              label: _pendingChallenge != null &&
                                      widget.onVerifyChallenge != null
                                  ? '去验证'
                                  : '重试加载',
                              selected: true,
                              onTap: () => unawaited(_verifyAndRetry()),
                            ),
                          ),
                      ],
                    ),
                  ),
                // Fullscreen side episode drawer (no Opacity wrapping blur)
                if (_fullscreen && _episodeDrawerOpen)
                  Positioned(
                    top: 0,
                    right: 0,
                    bottom: 0,
                    width: (constraints.maxWidth * 0.42).clamp(260.0, 380.0),
                    child: GestureDetector(
                      onTap: () {},
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: const Color(0xEC14161B),
                          border: Border(
                            left: BorderSide(
                              color: Colors.white.withValues(alpha: 0.14),
                            ),
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                          child: Column(
                            children: <Widget>[
                              Row(
                                children: <Widget>[
                                  const Expanded(
                                    child: Text(
                                      '快速选集',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () {
                                      setState(() => _episodeDrawerOpen = false);
                                      _scheduleAutoHide();
                                    },
                                    icon: const Icon(
                                      Icons.close_rounded,
                                      color: Colors.white70,
                                      size: 20,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Expanded(
                                child: VideoEpisodeDirectory(
                                  chapters: widget.chapters,
                                  currentIndex: _chapterIndex,
                                  darkSurface: true,
                                  compact: true,
                                  onSelect: (index) {
                                    setState(() => _episodeDrawerOpen = false);
                                    unawaited(
                                      _loadEpisode(index, autoPlay: true),
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildDetailPanel(BuildContext context) {
    return FloatingCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        children: <Widget>[
          CapsuleMaterialTabBar(
            controller: _tabController,
            labels: const <String>['简介', '目录', '信息'],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: <Widget>[
                _buildIntroTab(context),
                _buildTocTab(context),
                _buildInfoTab(context),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;

    if (_fullscreen) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && _fullscreen) {
            if (_episodeDrawerOpen) {
              setState(() => _episodeDrawerOpen = false);
              _scheduleAutoHide();
            } else {
              unawaited(_toggleFullscreen());
            }
          }
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          body: SafeArea(child: SizedBox.expand(child: _buildViewport())),
        ),
      );
    }

    return Scaffold(
      backgroundColor: tokens.canvasBg,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= 840;
          if (isWide) {
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Expanded(
                      flex: 13,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(18),
                        child: _buildViewport(),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      flex: 7,
                      child: _buildDetailPanel(context),
                    ),
                  ],
                ),
              ),
            );
          }

          return Column(
            children: <Widget>[
              SafeArea(
                bottom: false,
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: _buildViewport(),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: _buildDetailPanel(context),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildIntroTab(BuildContext context) {
    final tags = widget.book.kind
        .split(RegExp(r'[,，|/\s]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .take(5)
        .toList(growable: false);
    return ListView(
      padding: const EdgeInsets.only(top: 6),
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            MinimalBookCover(
              title: widget.book.title,
              author: widget.book.author,
              mediaLabel: '视频',
              coverUrl: widget.book.effectiveCoverUrl,
              width: 72,
              height: 98,
              compact: true,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    widget.book.title,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '作者/演职: ${widget.book.author}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '书源: ${widget.book.originName}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (widget.onToggleShelf != null) ...<Widget>[
                    const SizedBox(height: 10),
                    MinimalPill(
                      label: widget.inBookshelf ? '已在书架' : '加入书架',
                      selected: widget.inBookshelf,
                      onTap: widget.onToggleShelf,
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
        if (tags.isNotEmpty) ...<Widget>[
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: tags
                .map((tag) => MinimalPill(label: tag))
                .toList(growable: false),
          ),
        ],
        const SizedBox(height: 14),
        Text(
          widget.book.intro.trim().isEmpty
              ? '暂无视频简介说明。'
              : widget.book.intro.trim(),
          style: Theme.of(context).textTheme.bodyMedium,
        ),
      ],
    );
  }

  Widget _buildTocTab(BuildContext context) {
    return VideoEpisodeDirectory(
      chapters: widget.chapters,
      currentIndex: _chapterIndex,
      onSelect: (index) => unawaited(_loadEpisode(index, autoPlay: true)),
    );
  }

  Widget _buildInfoTab(BuildContext context) {
    final controller = _controller;
    final initialized = controller != null && controller.value.isInitialized;
    final size = initialized ? controller.value.size : Size.zero;
    return ListView(
      padding: const EdgeInsets.only(top: 6),
      children: <Widget>[
        MinimalSettingRow(
          title: '播放源',
          subtitle: widget.book.originName,
        ),
        const HairlineDivider(),
        MinimalSettingRow(
          title: '当前播放地址',
          subtitle: _streamUrl ?? '未加载流地址',
          trailing: _streamUrl == null
              ? null
              : IconButton(
                  tooltip: '复制地址',
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: _streamUrl!));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        behavior: SnackBarBehavior.floating,
                        content: Text('已复制播放地址'),
                      ),
                    );
                  },
                  icon: const Icon(Icons.copy_rounded, size: 18),
                ),
        ),
        const HairlineDivider(),
        MinimalSettingRow(
          title: '分辨率与时长',
          subtitle: initialized
              ? '${size.width.toInt()} x ${size.height.toInt()} - ${_formatDuration(controller.value.duration)}'
              : '尚未初始化解码流',
        ),
        const HairlineDivider(),
        MinimalSettingRow(
          title: '画面比例',
          subtitle: '当前：${_fitMode.label}（点击切换）',
          trailing: MinimalPill(
            label: _fitMode.label,
            onTap: _cycleFitMode,
          ),
        ),
        if (widget.chapters.isNotEmpty) ...<Widget>[
          const HairlineDivider(),
          MinimalSettingRow(
            title: '刷新本集地址',
            subtitle: '链接过期或卡顿时重新解析流地址',
            trailing: MinimalPill(
              label: '刷新',
              icon: Icons.refresh_rounded,
              onTap: () => unawaited(
                _loadEpisode(
                  _chapterIndex,
                  autoPlay: true,
                  notifyChapterChange: false,
                  forceRefresh: true,
                ),
              ),
            ),
          ),
        ],
        const HairlineDivider(),
        const MinimalSettingRow(
          title: '快捷手势',
          subtitle: '长按视频 2.0x 倍速 · 双击左右快退/快进 10 秒 · 双击中间播放/暂停',
        ),
      ],
    );
  }
}

class _OverlayPillButton extends StatelessWidget {
  const _OverlayPillButton({
    super.key,
    required this.label,
    required this.onTap,
  });

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
        decoration: BoxDecoration(
          color: Colors.white24,
          borderRadius: BorderRadius.circular(99),
        ),
        child: Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
