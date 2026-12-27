import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reader_app/app/book_cover_cache.dart';

// 1x1 transparent PNG
final Uint8List _validPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('BookCoverCache decrypts cover bytes and retries prior failures once options are registered', () async {
    final tempDir = await Directory.systemTemp.createTemp('cover_decrypt_test_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final encrypted = Uint8List.fromList(
      _validPng.map((b) => b ^ 0x5A).toList(),
    );
    var decryptCalls = 0;

    final cache = BookCoverCache(
      baseDirectory: () async => tempDir,
      download: (_) async => encrypted,
    );
    addTearDown(cache.dispose);

    const coverUrl = 'https://cdn.example/encrypted.webp';
    // Without decrypt callback, ciphertext is not a valid image and fails.
    expect(await cache.load(coverUrl), isNull);

    // Registering decrypt options clears prior failure and decrypts cleanly.
    cache.registerRemoteOptions(
      coverUrl,
      RemoteCoverRequestOptions(
        headers: const <String, String>{'Referer': 'https://site.example/'},
        decrypt: (url, bytes) async {
          decryptCalls++;
          expect(url, coverUrl);
          return Uint8List.fromList(bytes.map((b) => b ^ 0x5A).toList());
        },
      ),
    );

    final decoded = await cache.load(coverUrl);
    expect(decoded, equals(_validPng));
    expect(decryptCalls, 1);

    // Second load hits memory/disk cache without decrypting again.
    expect(await cache.load(coverUrl), equals(_validPng));
    expect(decryptCalls, 1);
  });

  test('BookCoverCache sends registered custom HTTP headers', () async {
    final prevOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = prevOverrides);

    final tempDir = await Directory.systemTemp.createTemp('cover_headers_test_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    String? seenReferer;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      seenReferer = req.headers.value(HttpHeaders.refererHeader);
      if (seenReferer != 'https://site.example/') {
        req.response.statusCode = HttpStatus.forbidden;
      } else {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType('image', 'png');
        req.response.add(_validPng);
      }
      await req.response.close();
    });

    final cache = BookCoverCache(baseDirectory: () async => tempDir);
    addTearDown(cache.dispose);

    final url = 'http://127.0.0.1:${server.port}/cover.png';
    cache.registerRemoteOptions(
      url,
      const RemoteCoverRequestOptions(
        headers: <String, String>{'Referer': 'https://site.example/'},
      ),
    );

    final bytes = await cache.load(url);
    expect(bytes, equals(_validPng));
    expect(seenReferer, 'https://site.example/');
  });
}
