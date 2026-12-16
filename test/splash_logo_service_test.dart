import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gadget_editor/services/splash_logo_service.dart';
import 'package:path/path.dart' as path;

/// Builds a minimal but valid PNG of [width]x[height] (solid RGB) so the
/// service can decode real IHDR dimensions without an image dependency.
Uint8List _png(int width, int height) {
  Uint8List chunk(String tag, List<int> data) {
    final out = BytesBuilder();
    final len = ByteData(4)..setUint32(0, data.length);
    out.add(len.buffer.asUint8List());
    final tagBytes = tag.codeUnits;
    out.add(tagBytes);
    out.add(data);
    // CRC is not validated by the reader; a fixed value keeps it valid-ish.
    final crc = ByteData(4)..setUint32(0, 0);
    out.add(crc.buffer.asUint8List());
    return out.toBytes();
  }

  final ihdr = ByteData(13);
  ihdr.setUint32(0, width);
  ihdr.setUint32(4, height);
  ihdr.setUint8(8, 8); // bit depth
  ihdr.setUint8(9, 2); // color type: truecolor

  final builder = BytesBuilder();
  builder.add(<int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  builder.add(chunk('IHDR', ihdr.buffer.asUint8List()));
  return builder.toBytes();
}

void main() {
  // The eviction test touches imageCache, which needs the painting binding.
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late SplashLogoService service;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('splash_logo_test');
    service = const SplashLogoService();
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  /// Writes a PNG [bytes] to a source file and returns its path.
  String writeSource(String name, Uint8List bytes) {
    final file = File(path.join(tempDir.path, name))..writeAsBytesSync(bytes);
    return file.path;
  }

  group('readLogo', () {
    test('reports absent when no splash directory exists', () {
      final info = service.readLogo(tempDir.path);
      expect(info.present, isFalse);
      expect(info.path, isNull);
    });

    test('reports present with dimensions and size for a 2:1 PNG', () {
      final extract = Directory(path.join(tempDir.path, 'extract'))
        ..createSync();
      final splash = Directory(path.join(extract.path, 'splash'))
        ..createSync();
      File(path.join(splash.path, 'vendor-logo.png'))
          .writeAsBytesSync(_png(800, 400));

      final info = service.readLogo(extract.path);
      expect(info.present, isTrue);
      expect(info.width, 800);
      expect(info.height, 400);
      expect(info.isIdealRatio, isTrue);
      expect(info.sizeBytes, greaterThan(0));
    });

    test('flags a non-2:1 image as not ideal', () {
      final extract = Directory(path.join(tempDir.path, 'extract'))
        ..createSync();
      final splash = Directory(path.join(extract.path, 'splash'))
        ..createSync();
      File(path.join(splash.path, 'vendor-logo.png'))
          .writeAsBytesSync(_png(800, 300));

      final info = service.readLogo(extract.path);
      expect(info.present, isTrue);
      expect(info.isIdealRatio, isFalse);
    });

    test('tolerates a corrupt PNG (present, unknown dimensions)', () {
      final extract = Directory(path.join(tempDir.path, 'extract'))
        ..createSync();
      final splash = Directory(path.join(extract.path, 'splash'))
        ..createSync();
      File(path.join(splash.path, 'vendor-logo.png'))
          .writeAsStringSync('not a png at all');

      final info = service.readLogo(extract.path);
      expect(info.present, isTrue);
      expect(info.width, isNull);
      expect(info.height, isNull);
      expect(info.isIdealRatio, isFalse);
    });
  });

  group('installLogo', () {
    test('copies the source into splash/vendor-logo.png', () async {
      final extract = Directory(path.join(tempDir.path, 'extract'))
        ..createSync();
      final source = writeSource('logo.png', _png(800, 400));

      final info = await service.installLogo(extract.path, source);

      expect(info.present, isTrue);
      expect(info.width, 800);
      expect(info.height, 400);
      final target =
          File(path.join(extract.path, 'splash', 'vendor-logo.png'));
      expect(target.existsSync(), isTrue);
    });

    test('replaces a previously installed logo', () async {
      final extract = Directory(path.join(tempDir.path, 'extract'))
        ..createSync();
      await service.installLogo(
        extract.path,
        writeSource('first.png', _png(800, 400)),
      );
      final info = await service.installLogo(
        extract.path,
        writeSource('second.png', _png(640, 320)),
      );
      expect(info.width, 640);
      expect(info.height, 320);
    });

    test('rejects a missing source file', () async {
      final extract = Directory(path.join(tempDir.path, 'extract'))
        ..createSync();
      expect(
        () => service.installLogo(extract.path, '${tempDir.path}/nope.png'),
        throwsA(isA<SplashLogoException>()),
      );
    });

    test('evicts the path-keyed image cache entry after installing',
        () async {
      final extract = Directory(path.join(tempDir.path, 'extract'))
        ..createSync(recursive: true);
      final target =
          File(path.join(extract.path, 'splash', 'vendor-logo.png'));

      // Simulate a preview that already decoded the OLD bytes at the
      // target path: put a FileImage for that path into the cache.
      imageCache.clear();
      target.parent.createSync(recursive: true);
      target.writeAsBytesSync(_png(800, 400));
      final staleProvider = FileImage(target);
      // Seed the cache the way a rendered preview would: a completer for
      // the path-keyed provider (contents irrelevant; only the key matters).
      imageCache.putIfAbsent(staleProvider, () => _SeedCompleter());
      expect(imageCache.containsKey(staleProvider), isTrue);

      // Install new bytes at the same path through the service.
      await service.installLogo(
        extract.path,
        writeSource('new.png', _png(640, 320)),
      );

      // The stale entry must be gone so the next load re-reads the file.
      expect(imageCache.containsKey(staleProvider), isFalse);
      imageCache.clear();
    });

    test('rejects a non-PNG file (magic bytes check)', () async {
      final extract = Directory(path.join(tempDir.path, 'extract'))
        ..createSync();
      final notPng = writeSource('logo.jpg', Uint8List.fromList(
        [0xFF, 0xD8, 0xFF, 0xE0, 0, 0, 0, 0],
      ));
      expect(
        () => service.installLogo(extract.path, notPng),
        throwsA(isA<SplashLogoException>()),
      );
      // Nothing was written.
      expect(
        Directory(path.join(extract.path, 'splash')).existsSync(),
        isFalse,
      );
    });
  });

  group('removeLogo', () {
    test('deletes the logo and prunes the empty splash directory', () async {
      final extract = Directory(path.join(tempDir.path, 'extract'))
        ..createSync();
      await service.installLogo(
        extract.path,
        writeSource('logo.png', _png(800, 400)),
      );

      final removed = await service.removeLogo(extract.path);

      expect(removed, isTrue);
      expect(service.readLogo(extract.path).present, isFalse);
      expect(Directory(path.join(extract.path, 'splash')).existsSync(), isFalse);
    });

    test('keeps the splash directory when it holds other files', () async {
      final extract = Directory(path.join(tempDir.path, 'extract'))
        ..createSync();
      await service.installLogo(
        extract.path,
        writeSource('logo.png', _png(800, 400)),
      );
      final splash = Directory(path.join(extract.path, 'splash'));
      File(path.join(splash.path, 'other.png')).writeAsBytesSync(_png(8, 8));

      await service.removeLogo(extract.path);

      expect(splash.existsSync(), isTrue);
      expect(service.readLogo(extract.path).present, isFalse);
    });

    test('returns false when no logo is installed', () async {
      final extract = Directory(path.join(tempDir.path, 'extract'))
        ..createSync();
      expect(await service.removeLogo(extract.path), isFalse);
    });
  });
}
/// Minimal [ImageStreamCompleter] used only to seed the image cache in
/// tests (the cache is keyed by the provider; the completer is never read).
class _SeedCompleter extends ImageStreamCompleter {
  @override
  void addListener(ImageStreamListener listener) {}

  @override
  void removeListener(ImageStreamListener listener) {}
}
