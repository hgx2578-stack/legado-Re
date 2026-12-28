import 'package:core_domain/core_domain.dart';
import 'package:design_system/design_system.dart';
import 'package:feature_bookshelf/feature_bookshelf.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _book = Book(
  id: 'book',
  title: '测试书籍',
  author: '作者',
  mediaType: BookMediaType.text,
  isLocal: true,
  lastReadAtEpochMs: 1,
  intro: '测试简介',
);
const _chapters = [
  BookChapter(id: 'c1', bookId: 'book', index: 0, title: '序幕', url: 'one'),
  BookChapter(id: 'c2', bookId: 'book', index: 1, title: '远行', url: 'two'),
];

void main() {
  testWidgets('目录在功能栏，弹层选章；简介始终单独显示', (tester) async {
    int? openedIndex;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(splashFactory: InkRipple.splashFactory),
        home: BookInfoScreen(
          initialBook: _book,
          initialChapters: _chapters,
          isInBookshelf: false,
          onStartReading: (book, chapters, {chapterIndex}) async {
            openedIndex = chapterIndex;
          },
        ),
      ),
    );

    expect(
      tester.widget<MinimalBookCover>(find.byType(MinimalBookCover)).local,
      isTrue,
    );

    final directory = find.text('目录：第 2 章 · 远行');
    final chapterCount = find.text('共 2 章');
    final progress = find.text('进度：尚未开始阅读');
    final source = find.textContaining('来源:');
    expect(directory, findsOneWidget);
    expect(chapterCount, findsOneWidget);
    expect(progress, findsOneWidget);
    expect(source, findsOneWidget);
    expect(find.textContaining('分组'), findsNothing);
    expect(
      tester.getCenter(directory).dx,
      lessThan(tester.getCenter(chapterCount).dx),
    );
    expect(
      tester.getCenter(directory).dy,
      closeTo(tester.getCenter(chapterCount).dy, 1),
    );
    expect(tester.getTopLeft(progress).dx, tester.getTopLeft(directory).dx);
    expect(
      tester.widget<Text>(progress).style,
      tester.widget<Text>(directory).style,
    );
    expect(
      tester.widget<Text>(progress).style,
      tester.widget<Text>(source).style,
    );
    expect(
      tester.getCenter(chapterCount).dy,
      lessThan(tester.getCenter(progress).dy),
    );
    expect(find.text('测试简介'), findsOneWidget);
    expect(find.text('远行'), findsNothing);

    await tester.tap(directory);
    await tester.pumpAndSettle();
    expect(find.byTooltip('关闭'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('toc-tab-indicator-align')),
      findsOneWidget,
    );
    expect(find.text('书签'), findsOneWidget);
    expect(find.text('笔记'), findsOneWidget);
    expect(find.text('当前'), findsNothing);
    expect(find.text('定位'), findsNothing);
    await tester.tap(find.text('正序'));
    await tester.pumpAndSettle();
    expect(find.text('倒序'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('远行')).dy,
      lessThan(tester.getTopLeft(find.text('序幕')).dy),
    );
    await tester.tap(find.text('远行'));
    await tester.pumpAndSettle();
    expect(openedIndex, 1);
    expect(find.text('测试简介'), findsOneWidget);
    expect(find.text('远行'), findsNothing);
  });

  testWidgets('目录和进度只清理相同章号，保留原始章节和不同章号', (tester) async {
    const raw = '第253章 番茄 第253章 结束';
    const distinct = '第252章 回顾 第251章';
    int? openedIndex;
    String? rawOpenedTitle;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(splashFactory: InkRipple.splashFactory),
        home: BookInfoScreen(
          initialBook: _book.copyWith(currentChapterIndex: 1, progress: 0.5),
          initialChapters: [
            _chapters[0].copyWith(title: distinct),
            _chapters[1].copyWith(title: raw),
          ],
          isInBookshelf: true,
          onStartReading: (book, chapters, {chapterIndex}) async {
            openedIndex = chapterIndex;
            rawOpenedTitle = chapters[chapterIndex!].title;
          },
        ),
      ),
    );

    final directory = find.text('目录：第253章 番茄 结束');
    expect(directory, findsOneWidget);
    expect(find.text('进度：第253章 番茄 结束'), findsOneWidget);
    expect(find.textContaining(raw), findsNothing);
    await tester.tap(directory);
    await tester.pumpAndSettle();

    expect(find.text(distinct), findsOneWidget);
    expect(find.text('定位'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('toc-current-chapter-indicator')),
      findsOneWidget,
    );
    final chapterRow = find.text('第253章 番茄 结束').hitTestable();
    expect(chapterRow, findsOneWidget);
    await tester.tap(chapterRow);
    await tester.pumpAndSettle();

    expect(openedIndex, 1);
    expect(rawOpenedTitle, raw);
  });

  testWidgets('浮动卡片支持加入、移出书架，保存后同步章节进度', (tester) async {
    var added = 0;
    var removed = 0;
    Widget screen({Book? savedBook, bool onShelf = false}) => MaterialApp(
      theme: ThemeData(splashFactory: InkRipple.splashFactory),
      home: BookInfoScreen(
        initialBook: _book,
        initialChapters: _chapters,
        isInBookshelf: onShelf,
        savedBook: savedBook,
        onAddToBookshelf: (book, chapters) async {
          added++;
        },
        onRemoveFromBookshelf: (book) async {
          removed++;
        },
        onStartReading: (book, chapters, {chapterIndex}) async {},
      ),
    );

    await tester.pumpWidget(screen());
    final shelfButton = find.text('放入书架');
    final readButton = find.text('开始阅读');
    final dock = find.ancestor(
      of: shelfButton,
      matching: find.byType(FloatingCard),
    );
    expect(dock, findsOneWidget);
    expect(find.descendant(of: dock, matching: readButton), findsOneWidget);

    await tester.tap(shelfButton);
    await tester.pumpAndSettle();
    expect(added, 1);
    await tester.tap(find.text('移出书架'));
    await tester.pumpAndSettle();
    expect(removed, 1);
    expect(shelfButton, findsOneWidget);

    await tester.pumpWidget(
      screen(
        onShelf: true,
        savedBook: _book.copyWith(currentChapterTitle: '序幕', readTimeMs: 1),
      ),
    );
    expect(find.text('进度：第 1 章 · 序幕'), findsOneWidget);
    expect(find.text('继续阅读'), findsOneWidget);

    await tester.pumpWidget(
      screen(
        onShelf: true,
        savedBook: _book.copyWith(
          currentChapterIndex: 1,
          currentChapterTitle: '远行',
          progress: 0.5,
        ),
      ),
    );
    expect(find.text('进度：第 2 章 · 远行'), findsOneWidget);
  });

  testWidgets('有声、漫画、视频详情按类别区分标题、按钮、目录单位与内联预览', (tester) async {
    int? pickedIndex;
    var annotationLoads = 0;

    List<BookChapter> makeEpisodes(int count, String suffix) => [
      for (var i = 0; i < count; i++)
        BookChapter(
          id: 'ep-$i',
          bookId: 'media',
          index: i,
          title: '第${i + 1}$suffix',
          url: 'https://example.com/$i',
        ),
    ];

    Widget buildScreen(BookMediaType type, List<BookChapter> chapters) =>
        MaterialApp(
          theme: ThemeData(splashFactory: InkRipple.splashFactory),
          home: BookInfoScreen(
            key: ValueKey(type),
            initialBook: Book(
              id: 'media',
              title: '测试条目',
              author: '创作者',
              mediaType: type,
              originName: '测试源',
              intro: '简介内容',
            ),
            initialChapters: chapters,
            isInBookshelf: false,
            onLoadAnnotations: (_) async {
              annotationLoads++;
              return (
                bookmarks: const <Bookmark>[],
                highlights: const <ReadingHighlight>[],
              );
            },
            onStartReading: (_, _, {chapterIndex}) async {
              pickedIndex = chapterIndex;
            },
          ),
        );

    // Audio
    await tester.pumpWidget(
      buildScreen(BookMediaType.audio, makeEpisodes(8, '集')),
    );
    expect(find.text('有声详情'), findsOneWidget);
    expect(find.text('加入收藏'), findsOneWidget);
    expect(find.text('开始收听'), findsOneWidget);
    expect(find.text('专辑地址'), findsOneWidget);
    expect(find.text('收听记录'), findsOneWidget);
    expect(find.text('收听时长: 未开始'), findsOneWidget);
    expect(find.text('曲目速览'), findsNothing);
    expect(find.text('共 8 集'), findsOneWidget);
    await tester.tap(find.text('共 8 集'));
    await tester.pumpAndSettle();
    expect(find.text('曲目'), findsOneWidget);
    expect(find.text('书签'), findsNothing);
    expect(find.text('笔记'), findsNothing);
    expect(annotationLoads, 0);
    await tester.tap(find.text('第1集'));
    await tester.pumpAndSettle();
    expect(pickedIndex, 0);

    // Manga
    pickedIndex = null;
    await tester.pumpWidget(
      buildScreen(BookMediaType.manga, makeEpisodes(14, '话')),
    );
    expect(find.text('漫画详情'), findsOneWidget);
    expect(find.text('加入书架'), findsOneWidget);
    expect(find.text('开始阅读'), findsOneWidget);
    expect(find.text('漫画地址'), findsOneWidget);
    expect(find.text('话数速选'), findsNothing);
    expect(find.text('共 14 话'), findsOneWidget);
    await tester.tap(find.text('共 14 话'));
    await tester.pumpAndSettle();
    expect(find.text('话数'), findsOneWidget);
    await tester.tap(find.text('第2话'));
    await tester.pumpAndSettle();
    expect(pickedIndex, 1);

    // Video
    pickedIndex = null;
    await tester.pumpWidget(
      buildScreen(BookMediaType.video, makeEpisodes(15, '集')),
    );
    expect(find.text('视频详情'), findsOneWidget);
    expect(find.text('追剧收藏'), findsOneWidget);
    expect(find.text('立即播放'), findsOneWidget);
    expect(find.text('视频地址'), findsOneWidget);
    expect(find.text('观看记录'), findsOneWidget);
    expect(find.text('观看时长: 未开始'), findsOneWidget);
    expect(find.text('剧集选集'), findsNothing);
    expect(find.text('共 15 集'), findsOneWidget);
    await tester.tap(find.text('共 15 集'));
    await tester.pumpAndSettle();
    expect(find.text('选集'), findsOneWidget);
    await tester.tap(find.text('第3集'));
    await tester.pumpAndSettle();
    expect(pickedIndex, 2);
  });
}
