import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:core_domain/core_domain.dart';
import 'package:design_system/design_system.dart';
import 'package:feature_tts/src/audio_playback_controller.dart';
import 'package:material_ui/material_ui.dart';

class AudioPlayScreen extends StatefulWidget {
  const AudioPlayScreen({
    super.key,
    required this.book,
    this.chapters = const <BookChapter>[],
    this.initialChapterIndex = 0,
    this.loadAudioUrl,
    this.onRefreshEpisode,
    this.requestHeaders = const <String, String>{},
    this.onChapterChanged,
    this.onOpenBookInfo,
    this.onVerifyChallenge,
    this.autoPlay = true,
    this.controller,
  });

  final Book book;
  final List<BookChapter> chapters;
  final int initialChapterIndex;
  final AudioUrlLoader? loadAudioUrl;
  final AudioUrlLoader? onRefreshEpisode;
  final Map<String, String> requestHeaders;
  final ValueChanged<int>? onChapterChanged;
  final VoidCallback? onOpenBookInfo;
  final AudioChallengeVerifier? onVerifyChallenge;
  final bool autoPlay;
  final AudioPlaybackController? controller;

  @override
  State<AudioPlayScreen> createState() => _AudioPlayScreenState();
}

class _AudioPlayScreenState extends State<AudioPlayScreen>
    with TickerProviderStateMixin {
  late final AudioPlaybackController _controller;
  late final AnimationController _vinylController;
  late final AnimationController _pulseController;
  final GlobalKey _speedButtonKey = GlobalKey();
  final GlobalKey _sleepButtonKey = GlobalKey();

  double _seekDraftMs = 0.0;
  bool _reduceMotion = false;

  @override
  void initState() {
    super.initState();
    _controller = widget.controller ?? AudioPlaybackController.instance;
    _vinylController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 18),
    );
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    );
    _controller.addListener(_onControllerChanged);
    _controller.enterFullScreen();
    unawaited(
      _controller.attachSession(
        book: widget.book,
        chapters: widget.chapters,
        initialChapterIndex: widget.initialChapterIndex,
        autoPlay: widget.autoPlay,
        loadAudioUrl: widget.loadAudioUrl,
        onRefreshEpisode: widget.onRefreshEpisode,
        requestHeaders: widget.requestHeaders,
        onChapterChanged: widget.onChapterChanged,
        onVerifyChallenge: widget.onVerifyChallenge,
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _syncAmbientAnimations();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    _syncAmbientAnimations();
    setState(() {});
  }

  void _syncAmbientAnimations() {
    if (_controller.isPlaying && !_reduceMotion) {
      if (!_vinylController.isAnimating) {
        unawaited(_vinylController.repeat());
      }
      if (!_pulseController.isAnimating) {
        unawaited(_pulseController.repeat(reverse: true));
      }
    } else {
      if (_vinylController.isAnimating) {
        _vinylController.stop();
      }
      if (_pulseController.isAnimating) {
        _pulseController.stop();
      }
    }
  }

  Future<T?> _showAnchoredMenu<T>({
    required GlobalKey anchorKey,
    required double menuWidth,
    required double maxMenuHeight,
    required Key listKey,
    required int itemCount,
    required Widget Function(BuildContext dialogCtx, int index) itemBuilder,
  }) async {
    final anchorBox =
        anchorKey.currentContext?.findRenderObject() as RenderBox?;
    if (anchorBox == null || !anchorBox.hasSize) return null;
    final anchorTopLeft = anchorBox.localToGlobal(Offset.zero);
    final anchorRect = anchorTopLeft & anchorBox.size;
    final tokens = context.tokens;
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;

    return showGeneralDialog<T>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭菜单',
      barrierColor: Colors.transparent,
      transitionDuration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 140),
      pageBuilder: (dialogCtx, animation, _) {
        final mediaSize = MediaQuery.sizeOf(dialogCtx);
        final safe = MediaQuery.paddingOf(dialogCtx);
        const gap = 8.0;
        const margin = 10.0;
        final left = (anchorRect.center.dx - menuWidth / 2).clamp(
          safe.left + margin,
          mediaSize.width - safe.right - margin - menuWidth,
        );
        final spaceAbove = anchorRect.top - safe.top - margin - gap;
        final effectiveMax = spaceAbove.clamp(96.0, maxMenuHeight);
        final bottom = mediaSize.height - anchorRect.top + gap;

        return Stack(
          children: <Widget>[
            Positioned(
              left: left,
              bottom: bottom,
              width: menuWidth,
              child: ScaleTransition(
                alignment: Alignment.bottomCenter,
                scale: CurvedAnimation(
                  parent: animation,
                  curve: Curves.easeOutCubic,
                ).drive(Tween<double>(begin: 0.92, end: 1.0)),
                child: Material(
                  color: tokens.cardSurface,
                  clipBehavior: Clip.antiAlias,
                  elevation: 10,
                  shadowColor: Colors.black26,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(
                      color: tokens.hairlineBorder,
                      width: tokens.hairlineWidth,
                    ),
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: effectiveMax),
                    child: ListView.builder(
                      key: listKey,
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      itemCount: itemCount,
                      itemBuilder: itemBuilder,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _openSpeedMenu() async {
    final tokens = context.tokens;
    const speeds = AudioPlaybackController.speeds;
    final chosen = await _showAnchoredMenu<double>(
      anchorKey: _speedButtonKey,
      menuWidth: 92,
      maxMenuHeight: 192,
      listKey: const ValueKey('audio-speed-menu-list'),
      itemCount: speeds.length,
      itemBuilder: (dialogCtx, index) {
        final s = speeds[index];
        final selected = (_controller.speed - s).abs() < 0.01;
        return InkWell(
          onTap: () => Navigator.of(dialogCtx).pop(s),
          child: Container(
            height: 36,
            alignment: Alignment.center,
            color: selected ? tokens.accentSoft : Colors.transparent,
            child: Text(
              '${s}x',
              style: TextStyle(
                color: selected ? tokens.accent : tokens.inkPrimary,
                fontSize: 13,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                fontFeatures: const <FontFeature>[
                  FontFeature.tabularFigures(),
                ],
              ),
            ),
          ),
        );
      },
    );
    if (chosen != null && mounted) {
      await _controller.setSpeed(chosen);
    }
  }

  Future<void> _openSleepMenu() async {
    final tokens = context.tokens;
    const options = AudioPlaybackController.sleepOptions;
    final total = options.length + 1;
    final chosen = await _showAnchoredMenu<int>(
      anchorKey: _sleepButtonKey,
      menuWidth: 112,
      maxMenuHeight: 224,
      listKey: const ValueKey('audio-sleep-menu-list'),
      itemCount: total,
      itemBuilder: (dialogCtx, index) {
        final isAfterEpisode = index == options.length;
        final mins = isAfterEpisode ? -1 : options[index];
        final selected = isAfterEpisode
            ? _controller.sleepAfterEpisode
            : (!_controller.sleepAfterEpisode &&
                  _controller.sleepMinutes == mins);
        final label = isAfterEpisode
            ? '播完本集'
            : (mins == 0 ? '关闭定时' : '$mins 分钟');
        return InkWell(
          onTap: () => Navigator.of(dialogCtx).pop(mins),
          child: Container(
            height: 36,
            alignment: Alignment.center,
            color: selected ? tokens.accentSoft : Colors.transparent,
            child: Text(
              label,
              style: TextStyle(
                color: selected ? tokens.accent : tokens.inkPrimary,
                fontSize: 13,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
        );
      },
    );
    if (chosen == null || !mounted) return;
    if (chosen == -1) {
      _controller.applySleepSelection(afterEpisode: true);
    } else {
      _controller.applySleepSelection(minutes: chosen);
    }
  }

  String get _sleepShortLabel {
    if (_controller.sleepAfterEpisode) return '播完本集';
    final deadline = _controller.sleepDeadline;
    if (deadline == null) return '定时';
    final remaining = deadline.difference(DateTime.now());
    if (remaining.isNegative) return '定时';
    final mins = math.max(1, (remaining.inSeconds / 60).ceil());
    return '$mins分';
  }

  void _openTocSheet() {
    final chapters = _controller.chapters.isNotEmpty
        ? _controller.chapters
        : widget.chapters;
    final current = chapters.isEmpty
        ? null
        : chapters[_controller.chapterIndex.clamp(0, chapters.length - 1)].index;
    unawaited(
      showChapterTocSheet(
        context: context,
        chapters: chapters,
        currentChapterIndex: current,
        tocLabel: '曲目',
        unitLabel: '集',
        showAnnotations: false,
        emptyMessage: '暂无有声曲目',
        onSelectChapter: (chapter) {
          final idx = chapters.indexOf(chapter);
          if (idx >= 0) {
            unawaited(_controller.loadAndPlayChapter(idx, autoPlay: true));
          }
        },
      ),
    );
  }

  void _minimizeToMiniPlayer() {
    unawaited(Navigator.of(context).maybePop());
  }

  String _formatDuration(Duration d) {
    final totalSeconds = math.max(0, d.inSeconds);
    final hours = totalSeconds ~/ 3600;
    final minutes = ((totalSeconds % 3600) ~/ 60).toString().padLeft(2, '0');
    final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    if (hours > 0) {
      return '$hours:$minutes:$seconds';
    }
    return '$minutes:$seconds';
  }

  @override
  void dispose() {
    _controller.removeListener(_onControllerChanged);
    _controller.exitFullScreen();
    _vinylController.dispose();
    _pulseController.dispose();
    super.dispose();
  }

  Widget _buildAmbientBackground(BuildContext context) {
    final tokens = context.tokens;
    final hasCover = (widget.book.effectiveCoverUrl?.trim() ?? '').isNotEmpty;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Positioned.fill(
      child: IgnorePointer(
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0, -0.38),
                  radius: 1.05,
                  colors: <Color>[
                    tokens.accent.withValues(alpha: isDark ? 0.28 : 0.16),
                    tokens.canvasBg,
                  ],
                ),
              ),
            ),
            if (hasCover)
              ImageFiltered(
                imageFilter: ImageFilter.blur(sigmaX: 48, sigmaY: 48),
                child: Transform.scale(
                  scale: 1.18,
                  child: MinimalBookCover(
                    title: widget.book.title,
                    author: widget.book.author,
                    mediaLabel: '',
                    coverUrl: widget.book.effectiveCoverUrl,
                    showMediaBadge: false,
                    showEditorialText: false,
                    borderRadius: 0,
                  ),
                ),
              ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: hasCover
                      ? <Color>[
                          tokens.canvasBg.withValues(
                            alpha: isDark ? 0.62 : 0.72,
                          ),
                          tokens.canvasBg.withValues(
                            alpha: isDark ? 0.78 : 0.84,
                          ),
                          tokens.canvasBg.withValues(
                            alpha: isDark ? 0.94 : 0.96,
                          ),
                        ]
                      : <Color>[
                          Colors.transparent,
                          tokens.canvasBg.withValues(alpha: 0.45),
                          tokens.canvasBg,
                        ],
                  stops: const <double>[0.0, 0.52, 1.0],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeroArtwork(BuildContext context, double coverSize) {
    final tokens = context.tokens;
    final vinylSize = coverSize * 0.88;
    return SizedBox(
      width: coverSize + vinylSize * 0.34,
      height: coverSize + 24,
      child: AnimatedBuilder(
        animation: _pulseController,
        builder: (context, child) {
          final glowScale = 1.0 + _pulseController.value * 0.08;
          final glowAlpha = _controller.isPlaying
              ? 0.18 + _pulseController.value * 0.14
              : 0.08;
          return Stack(
            alignment: Alignment.center,
            children: <Widget>[
              Transform.scale(
                scale: glowScale,
                child: Container(
                  width: coverSize * 0.96,
                  height: coverSize * 0.96,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: tokens.accent.withValues(alpha: glowAlpha),
                        blurRadius: 48,
                        spreadRadius: 10,
                      ),
                    ],
                  ),
                ),
              ),
              child!,
            ],
          );
        },
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            Transform.translate(
              offset: Offset(coverSize * 0.24, 0),
              child: RotationTransition(
                turns: _vinylController,
                child: Container(
                  width: vinylSize,
                  height: vinylSize,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: const SweepGradient(
                      colors: <Color>[
                        Color(0xFF141519),
                        Color(0xFF2B2D35),
                        Color(0xFF111215),
                        Color(0xFF24262E),
                        Color(0xFF141519),
                      ],
                    ),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.12),
                      width: 1.2,
                    ),
                    boxShadow: const <BoxShadow>[
                      BoxShadow(
                        color: Colors.black38,
                        blurRadius: 18,
                        offset: Offset(6, 10),
                      ),
                    ],
                  ),
                  child: Center(
                    child: Container(
                      width: vinylSize * 0.34,
                      height: vinylSize * 0.34,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: tokens.accent.withValues(alpha: 0.85),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.35),
                          width: 2,
                        ),
                      ),
                      child: Center(
                        child: Container(
                          width: vinylSize * 0.08,
                          height: vinylSize * 0.08,
                          decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            color: Color(0xFF141519),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Transform.translate(
              offset: Offset(-coverSize * 0.1, 0),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.28),
                      blurRadius: 26,
                      offset: const Offset(0, 14),
                    ),
                  ],
                ),
                child: MinimalBookCover(
                  title: widget.book.title,
                  author: widget.book.author,
                  mediaLabel: '有声',
                  coverUrl: widget.book.effectiveCoverUrl,
                  width: coverSize,
                  height: coverSize,
                  borderRadius: 18,
                  showMediaBadge: false,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildUtilityAction({
    required BuildContext context,
    Key? buttonKey,
    required IconData icon,
    required String label,
    bool active = false,
    VoidCallback? onTap,
  }) {
    final tokens = context.tokens;
    final color = active ? tokens.accent : tokens.inkSecondary;
    return Expanded(
      child: AppPressInkWell(
        key: buttonKey,
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(icon, size: 20, color: color),
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  color: color,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final chapters = _controller.chapters.isNotEmpty
        ? _controller.chapters
        : widget.chapters;
    final chapter = _controller.currentChapter;
    final duration = _controller.duration;
    final maxMs = duration.inMilliseconds > 0
        ? duration.inMilliseconds.toDouble()
        : 1.0;
    final currentMs = _controller.isSeeking
        ? _seekDraftMs.clamp(0.0, maxMs)
        : _controller.position.inMilliseconds.clamp(0, maxMs.toInt()).toDouble();
    final displayedPosition = _controller.isSeeking
        ? Duration(milliseconds: currentMs.round())
        : _controller.position;
    final errorMessage = _controller.errorMessage;

    return Scaffold(
      backgroundColor: tokens.canvasBg,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        title: chapters.isEmpty
            ? const Text('有声听书')
            : Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: tokens.cardSurface.withValues(alpha: 0.62),
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(
                    color: tokens.hairlineBorder,
                    width: tokens.hairlineWidth,
                  ),
                ),
                child: Text(
                  '${_controller.chapterIndex + 1} / ${chapters.length}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: tokens.inkPrimary,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ),
        actions: <Widget>[
          IconButton(
            key: const ValueKey('audio-minimize-button'),
            tooltip: '收起小窗',
            onPressed: _minimizeToMiniPlayer,
            icon: const Icon(Icons.picture_in_picture_alt_rounded),
          ),
          if (widget.onOpenBookInfo != null)
            IconButton(
              tooltip: '有声详情',
              onPressed: widget.onOpenBookInfo,
              icon: const Icon(Icons.info_outline_rounded),
            ),
        ],
      ),
      body: Stack(
        children: <Widget>[
          _buildAmbientBackground(context),
          SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final short = constraints.maxHeight < 600;
                final coverSize = math
                    .min(
                      constraints.maxWidth * 0.52,
                      short ? 156.0 : 212.0,
                    )
                    .clamp(132.0, 224.0);
                return SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(
                    22,
                    short ? 8 : 16,
                    22,
                    short ? 16 : 24,
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: math.max(
                        0,
                        constraints.maxHeight - (short ? 24 : 40),
                      ),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: <Widget>[
                        Column(
                          children: <Widget>[
                            SizedBox(height: short ? 8 : 20),
                            _buildHeroArtwork(context, coverSize),
                            SizedBox(height: short ? 16 : 28),
                            Text(
                              widget.book.title,
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.headlineSmall
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              widget.book.author.trim().isEmpty
                                  ? widget.book.originName
                                  : '${widget.book.author} · ${widget.book.originName}',
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(color: tokens.inkMuted),
                            ),
                            const SizedBox(height: 14),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                color: tokens.accentSoft.withValues(alpha: 0.72),
                                borderRadius: BorderRadius.circular(99),
                                border: Border.all(
                                  color: tokens.accent.withValues(alpha: 0.25),
                                  width: 0.8,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  if (_controller.loading)
                                    SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: tokens.accent,
                                      ),
                                    )
                                  else
                                    Icon(
                                      _controller.isPlaying
                                          ? Icons.graphic_eq_rounded
                                          : Icons.headphones_rounded,
                                      size: 15,
                                      color: tokens.accent,
                                    ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      chapter?.title ?? '暂无剧集',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.copyWith(
                                            color: tokens.accent,
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (errorMessage != null) ...<Widget>[
                              const SizedBox(height: 14),
                              FloatingCard(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                                child: Column(
                                  children: <Widget>[
                                    Text(
                                      errorMessage,
                                      textAlign: TextAlign.center,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(
                                            color: Theme.of(
                                              context,
                                            ).colorScheme.error,
                                          ),
                                    ),
                                    const SizedBox(height: 8),
                                    MinimalPill(
                                      label: _controller.canVerifyChallenge
                                          ? '去验证'
                                          : '重试加载',
                                      selected: true,
                                      onTap: () => unawaited(
                                        _controller.verifyAndRetry(),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                        Column(
                          children: <Widget>[
                            SizedBox(height: short ? 16 : 24),
                            SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 3.5,
                                activeTrackColor: tokens.accent,
                                inactiveTrackColor: tokens.hairlineBorder,
                                thumbColor: tokens.accent,
                                thumbShape: const RoundSliderThumbShape(
                                  enabledThumbRadius: 6.5,
                                ),
                                overlayShape: const RoundSliderOverlayShape(
                                  overlayRadius: 15,
                                ),
                              ),
                              child: Slider(
                                value: currentMs,
                                min: 0,
                                max: maxMs,
                                onChangeStart: duration.inMilliseconds > 0
                                    ? (v) {
                                        _seekDraftMs = v;
                                        _controller.setSeeking(true);
                                      }
                                    : null,
                                onChanged: duration.inMilliseconds > 0
                                    ? (v) => setState(() => _seekDraftMs = v)
                                    : null,
                                onChangeEnd: duration.inMilliseconds > 0
                                    ? (v) => unawaited(
                                        _controller.seekTo(
                                          Duration(milliseconds: v.round()),
                                        ),
                                      )
                                    : null,
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              child: Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: <Widget>[
                                  Text(
                                    _formatDuration(displayedPosition),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: tokens.inkMuted,
                                      fontFeatures: const <FontFeature>[
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                  Text(
                                    _formatDuration(duration),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: tokens.inkMuted,
                                      fontFeatures: const <FontFeature>[
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            SizedBox(height: short ? 10 : 18),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                              children: <Widget>[
                                IconButton(
                                  tooltip: '快退 10 秒',
                                  onPressed: duration > Duration.zero
                                      ? () => unawaited(
                                          _controller.seekBy(
                                            const Duration(seconds: -10),
                                          ),
                                        )
                                      : null,
                                  icon: Icon(
                                    Icons.replay_10_rounded,
                                    size: 26,
                                    color: duration > Duration.zero
                                        ? tokens.inkPrimary
                                        : tokens.inkMuted,
                                  ),
                                ),
                                IconButton(
                                  tooltip: '上一集',
                                  onPressed: _controller.hasPrev
                                      ? () =>
                                            unawaited(_controller.playPrevious())
                                      : null,
                                  icon: Icon(
                                    Icons.skip_previous_rounded,
                                    size: 32,
                                    color: _controller.hasPrev
                                        ? tokens.inkPrimary
                                        : tokens.inkMuted,
                                  ),
                                ),
                                Semantics(
                                  button: true,
                                  label: _controller.isPlaying ? '暂停' : '播放',
                                  child: Material(
                                    color: tokens.accent,
                                    shape: const CircleBorder(),
                                    elevation: 6,
                                    shadowColor: tokens.accent.withValues(
                                      alpha: 0.45,
                                    ),
                                    child: InkWell(
                                      customBorder: const CircleBorder(),
                                      onTap: () => unawaited(
                                        _controller.togglePlayPause(),
                                      ),
                                      child: SizedBox(
                                        width: 68,
                                        height: 68,
                                        child: Center(
                                          child: _controller.loading
                                              ? SizedBox(
                                                  width: 26,
                                                  height: 26,
                                                  child:
                                                      CircularProgressIndicator(
                                                        strokeWidth: 2.6,
                                                        color:
                                                            tokens.cardSurface,
                                                      ),
                                                )
                                              : Icon(
                                                  _controller.isPlaying
                                                      ? Icons.pause_rounded
                                                      : Icons
                                                            .play_arrow_rounded,
                                                  size: 36,
                                                  color: tokens.cardSurface,
                                                ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: '下一集',
                                  onPressed: _controller.hasNext
                                      ? () => unawaited(_controller.playNext())
                                      : null,
                                  icon: Icon(
                                    Icons.skip_next_rounded,
                                    size: 32,
                                    color: _controller.hasNext
                                        ? tokens.inkPrimary
                                        : tokens.inkMuted,
                                  ),
                                ),
                                IconButton(
                                  tooltip: '快进 10 秒',
                                  onPressed: duration > Duration.zero
                                      ? () => unawaited(
                                          _controller.seekBy(
                                            const Duration(seconds: 10),
                                          ),
                                        )
                                      : null,
                                  icon: Icon(
                                    Icons.forward_10_rounded,
                                    size: 26,
                                    color: duration > Duration.zero
                                        ? tokens.inkPrimary
                                        : tokens.inkMuted,
                                  ),
                                ),
                              ],
                            ),
                            SizedBox(height: short ? 14 : 24),
                            FloatingCard(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 4,
                              ),
                              borderRadius: 18,
                              backgroundColor: tokens.cardSurface.withValues(
                                alpha: 0.72,
                              ),
                              child: Row(
                                children: <Widget>[
                                  _buildUtilityAction(
                                    context: context,
                                    buttonKey: _speedButtonKey,
                                    icon: Icons.speed_rounded,
                                    label: '${_controller.speed}x',
                                    active:
                                        (_controller.speed - 1.0).abs() >= 0.01,
                                    onTap: () => unawaited(_openSpeedMenu()),
                                  ),
                                  _buildUtilityAction(
                                    context: context,
                                    buttonKey: _sleepButtonKey,
                                    icon: Icons.bedtime_outlined,
                                    label: _sleepShortLabel,
                                    active: _controller.hasSleepTimer,
                                    onTap: () => unawaited(_openSleepMenu()),
                                  ),
                                  _buildUtilityAction(
                                    context: context,
                                    icon: Icons.format_list_bulleted_rounded,
                                    label: '曲目(${chapters.length})',
                                    onTap: _openTocSheet,
                                  ),
                                  _buildUtilityAction(
                                    context: context,
                                    icon: Icons.refresh_rounded,
                                    label: '重解',
                                    onTap: _controller.loading
                                        ? null
                                        : () => unawaited(
                                            _controller.loadAndPlayChapter(
                                              _controller.chapterIndex,
                                              autoPlay: true,
                                              notifyChapterChange: false,
                                              forceRefresh: true,
                                            ),
                                          ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
