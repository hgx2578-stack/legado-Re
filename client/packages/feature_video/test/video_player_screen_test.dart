import 'package:core_domain/core_domain.dart';
import 'package:design_system/design_system.dart';
import 'package:feature_video/feature_video.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const videoBook = Book(
    id: 'video-1',
    title: '测试视频',
    author: 'UP主',
    originUrl: 'https://video.example/1',
    mediaType: BookMediaType.video,
  );

  const chapters = <BookChapter>[
    BookChapter(
      id: 'v0',
      bookId: 'video-1',
      index: 0,
      title: '第1集',
      url: 'https://video.example/1/ep1',
    ),
  ];

  List<BookChapter> makeManyChapters(int count) => List<BookChapter>.generate(
        count,
        (i) => BookChapter(
          id: 'v$i',
          bookId: 'video-1',
          index: i,
          title: '第${i + 1}集 剧情',
          url: 'https://video.example/1/ep${i + 1}',
        ),
      );

  testWidgets(
    'P2-15: VideoPlayerScreen unlocks orientations on fullscreen exit and dispose',
    (tester) async {
      tester.view.physicalSize = const Size(420, 880);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final orientationCalls = <List<Object?>>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') {
          orientationCalls.add((call.arguments as List<Object?>).toList());
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      var toggledShelf = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(
            ThemePreset.paperLight,
            AccentPreset.values.first,
          ),
          home: VideoPlayerScreen(
            book: videoBook,
            chapters: chapters,
            loadVideoUrl: (_) async => null,
            onToggleShelf: () => toggledShelf = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final fullscreenButton = find.byIcon(Icons.fullscreen_rounded);
      expect(fullscreenButton, findsOneWidget);
      await tester.tap(fullscreenButton);
      await tester.pumpAndSettle();

      expect(orientationCalls, isNotEmpty);
      expect(
        orientationCalls.last,
        contains('DeviceOrientation.landscapeLeft'),
      );

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pumpAndSettle();

      expect(orientationCalls.last, isEmpty);
      expect(toggledShelf, isFalse);
    },
  );

  testWidgets(
    'VideoEpisodeDirectory supports ranges, search, reverse order, and grid/list toggle',
    (tester) async {
      tester.view.physicalSize = const Size(420, 880);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final list = makeManyChapters(45);
      int? selected;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(
            ThemePreset.paperLight,
            AccentPreset.values.first,
          ),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: VideoEpisodeDirectory(
                chapters: list,
                currentIndex: 0,
                onSelect: (idx) => selected = idx,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('共 45 集 · 当前第 1 集'), findsOneWidget);
      expect(find.text('1-30'), findsOneWidget);
      expect(find.text('31-45'), findsOneWidget);
      expect(find.byKey(const ValueKey('video-episode-grid')), findsOneWidget);

      // Switch to second chunk and pick episode 32 (index 31).
      await tester.tap(find.text('31-45'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('第32集 剧情'));
      await tester.pumpAndSettle();
      expect(selected, 31);

      // Toggle to list view and verify active badge & reverse sort.
      await tester.tap(find.text('列表'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('video-episode-list')), findsOneWidget);
      await tester.tap(find.text('正序'));
      await tester.pumpAndSettle();
      expect(find.text('倒序'), findsOneWidget);

      // Search filters across all 45 episodes.
      await tester.enterText(find.byType(TextField), '42');
      await tester.pumpAndSettle();
      expect(find.text('第42集 剧情'), findsOneWidget);
      await tester.tap(find.text('第42集 剧情'));
      await tester.pumpAndSettle();
      expect(selected, 41);
    },
  );

  testWidgets(
    'VideoPlayerScreen opens quick episode picker in portrait and side drawer in fullscreen, and updates speed via picker',
    (tester) async {
      tester.view.physicalSize = const Size(420, 880);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final list = makeManyChapters(5);
      final changed = <int>[];

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(
            ThemePreset.paperLight,
            AccentPreset.values.first,
          ),
          home: VideoPlayerScreen(
            book: videoBook,
            chapters: list,
            loadVideoUrl: (_) async => null,
            onChapterChanged: changed.add,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Portrait quick episode sheet with prev/next buttons.
      await tester.tap(find.byKey(const ValueKey('video-open-episodes')));
      await tester.pumpAndSettle();
      expect(find.text('快速选集'), findsOneWidget);
      expect(find.text('上一集'), findsOneWidget);
      expect(find.text('下一集'), findsOneWidget);
      await tester.tap(find.text('下一集'));
      await tester.pumpAndSettle();
      expect(changed, contains(1));

      // Compact scrollable speed popover updates displayed speed pill.
      await tester.tap(find.byKey(const ValueKey('video-speed-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('video-speed-menu-list')), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('1.5x'),
        60,
        scrollable: find
            .descendant(
              of: find.byKey(const ValueKey('video-speed-menu-list')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(find.text('1.5x'));
      await tester.pumpAndSettle();
      expect(find.text('1.5x'), findsOneWidget);

      // Fullscreen opens dark side drawer for episode selection.
      await tester.tap(find.byIcon(Icons.fullscreen_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('video-open-episodes')));
      await tester.pumpAndSettle();
      expect(find.text('快速选集'), findsOneWidget);
      await tester.tap(find.text('第4集 剧情'));
      await tester.pumpAndSettle();
      expect(changed, contains(3));

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'VideoPlayerScreen renders side-by-side layout on wide tablet viewport without overflow',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(
            ThemePreset.paperLight,
            AccentPreset.values.first,
          ),
          home: VideoPlayerScreen(
            book: videoBook,
            chapters: makeManyChapters(6),
            loadVideoUrl: (_) async => null,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('简介'), findsOneWidget);
      expect(find.text('目录'), findsOneWidget);
      expect(find.text('信息'), findsOneWidget);
    },
  );
}
