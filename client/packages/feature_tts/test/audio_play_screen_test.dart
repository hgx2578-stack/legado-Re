import 'dart:async';

import 'package:core_domain/core_domain.dart';
import 'package:feature_tts/feature_tts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _book = Book(
  id: 'audio-1',
  title: '夜航船',
  author: '张岱',
  mediaType: BookMediaType.audio,
  originName: '有声测试源',
);

const _chapters = <BookChapter>[
  BookChapter(id: 'a1', bookId: 'audio-1', index: 0, title: '第1集 序章', url: '1'),
  BookChapter(id: 'a2', bookId: 'audio-1', index: 1, title: '第2集 天文', url: '2'),
];

void main() {
  testWidgets('AudioPlayScreen auto-loads on mount and supports compact speed/sleep menus and TOC sheet', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = AudioPlaybackController();
    addTearDown(controller.dispose);

    final loaded = <String>[];
    final completer = Completer<String?>();
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(splashFactory: InkRipple.splashFactory),
        home: AudioPlayScreen(
          book: _book,
          chapters: _chapters,
          controller: controller,
          loadAudioUrl: (ch) {
            loaded.add(ch.id);
            return completer.future;
          },
        ),
      ),
    );
    await tester.pump();
    // Auto-play starts loading immediately on first entry without tapping play.
    expect(loaded, <String>['a1']);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(find.text('夜航船'), findsWidgets);
    expect(find.text('第1集 序章'), findsOneWidget);

    // Finish loading (empty result -> stops spinner cleanly for menu checks).
    completer.complete(null);
    await tester.pumpAndSettle();

    // Compact scrollable speed popover
    await tester.tap(find.text('1.0x'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('audio-speed-menu-list')), findsOneWidget);
    await tester.tap(find.text('1.5x'));
    await tester.pumpAndSettle();
    expect(find.text('1.5x'), findsOneWidget);

    // Compact sleep timer popover including "播完本集"
    await tester.tap(find.text('定时'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('audio-sleep-menu-list')), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('播完本集'),
      40,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('audio-sleep-menu-list')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(find.text('播完本集'));
    await tester.pumpAndSettle();
    expect(find.text('播完本集'), findsOneWidget);

    // Shared annotation-free track sheet
    await tester.tap(find.text('曲目(2)'));
    await tester.pumpAndSettle();
    expect(find.text('曲目'), findsOneWidget);
    expect(find.text('书签'), findsNothing);
    expect(find.text('笔记'), findsNothing);
    expect(find.text('第2集 天文'), findsOneWidget);
  });

  testWidgets('AudioPlaybackController keeps session alive in FloatingAudioMiniPlayer on minimize and restores without reload', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = AudioPlaybackController();
    addTearDown(controller.dispose);

    var loadCount = 0;
    final completer = Completer<String?>();
    Book? restoredBook;

    Widget app({required bool showFullPlayer}) => MaterialApp(
      theme: ThemeData(splashFactory: InkRipple.splashFactory),
      home: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          showFullPlayer
              ? AudioPlayScreen(
                  book: _book,
                  chapters: _chapters,
                  controller: controller,
                  loadAudioUrl: (_) {
                    loadCount++;
                    return completer.future;
                  },
                )
              : const Scaffold(body: Center(child: Text('书架首页'))),
          FloatingAudioMiniPlayer(
            controller: controller,
            onRestore: (book, _) => restoredBook = book,
          ),
        ],
      ),
    );

    // Open full audio screen -> mini-player is hidden while loading.
    await tester.pumpWidget(app(showFullPlayer: true));
    await tester.pump();
    expect(loadCount, 1);
    expect(find.byKey(const ValueKey('audio-mini-player')), findsNothing);

    // Minimize while audio is still active/loading -> mini-player appears!
    await tester.pumpWidget(app(showFullPlayer: false));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('audio-mini-player')), findsOneWidget);
    expect(find.text('夜航船'), findsOneWidget);
    expect(find.text('第1集 序章'), findsOneWidget);

    // Tapping mini-player invokes restore callback.
    await tester.tap(find.byKey(const ValueKey('audio-mini-player')));
    await tester.pump();
    expect(restoredBook?.id, _book.id);

    // Reopening full screen for the same active book does NOT reload stream.
    await tester.pumpWidget(app(showFullPlayer: true));
    await tester.pump();
    await tester.pump();
    expect(loadCount, 1);
    expect(find.byKey(const ValueKey('audio-mini-player')), findsNothing);

    // Minimize again and tap close -> stops and hides mini-player.
    await tester.pumpWidget(app(showFullPlayer: false));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('audio-mini-player')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('audio-mini-close')));
    await tester.pump();
    expect(find.byKey(const ValueKey('audio-mini-player')), findsNothing);

    completer.complete(null);
    await tester.pump();
  });
}
