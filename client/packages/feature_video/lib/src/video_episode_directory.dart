import 'package:core_domain/core_domain.dart';
import 'package:design_system/design_system.dart';
import 'package:material_ui/material_ui.dart';

/// Reusable, structured episode directory used both in the player's TOC tab
/// and inside quick episode-picker sheets/drawers.
class VideoEpisodeDirectory extends StatefulWidget {
  const VideoEpisodeDirectory({
    super.key,
    required this.chapters,
    required this.currentIndex,
    required this.onSelect,
    this.darkSurface = false,
    this.compact = false,
    this.initialGridView = true,
  });

  final List<BookChapter> chapters;
  final int currentIndex;
  final ValueChanged<int> onSelect;

  /// Use high-contrast dark styling when shown over a fullscreen video overlay.
  final bool darkSurface;
  final bool compact;
  final bool initialGridView;

  @override
  State<VideoEpisodeDirectory> createState() => _VideoEpisodeDirectoryState();
}

class _VideoEpisodeDirectoryState extends State<VideoEpisodeDirectory> {
  static const int _rangeChunkSize = 30;
  static const int _searchThreshold = 12;
  static const int _rangeThreshold = 40;

  late bool _isGrid;
  bool _reversed = false;
  int _activeChunk = 0;
  String _query = '';
  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _isGrid = widget.initialGridView;
    _activeChunk = widget.currentIndex ~/ _rangeChunkSize;
  }

  @override
  void didUpdateWidget(covariant VideoEpisodeDirectory oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentIndex != widget.currentIndex && _query.isEmpty) {
      final chunk = widget.currentIndex ~/ _rangeChunkSize;
      if (chunk != _activeChunk) {
        _activeChunk = chunk;
      }
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool get _showSearch => widget.chapters.length > _searchThreshold;
  bool get _showRanges =>
      _query.isEmpty && widget.chapters.length > _rangeThreshold;

  List<int> _visibleIndices() {
    final total = widget.chapters.length;
    if (total == 0) return const <int>[];

    final q = _query.trim().toLowerCase();
    List<int> indices;
    if (q.isNotEmpty) {
      indices = <int>[
        for (var i = 0; i < total; i++)
          if (widget.chapters[i].title.toLowerCase().contains(q) ||
              '${i + 1}'.contains(q))
            i,
      ];
    } else if (_showRanges) {
      final chunkCount = (total + _rangeChunkSize - 1) ~/ _rangeChunkSize;
      final safeChunk = _activeChunk.clamp(0, chunkCount - 1);
      final start = safeChunk * _rangeChunkSize;
      final end = (start + _rangeChunkSize).clamp(0, total);
      indices = <int>[for (var i = start; i < end; i++) i];
    } else {
      indices = <int>[for (var i = 0; i < total; i++) i];
    }
    return _reversed ? indices.reversed.toList(growable: false) : indices;
  }

  String _gridLabel(BookChapter chapter, int index) {
    final raw = chapter.title.trim();
    if (raw.isEmpty) return '${index + 1}';
    // Shorten uniform "第01集" / "第1话" labels only when cleanly numeric; keep
    // descriptive titles intact so users can distinguish named episodes.
    final numericOnly = RegExp(r'^\d+$').hasMatch(raw);
    if (numericOnly) {
      return raw.padLeft(2, '0');
    }
    return raw;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.chapters.isEmpty) {
      return Center(
        child: Text(
          '暂无可选剧集',
          style: TextStyle(
            color: widget.darkSurface ? Colors.white70 : context.tokens.inkMuted,
            fontSize: 13,
          ),
        ),
      );
    }

    final tokens = context.tokens;
    final inkPrimary = widget.darkSurface ? Colors.white : tokens.inkPrimary;
    final inkMuted = widget.darkSurface ? Colors.white60 : tokens.inkMuted;
    final borderColor = widget.darkSurface
        ? Colors.white.withValues(alpha: 0.14)
        : tokens.hairlineBorder;
    final surfaceSubtle = widget.darkSurface
        ? Colors.white.withValues(alpha: 0.08)
        : tokens.cardSurfaceSubtle;
    final activeBg = widget.darkSurface
        ? tokens.accent.withValues(alpha: 0.24)
        : tokens.accentSoft;
    final accent = tokens.accent;
    final total = widget.chapters.length;
    final safeCurrent = widget.currentIndex.clamp(0, total - 1);
    final chunkCount = (total + _rangeChunkSize - 1) ~/ _rangeChunkSize;
    final visible = _visibleIndices();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // Header: episode count + sort & view mode toggles
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                '共 $total 集 · 当前第 ${safeCurrent + 1} 集',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: inkMuted,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            _ToolbarChip(
              icon: _reversed
                  ? Icons.arrow_downward_rounded
                  : Icons.arrow_upward_rounded,
              label: _reversed ? '倒序' : '正序',
              inkPrimary: inkPrimary,
              background: surfaceSubtle,
              borderColor: borderColor,
              onTap: () => setState(() => _reversed = !_reversed),
            ),
            const SizedBox(width: 6),
            _ToolbarChip(
              icon: _isGrid
                  ? Icons.view_list_rounded
                  : Icons.grid_view_rounded,
              label: _isGrid ? '列表' : '宫格',
              inkPrimary: inkPrimary,
              background: surfaceSubtle,
              borderColor: borderColor,
              onTap: () => setState(() => _isGrid = !_isGrid),
            ),
          ],
        ),
        if (_showSearch) ...<Widget>[
          const SizedBox(height: 8),
          Container(
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: surfaceSubtle,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: borderColor, width: tokens.hairlineWidth),
            ),
            child: Row(
              children: <Widget>[
                Icon(Icons.search_rounded, size: 16, color: inkMuted),
                const SizedBox(width: 6),
                Expanded(
                  child: TextField(
                    controller: _searchController,
                    onChanged: (v) => setState(() => _query = v),
                    style: TextStyle(color: inkPrimary, fontSize: 12.5),
                    decoration: InputDecoration(
                      border: InputBorder.none,
                      isDense: true,
                      hintText: '搜索集数或标题',
                      hintStyle: TextStyle(color: inkMuted, fontSize: 12),
                    ),
                  ),
                ),
                if (_query.isNotEmpty)
                  GestureDetector(
                    onTap: () {
                      _searchController.clear();
                      setState(() => _query = '');
                    },
                    child: Icon(Icons.close_rounded, size: 15, color: inkMuted),
                  ),
              ],
            ),
          ),
        ],
        if (_showRanges) ...<Widget>[
          const SizedBox(height: 8),
          SizedBox(
            height: 28,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: chunkCount,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (_, chunkIdx) {
                final start = chunkIdx * _rangeChunkSize + 1;
                final end = ((chunkIdx + 1) * _rangeChunkSize).clamp(1, total);
                final selected = chunkIdx == _activeChunk.clamp(0, chunkCount - 1);
                return GestureDetector(
                  onTap: () => setState(() => _activeChunk = chunkIdx),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: selected ? activeBg : surfaceSubtle,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: selected
                            ? accent.withValues(alpha: 0.55)
                            : borderColor,
                        width: tokens.hairlineWidth,
                      ),
                    ),
                    child: Text(
                      '$start-$end',
                      style: TextStyle(
                        color: selected ? accent : inkMuted,
                        fontSize: 11.5,
                        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
        const SizedBox(height: 10),
        Expanded(
          child: visible.isEmpty
              ? Center(
                  child: Text(
                    '未找到匹配的剧集',
                    style: TextStyle(color: inkMuted, fontSize: 12.5),
                  ),
                )
              : _isGrid
              ? LayoutBuilder(
                  builder: (context, constraints) {
                    final crossAxisCount = constraints.maxWidth >= 520
                        ? 4
                        : (constraints.maxWidth >= 320 ? 3 : 2);
                    return GridView.builder(
                      key: const ValueKey('video-episode-grid'),
                      padding: const EdgeInsets.only(bottom: 8),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: crossAxisCount,
                        mainAxisSpacing: 8,
                        crossAxisSpacing: 8,
                        childAspectRatio: widget.compact ? 2.5 : 2.35,
                      ),
                      itemCount: visible.length,
                      itemBuilder: (_, pos) {
                        final idx = visible[pos];
                        final chapter = widget.chapters[idx];
                        final active = idx == safeCurrent;
                        return _EpisodeGridTile(
                          label: _gridLabel(chapter, idx),
                          active: active,
                          accent: accent,
                          background: active ? activeBg : surfaceSubtle,
                          borderColor: active ? accent : borderColor,
                          inkPrimary: inkPrimary,
                          onTap: () => widget.onSelect(idx),
                        );
                      },
                    );
                  },
                )
              : ListView.separated(
                  key: const ValueKey('video-episode-list'),
                  padding: const EdgeInsets.only(bottom: 8),
                  itemCount: visible.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (_, pos) {
                    final idx = visible[pos];
                    final chapter = widget.chapters[idx];
                    final active = idx == safeCurrent;
                    return _EpisodeListTile(
                      index: idx,
                      title: chapter.title,
                      active: active,
                      accent: accent,
                      background: active ? activeBg : surfaceSubtle,
                      borderColor: active ? accent : borderColor,
                      inkPrimary: inkPrimary,
                      inkMuted: inkMuted,
                      onTap: () => widget.onSelect(idx),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _ToolbarChip extends StatelessWidget {
  const _ToolbarChip({
    required this.icon,
    required this.label,
    required this.inkPrimary,
    required this.background,
    required this.borderColor,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color inkPrimary;
  final Color background;
  final Color borderColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: borderColor, width: 0.7),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 13.5, color: inkPrimary),
            const SizedBox(width: 3),
            Text(
              label,
              style: TextStyle(
                color: inkPrimary,
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EpisodeGridTile extends StatelessWidget {
  const _EpisodeGridTile({
    required this.label,
    required this.active,
    required this.accent,
    required this.background,
    required this.borderColor,
    required this.inkPrimary,
    required this.onTap,
  });

  final String label;
  final bool active;
  final Color accent;
  final Color background;
  final Color borderColor;
  final Color inkPrimary;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: active ? accent.withValues(alpha: 0.75) : borderColor,
              width: active ? 1.15 : 0.75,
            ),
          ),
          alignment: Alignment.center,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              if (active) ...<Widget>[
                Icon(Icons.equalizer_rounded, size: 13.5, color: accent),
                const SizedBox(width: 3),
              ],
              Flexible(
                child: Text(
                  label,
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: active ? accent : inkPrimary,
                    fontSize: 12,
                    height: 1.15,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EpisodeListTile extends StatelessWidget {
  const _EpisodeListTile({
    required this.index,
    required this.title,
    required this.active,
    required this.accent,
    required this.background,
    required this.borderColor,
    required this.inkPrimary,
    required this.inkMuted,
    required this.onTap,
  });

  final int index;
  final String title;
  final bool active;
  final Color accent;
  final Color background;
  final Color borderColor;
  final Color inkPrimary;
  final Color inkMuted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: active ? accent.withValues(alpha: 0.75) : borderColor,
              width: active ? 1.15 : 0.75,
            ),
          ),
          child: Row(
            children: <Widget>[
              SizedBox(
                width: 28,
                child: Text(
                  '${index + 1}'.padLeft(2, '0'),
                  style: TextStyle(
                    color: active ? accent : inkMuted,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: active ? accent : inkPrimary,
                    fontSize: 13,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
              if (active) ...<Widget>[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(Icons.equalizer_rounded, size: 12, color: accent),
                      const SizedBox(width: 3),
                      Text(
                        '播放中',
                        style: TextStyle(
                          color: accent,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
