import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:rule_engine/rule_engine.dart';
import 'package:test/test.dart';

void main() {
  group('QysgBridgeHelpers.parseQysgImageOptions', () {
    test('parses double-quoted JSON with headers and imageDecode', () {
      final opts = QysgBridgeHelpers.parseQysgImageOptions(
        'https://new2.bnghgs.cn/a.jpg.webp,{"headers":{"Referer":"https://huangguoai.com/"},"imageDecode":true}',
      );
      expect(opts.url, 'https://new2.bnghgs.cn/a.jpg.webp');
      expect(opts.headers['Referer'], 'https://huangguoai.com/');
      expect(opts.imageDecode, isTrue);
      expect(opts.hasCustomHandling, isTrue);
    });

    test('parses single-quoted JSON options', () {
      final opts = QysgBridgeHelpers.parseQysgImageOptions(
        "http2://img.test/cover.jpg,{'headers':{'Referer':'https://qysg.test'},'imageDecode':true}",
      );
      expect(opts.url, 'https://img.test/cover.jpg');
      expect(opts.headers['Referer'], 'https://qysg.test');
      expect(opts.imageDecode, isTrue);
    });

    test('returns plain normalized URL when no options suffix exists', () {
      final opts = QysgBridgeHelpers.parseQysgImageOptions(
        'https://img.test/plain.jpg',
      );
      expect(opts.url, 'https://img.test/plain.jpg');
      expect(opts.headers, isEmpty);
      expect(opts.imageDecode, isFalse);
      expect(opts.hasCustomHandling, isFalse);
    });

    test('emits QysgCoverHint from parseBookList and parseBookInfo while keeping clean coverUrl', () {
      final source = BookSource.parseSources('''
<!DOCTYPE html>
<html>
<head><title>测试</title></head>
<script>
  var baseurl = "https://qysg.test";
  async function search(k, p) { return "[]"; }
</script>
</html>
''').single;

      final hints = <QysgCoverHint>[];
      final list = QysgResultMapper.parseBookList(
        jsonEncode(<Map<String, Object?>>[
          <String, Object?>{
            'name': '加密封面测试',
            'bookUrl': '/book/1',
            'coverUrl':
                '/cover/1.webp,{"headers":{"Referer":"https://qysg.test/"},"imageDecode":true}',
          },
        ]),
        source,
        onCoverHint: hints.add,
      );
      expect(list.single.coverUrl, 'https://qysg.test/cover/1.webp');
      expect(hints, hasLength(1));
      expect(hints.single.resolvedUrl, 'https://qysg.test/cover/1.webp');
      expect(hints.single.rawUrl,
          'https://qysg.test/cover/1.webp,{"headers":{"Referer":"https://qysg.test/"},"imageDecode":true}');
      expect(hints.single.imageDecode, isTrue);
      expect(hints.single.headers['Referer'], 'https://qysg.test/');

      final infoHints = <QysgCoverHint>[];
      final book = QysgResultMapper.parseBookInfo(
        jsonEncode(<String, Object?>{
          'name': '详情测试',
          'bookUrl': 'https://qysg.test/book/2',
          'coverUrl':
              'https://cdn.test/2.webp,{"headers":{"Referer":"https://qysg.test/"},"imageDecode":true}',
        }),
        source,
        'https://qysg.test/book/2',
        onCoverHint: infoHints.add,
      );
      expect(book.coverUrl, 'https://cdn.test/2.webp');
      expect(infoHints, hasLength(1));
      expect(infoHints.single.imageDecode, isTrue);
    });
  });
}
