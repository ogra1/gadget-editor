// Widget tests for the "Splash Screen" section and its integration in
// [GadgetContent]: the quiet-splash hint, the empty add state, the populated
// preview state and the remove flow.
//
// The file picker itself (file_selector) is not driven here — the service
// layer is tested in splash_logo_service_test.dart; these tests seed the
// section with logo states and exercise the UI around them.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gadget_editor/app/widgets/gadget_content.dart';
import 'package:gadget_editor/app/widgets/splash_section.dart';
import 'package:gadget_editor/services/plymouth_theme_service.dart';
import 'package:gadget_editor/services/splash_logo_service.dart';
import 'package:path/path.dart' as path;

const String _yamlNoSplashParam = '''
volumes:
  pc:
    bootloader: grub
    structure:
      - name: system-seed
        size: 1G
        role: system-seed
        type: M
''';

const String _yamlWithSplashParam = '''
volumes:
  pc:
    bootloader: grub
    structure:
      - name: system-seed
        size: 1G
        role: system-seed
        type: M
kernel-cmdline:
  append:
    - quiet splash
''';

/// Builds a minimal valid PNG of [width]x[height] (same trick as the
/// service test: only the IHDR chunk matters for dimension decoding).
Uint8List _png(int width, int height) {
  Uint8List chunk(String tag, List<int> data) {
    final out = BytesBuilder();
    final len = ByteData(4)..setUint32(0, data.length);
    out.add(len.buffer.asUint8List());
    out.add(tag.codeUnits);
    out.add(data);
    final crc = ByteData(4)..setUint32(0, 0);
    out.add(crc.buffer.asUint8List());
    return out.toBytes();
  }

  final ihdr = ByteData(13);
  ihdr.setUint32(0, width);
  ihdr.setUint32(4, height);
  ihdr.setUint8(8, 8);
  ihdr.setUint8(9, 2);
  final builder = BytesBuilder();
  builder.add(<int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  builder.add(chunk('IHDR', ihdr.buffer.asUint8List()));
  return builder.toBytes();
}

void main() {
  late Directory tempDir;
  late SplashLogoService service;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('splash_section_test');
    service = const SplashLogoService();
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  Future<void> pumpSection(
    WidgetTester tester, {
    required VendorLogoInfo logo,
    bool quietSplash = false,
  }) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SplashSection(
          extractPath: tempDir.path,
          logoService: service,
          themeService: const PlymouthThemeService(),
          theme: const PlymouthThemeInfo.absent(),
          logo: logo,
          logoRevision: 0,
          quietSplashPresent: quietSplash,
          onChanged: () {},
          onStatusUpdate: (_) {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  group('SplashSection (standalone)', () {
    testWidgets('empty state shows the add button and no hint when quiet '
        'splash is present', (tester) async {
      await pumpSection(tester,
          logo: const VendorLogoInfo(present: false), quietSplash: true);

      expect(find.text('Branding'), findsOneWidget);
      expect(find.byKey(const ValueKey('splash-add-button')), findsOneWidget);
      expect(find.textContaining('quiet splash'), findsNothing);
    });

    testWidgets('shows the quiet-splash hint when the parameter is missing',
        (tester) async {
      await pumpSection(tester,
          logo: const VendorLogoInfo(present: false), quietSplash: false);

      expect(find.textContaining('quiet splash'), findsOneWidget);
    });

    testWidgets('populated state shows preview, metadata and actions',
        (tester) async {
      final extract = Directory(path.join(tempDir.path, 'extract'))
        ..createSync(recursive: true);
      final splash = Directory(path.join(extract.path, 'splash'))
        ..createSync();
      final logoFile = File(path.join(splash.path, 'vendor-logo.png'))
        ..writeAsBytesSync(_png(800, 400));
      final info = service.readLogo(extract.path);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SplashSection(
            extractPath: extract.path,
            logoService: service,
            themeService: const PlymouthThemeService(),
            theme: const PlymouthThemeInfo.absent(),
            logo: info,
            logoRevision: 0,
            quietSplashPresent: true,
            onChanged: () {},
            onStatusUpdate: (_) {},
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.byType(Image), findsOneWidget);
      expect(find.text('vendor-logo.png'), findsOneWidget);
      expect(find.textContaining('800×400'), findsOneWidget);
      expect(find.textContaining('2:1 ✓'), findsOneWidget);
      expect(find.byKey(const ValueKey('splash-remove-button')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('splash-add-button')), findsNothing);
      expect(logoFile.existsSync(), isTrue);
    });

    testWidgets('non-2:1 logo is flagged in the metadata line',
        (tester) async {
      final extract = Directory(path.join(tempDir.path, 'extract'))
        ..createSync(recursive: true);
      final splash = Directory(path.join(extract.path, 'splash'))
        ..createSync();
      File(path.join(splash.path, 'vendor-logo.png'))
          .writeAsBytesSync(_png(800, 300));
      final info = service.readLogo(extract.path);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SplashSection(
            extractPath: extract.path,
            logoService: service,
            themeService: const PlymouthThemeService(),
            theme: const PlymouthThemeInfo.absent(),
            logo: info,
            logoRevision: 0,
            quietSplashPresent: true,
            onChanged: () {},
            onStatusUpdate: (_) {},
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.textContaining('2:1 works best'), findsOneWidget);
      expect(find.textContaining('2:1 ✓'), findsNothing);
    });

    testWidgets('remove asks for confirmation and reports the removal',
        (tester) async {
      final extract = Directory(path.join(tempDir.path, 'extract'))
        ..createSync(recursive: true);
      final splash = Directory(path.join(extract.path, 'splash'))
        ..createSync();
      File(path.join(splash.path, 'vendor-logo.png'))
          .writeAsBytesSync(_png(800, 400));

      final statuses = <String>[];
      final changed = <int>[];

      // The removal performs real file I/O. Run the whole interaction in
      // a real-async zone (runAsync) so the dialog's pop and the service
      // futures can complete; pump widgets as needed to drive rebuilds.
      await tester.runAsync(() async {
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: SplashSection(
              extractPath: extract.path,
              logoService: service,
              themeService: const PlymouthThemeService(),
              theme: const PlymouthThemeInfo.absent(),
              logo: service.readLogo(extract.path),
              logoRevision: 0,
              quietSplashPresent: true,
              onChanged: () => changed.add(changed.length),
              onStatusUpdate: statuses.add,
            ),
          ),
        ));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('splash-remove-button')));
        await tester.pump();
        await tester.pump();
        expect(find.text('Remove splash logo'), findsOneWidget);

        await tester.tap(find.text('Remove'));
        // Let the dialog pop animation and the file operations finish.
        await Future<void>.delayed(const Duration(milliseconds: 400));
        await tester.pump();
        await tester.pump();
      });

      expect(changed, hasLength(1));
      expect(statuses, contains('Splash logo removed'));
      expect(service.readLogo(extract.path).present, isFalse);
    });

    testWidgets('a bumped logoRevision rebuilds the preview image',
        (tester) async {
      final extract = Directory(path.join(tempDir.path, 'extract'))
        ..createSync(recursive: true);
      final splash = Directory(path.join(extract.path, 'splash'))
        ..createSync();
      final logoFile = File(path.join(splash.path, 'vendor-logo.png'))
        ..writeAsBytesSync(_png(800, 400));

      var revision = 0;
      Widget build() => MaterialApp(
            home: Scaffold(
              body: SplashSection(
                extractPath: extract.path,
                logoService: service,
                themeService: const PlymouthThemeService(),
                theme: const PlymouthThemeInfo.absent(),
                logo: service.readLogo(extract.path),
                logoRevision: revision,
                quietSplashPresent: true,
                onChanged: () {},
                onStatusUpdate: (_) {},
              ),
            ),
          );

      await tester.pumpWidget(build());
      await tester.pumpAndSettle();

      final first = tester.widget<Image>(find.byType(Image));
      expect(first.image, isA<FileImage>());
      final firstFileImage = first.image as FileImage;
      expect(first.key, const ValueKey<int>(0));

      // Simulate what the screen does after install/replace/remove:
      // new bytes at the same path + a bumped revision.
      await tester.runAsync(() async {
        logoFile.writeAsBytesSync(_png(640, 320));
      });
      revision++;
      await tester.pumpWidget(build());
      await tester.pumpAndSettle();

      final second = tester.widget<Image>(find.byType(Image));
      // The key change forces a new Element, so the ImageProvider must be
      // a fresh instance - a cached/reused one would keep the stale bitmap.
      expect(
        identical(second.image, firstFileImage),
        isFalse,
        reason: 'preview must rebuild when the revision bumps',
      );
      expect(second.key, const ValueKey<int>(1));
      expect(
        (second.image as FileImage).file.path,
        logoFile.path,
      );
    });

    testWidgets('cancel on the confirmation dialog keeps the logo',
        (tester) async {
      final extract = Directory(path.join(tempDir.path, 'extract'))
        ..createSync(recursive: true);
      final splash = Directory(path.join(extract.path, 'splash'))
        ..createSync();
      File(path.join(splash.path, 'vendor-logo.png'))
          .writeAsBytesSync(_png(800, 400));

      var changed = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SplashSection(
            extractPath: extract.path,
            logoService: service,
            themeService: const PlymouthThemeService(),
            theme: const PlymouthThemeInfo.absent(),
            logo: service.readLogo(extract.path),
            logoRevision: 0,
            quietSplashPresent: true,
            onChanged: () => changed++,
            onStatusUpdate: (_) {},
          ),
        ),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('splash-remove-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(changed, 0);
      expect(service.readLogo(extract.path).present, isTrue);
    });
  });

  group('Plymouth theme sub-block', () {
    /// Writes a valid theme into [extract] under the fixed theme path.
    void writeTheme(String extract, {String name = 'My Theme'}) {
      final themeDir = Directory(
        path.join(extract, PlymouthThemeService.themeRelativePath),
      )..createSync(recursive: true);
      File(path.join(themeDir.path, 'vendor.plymouth')).writeAsStringSync('''
[Plymouth Theme]
Name=$name
ModuleName=script

[script]
ScriptFile=/run/mnt/gadget/splash/plymouth/themes/vendor/vendor.script
''');
      File(path.join(themeDir.path, 'vendor.script')).writeAsStringSync('');
    }

    testWidgets('empty state shows the import button and the override note',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SplashSection(
            extractPath: tempDir.path,
            logoService: service,
            themeService: const PlymouthThemeService(),
            theme: const PlymouthThemeInfo.absent(),
            logo: const VendorLogoInfo(present: false),
            logoRevision: 0,
            quietSplashPresent: true,
            onChanged: () {},
            onStatusUpdate: (_) {},
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.text('Plymouth theme'), findsOneWidget);
      expect(
        find.textContaining('Overrides the built-in splash'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('theme-import-button')),
        findsOneWidget,
      );
    });

    testWidgets('populated state shows name, file count and actions',
        (tester) async {
      final extract = Directory(path.join(tempDir.path, 'extract'))
        ..createSync(recursive: true);
      writeTheme(extract.path);
      final themeInfo = const PlymouthThemeService().readTheme(extract.path);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SplashSection(
            extractPath: extract.path,
            logoService: service,
            themeService: const PlymouthThemeService(),
            theme: themeInfo,
            logo: const VendorLogoInfo(present: false),
            logoRevision: 0,
            quietSplashPresent: true,
            onChanged: () {},
            onStatusUpdate: (_) {},
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.text('My Theme'), findsOneWidget);
      expect(find.text('2 files'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('theme-remove-button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('theme-import-button')),
        findsNothing,
      );
      // No warnings -> no error-coloured rows.
      expect(find.textContaining('vendor.plymouth'), findsNothing);
    });

    testWidgets('validation warnings are listed', (tester) async {
      final extract = Directory(path.join(tempDir.path, 'extract'))
        ..createSync(recursive: true);
      final themeDir = Directory(
        path.join(extract.path, PlymouthThemeService.themeRelativePath),
      )..createSync(recursive: true);
      // Wrong config name on purpose.
      File(path.join(themeDir.path, 'other.plymouth'))
          .writeAsStringSync('[Plymouth Theme]\nName=X\n');
      final themeInfo = const PlymouthThemeService().readTheme(extract.path);
      expect(themeInfo.warnings, isNotEmpty);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SplashSection(
            extractPath: extract.path,
            logoService: service,
            themeService: const PlymouthThemeService(),
            theme: themeInfo,
            logo: const VendorLogoInfo(present: false),
            logoRevision: 0,
            quietSplashPresent: true,
            onChanged: () {},
            onStatusUpdate: (_) {},
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.textContaining('vendor.plymouth'), findsWidgets);
    });

    testWidgets('remove asks for confirmation and reports the removal',
        (tester) async {
      final extract = Directory(path.join(tempDir.path, 'extract'))
        ..createSync(recursive: true);
      writeTheme(extract.path);

      final statuses = <String>[];
      final changed = <int>[];
      await tester.runAsync(() async {
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: SplashSection(
              extractPath: extract.path,
              logoService: service,
              themeService: const PlymouthThemeService(),
              theme: const PlymouthThemeService().readTheme(extract.path),
              logo: const VendorLogoInfo(present: false),
              logoRevision: 0,
              quietSplashPresent: true,
              onChanged: () => changed.add(changed.length),
              onStatusUpdate: statuses.add,
            ),
          ),
        ));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('theme-remove-button')));
        await tester.pump();
        await tester.pump();
        expect(find.text('Remove Plymouth theme'), findsOneWidget);

        await tester.tap(find.text('Remove'));
        await Future<void>.delayed(const Duration(milliseconds: 400));
        await tester.pump();
        await tester.pump();
      });

      expect(changed, hasLength(1));
      expect(statuses, contains('Plymouth theme removed'));
      expect(
        const PlymouthThemeService().readTheme(extract.path).present,
        isFalse,
      );
    });
  });

  group('GadgetContent integration', () {
    Future<void> pumpContent(
      WidgetTester tester, {
      required String content,
      String? extractPath,
    }) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: GadgetContent(
            content: content,
            extractPath: extractPath,
            onStatusUpdate: (_) {},
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('section appears after Boot Options when an extract path is '
        'known', (tester) async {
      await pumpContent(tester, content: _yamlWithSplashParam,
          extractPath: tempDir.path);

      expect(find.text('Branding'), findsOneWidget);
      expect(find.text('Boot Options'), findsOneWidget);
      // quiet splash is present in the document -> no hint.
      expect(find.textContaining('Add "quiet splash"'), findsNothing);
    });

    testWidgets('hint appears when the document lacks quiet splash',
        (tester) async {
      await pumpContent(tester, content: _yamlNoSplashParam,
          extractPath: tempDir.path);

      expect(find.text('Branding'), findsOneWidget);
      expect(find.textContaining('Add "quiet splash"'), findsOneWidget);
      // The hint must point at the "append" list specifically.
      expect(find.textContaining('"append"'), findsOneWidget);
    });

    testWidgets('section is hidden without an extract path', (tester) async {
      await pumpContent(tester, content: _yamlWithSplashParam);

      expect(find.text('Branding'), findsNothing);
    });

    testWidgets('separate quiet and splash entries count as present',
        (tester) async {
      // The common workflow: two separate list entries, not one string.
      const yaml = '''
volumes:
  pc:
    bootloader: grub
kernel-cmdline:
  append:
    - quiet
    - splash
''';
      await pumpContent(tester, content: yaml, extractPath: tempDir.path);

      expect(find.textContaining('Add "quiet splash"'), findsNothing);
    });

    testWidgets('only one of quiet/splash keeps the hint visible',
        (tester) async {
      const yaml = '''
volumes:
  pc:
    bootloader: grub
kernel-cmdline:
  append:
    - quiet
''';
      await pumpContent(tester, content: yaml, extractPath: tempDir.path);

      expect(find.textContaining('Add "quiet splash"'), findsOneWidget);
    });

    testWidgets('a remove entry does not count as present', (tester) async {
      const yaml = '''
volumes:
  pc:
    bootloader: grub
kernel-cmdline:
  remove:
    - quiet
    - splash
''';
      await pumpContent(tester, content: yaml, extractPath: tempDir.path);

      expect(find.textContaining('Add "quiet splash"'), findsOneWidget);
    });
  });
}