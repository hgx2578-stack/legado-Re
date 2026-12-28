import 'dart:async';

import 'package:core_domain/core_domain.dart';
import 'package:design_system/design_system.dart';
import 'package:feature_tts/src/audio_playback_controller.dart';
import 'package:material_ui/material_ui.dart';

/// Compact, edge-docked draggable in-app mini-player displayed above all routes
/// while [AudioPlaybackController] keeps playing audio.
///
/// Intentionally avoids `Tooltip` and `BackdropFilter` inside `Opacity` so it
/// mounts cleanly above `MaterialApp.router`'s `Overlay` and satisfies Impeller.
class FloatingAudioMiniPlayer extends StatefulWidget {
  const FloatingAudioMiniPlayer({
    super.key,
    required this.controller,
    required this.onRestore,
  });

  final AudioPlaybackController controller;
  final void Function(Book book, List<BookChapter> chapters) onRestore;

  @override
  State<FloatingAudioMiniPlayer> createState() =>
      _FloatingAudioMiniPlayerState();
}

class _FloatingAudioMiniPlayerState extends State<FloatingAudioMiniPlayer>
    with SingleTickerProviderStateMixin {
  static const double _width = 168.0;
  static const double _height = 44.0;
  static const double _radius = 22.0;

  late final AnimationController _spinController;
  Offset? _position;
  bool _dockRight = true;
  bool _dragging = false;
  bool _reduceMotion = false;

  @override
  void initState() {
    super.initState();
    _spinController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 12),
    );
    widget.controller.addListener(_onControllerChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _syncSpin();
  }

  @override
  void didUpdateWidget(covariant FloatingAudioMiniPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      _syncSpin();
    }
  }

  void _onControllerChanged() {
    if (!mounted) return;
    _syncSpin();
    setState(() {});
  }

  void _syncSpin() {
    final active =
        widget.controller.shouldShowMiniPlayer && widget.controller.isPlaying;
    if (active && !_reduceMotion) {
      if (!_spinController.isAnimating) {
        unawaited(_spinController.repeat());
      }
    } else if (_spinController.isAnimating) {
      _spinController.stop();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _spinController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    if (!controller.shouldShowMiniPlayer) {
      return const SizedBox.shrink();
    }
    final book = controller.book;
    final chapter = controller.currentChapter;
    if (book == null) {
      return const SizedBox.shrink();
    }

    final tokens = context.tokens;
    final media = MediaQuery.of(context);
    final size = media.size;
    final safe = media.padding;

    final width = _width.clamp(140.0, size.width - safe.left - safe.right);
    const minX = 0.0;
    final maxX = (size.width - width).clamp(minX, double.infinity);
    final minY = safe.top + 60.0;
    final maxY = (size.height - safe.bottom - _height - 96.0).clamp(
      minY,
      double.infinity,
    );

    final defaultPos = Offset(_dockRight ? maxX : minX, maxY);
    final current = _position ?? defaultPos;
    final left = current.dx.clamp(minX, maxX);
    final top = current.dy.clamp(minY, maxY);

    final BorderRadius borderRadius = _dragging
        ? BorderRadius.circular(_radius)
        : (_dockRight
              ? const BorderRadius.only(
                  topLeft: Radius.circular(_radius),
                  bottomLeft: Radius.circular(_radius),
                )
              : const BorderRadius.only(
                  topRight: Radius.circular(_radius),
                  bottomRight: Radius.circular(_radius),
                ));

    final borderSide = BorderSide(
      color: tokens.accent.withValues(alpha: 0.4),
      width: 0.9,
    );
    final shape = RoundedRectangleBorder(
      borderRadius: borderRadius,
      side: _dragging ? borderSide : BorderSide.none,
    );

    return Positioned.fill(
      child: Stack(
        children: <Widget>[
          AnimatedPositioned(
            duration: _dragging
                ? Duration.zero
                : const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            left: left,
            top: top,
            width: width,
            height: _height,
            child: GestureDetector(
              onPanStart: (_) => setState(() => _dragging = true),
              onPanUpdate: (details) {
                final next = Offset(
                  (left + details.delta.dx).clamp(minX, maxX),
                  (top + details.delta.dy).clamp(minY, maxY),
                );
                setState(() => _position = next);
              },
              onPanEnd: (_) {
                final centerX = left + width / 2;
                final snapRight = centerX >= size.width / 2;
                setState(() {
                  _dragging = false;
                  _dockRight = snapRight;
                  _position = Offset(snapRight ? maxX : minX, top);
                });
              },
              onPanCancel: () => setState(() => _dragging = false),
              onTap: () => widget.onRestore(book, controller.chapters),
              child: Material(
                key: const ValueKey('audio-mini-player'),
                color: tokens.cardSurface,
                elevation: 8,
                shadowColor: Colors.black26,
                clipBehavior: Clip.antiAlias,
                shape: shape,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: borderRadius,
                    border: _dragging
                        ? null
                        : Border(
                            top: borderSide,
                            bottom: borderSide,
                            left: _dockRight ? borderSide : BorderSide.none,
                            right: _dockRight ? BorderSide.none : borderSide,
                          ),
                  ),
                  child: Column(
                    children: <Widget>[
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.only(
                            left: _dockRight ? 7 : 6,
                            right: _dockRight ? 5 : 7,
                          ),
                          child: Row(
                            children: <Widget>[
                              RotationTransition(
                                turns: _spinController,
                                child: ClipOval(
                                  child: MinimalBookCover(
                                    title: book.title,
                                    author: book.author,
                                    mediaLabel: '',
                                    coverUrl: book.effectiveCoverUrl,
                                    width: 28,
                                    height: 28,
                                    compact: true,
                                    borderRadius: 14,
                                    showMediaBadge: false,
                                    showEditorialText: false,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(
                                      book.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        height: 1.15,
                                        color: tokens.inkPrimary,
                                      ),
                                    ),
                                    Text(
                                      chapter?.title ?? '听书中',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 9.5,
                                        height: 1.15,
                                        color: tokens.inkMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 2),
                              Semantics(
                                button: true,
                                label: controller.isPlaying ? '暂停' : '播放',
                                child: InkWell(
                                  key: const ValueKey('audio-mini-play-pause'),
                                  borderRadius: BorderRadius.circular(14),
                                  onTap: () =>
                                      unawaited(controller.togglePlayPause()),
                                  child: SizedBox(
                                    width: 26,
                                    height: 28,
                                    child: Center(
                                      child: controller.loading
                                          ? SizedBox(
                                              width: 13,
                                              height: 13,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 1.8,
                                                color: tokens.accent,
                                              ),
                                            )
                                          : Icon(
                                              controller.isPlaying
                                                  ? Icons.pause_rounded
                                                  : Icons.play_arrow_rounded,
                                              size: 19,
                                              color: tokens.accent,
                                            ),
                                    ),
                                  ),
                                ),
                              ),
                              Semantics(
                                button: true,
                                label: '关闭小窗播放',
                                child: InkWell(
                                  key: const ValueKey('audio-mini-close'),
                                  borderRadius: BorderRadius.circular(14),
                                  onTap: () => unawaited(controller.dismiss()),
                                  child: SizedBox(
                                    width: 22,
                                    height: 28,
                                    child: Icon(
                                      Icons.close_rounded,
                                      size: 15,
                                      color: tokens.inkMuted,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      SizedBox(
                        height: 2,
                        width: double.infinity,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: FractionallySizedBox(
                            widthFactor: controller.progress,
                            child: ColoredBox(
                              color: tokens.accent,
                              child: const SizedBox.expand(),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
