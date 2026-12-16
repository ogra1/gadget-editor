import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gadget_editor/services/plymouth_theme_service.dart';
import 'package:path/path.dart' as path;

/// A minimal but valid vendor theme directory on disk.
Directory _makeSourceTheme(Directory parent, {String dirName = 'mytheme'}) {
  final dir = Directory(path.join(parent.path, dirName))..createSync();
  File(path.join(dir.path, 'vendor.plymouth')).writeAsStringSync('''
[Plymouth Theme]
Name=My Vendor Theme
Description=A custom splash screen for Ubuntu Core
ModuleName=script

[script]
ImageDir=/run/mnt/gadget/splash/plymouth/themes/vendor
ScriptFile=/run/mnt/gadget/splash/plymouth/themes/vendor/vendor.script
''');
  File(path.join(dir.path, 'vendor.script')).writeAsStringSync('''
// Minimal Plymouth script.
logo = Image("logo.png");
''');
  File(path.join(dir.path, 'logo.png')).writeAsBytesSync(
    List.filled(64, 0),
  );
  return dir;
}

void main() {
  late Directory tempDir;
  late PlymouthThemeService service;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('plymouth_test');
    service = const PlymouthThemeService();
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  /// Creates the extract dir and returns its path.
  String makeExtract() {
    final dir = Directory(path.join(tempDir.path, 'extract'))
      ..createSync(recursive: true);
    return dir.path;
  }

  group('readTheme', () {
    test('reports absent when no theme directory exists', () {
      final info = service.readTheme(makeExtract());
      expect(info.present, isFalse);
      expect(info.warnings, isEmpty);
    });

    test('reads a valid theme without warnings', () {
      final extract = makeExtract();
      final source = _makeSourceTheme(tempDir);
      // Install via importTheme to also cover the copy path.
      // (Synchronous readTheme check through a manual layout instead.)
      final themeDir = Directory(
        path.join(extract, PlymouthThemeService.themeRelativePath),
      )..createSync(recursive: true);
      source.listSync(recursive: true).forEach((e) {
        if (e is File) {
          final rel = path.relative(e.path, from: source.path);
          final target = File(path.join(themeDir.path, rel));
          target.parent.createSync(recursive: true);
          e.copySync(target.path);
        }
      });

      final info = service.readTheme(extract);
      expect(info.present, isTrue);
      expect(info.configName, 'vendor.plymouth');
      expect(info.themeName, 'My Vendor Theme');
      expect(info.scriptPresent, isTrue);
      expect(info.fileCount, 3);
      expect(info.warnings, isEmpty);
    });

    test('reads a nested bundle layout (vendor/vendor.plymouth)', () {
      final extract = makeExtract();
      // Bundle layout: <extract>/splash/plymouth/themes/vendor/
      //                  vendor/vendor.plymouth + vendor/vendor.script
      final bundle = Directory(
        path.join(extract, PlymouthThemeService.themeRelativePath, 'vendor'),
      )..createSync(recursive: true);
      File(path.join(bundle.path, 'vendor.plymouth')).writeAsStringSync('''
[Plymouth Theme]
Name=Nested Theme
ModuleName=script

[script]
ScriptFile=/run/mnt/gadget/splash/plymouth/themes/vendor/vendor.script
''');
      File(path.join(bundle.path, 'vendor.script')).writeAsStringSync('');

      final info = service.readTheme(extract);
      expect(info.present, isTrue);
      expect(info.themeName, 'Nested Theme');
      expect(info.scriptPresent, isTrue);
      // Flagged, but still inspected.
      expect(
        info.warnings.any((w) => w.contains('vendor.plymouth')),
        isTrue,
      );
    });

    test('warns when the config file has the wrong name', () {
      final extract = makeExtract();
      final themeDir = Directory(
        path.join(extract, PlymouthThemeService.themeRelativePath),
      )..createSync(recursive: true);
      File(path.join(themeDir.path, 'mytheme.plymouth'))
          .writeAsStringSync('[Plymouth Theme]\nName=X\n');

      final info = service.readTheme(extract);
      expect(info.present, isTrue);
      expect(
        info.warnings.any((w) => w.contains('vendor.plymouth')),
        isTrue,
      );
    });

    test('warns when no .plymouth file exists at all', () {
      final extract = makeExtract();
      Directory(path.join(extract, PlymouthThemeService.themeRelativePath))
          .createSync(recursive: true);

      final info = service.readTheme(extract);
      expect(info.warnings.any((w) => w.contains('No .plymouth')), isTrue);
    });

    test('warns about a non-script ModuleName', () {
      final extract = makeExtract();
      final themeDir = Directory(
        path.join(extract, PlymouthThemeService.themeRelativePath),
      )..createSync(recursive: true);
      File(path.join(themeDir.path, 'vendor.plymouth')).writeAsStringSync('''
[Plymouth Theme]
Name=X
ModuleName=thrue
''');

      final info = service.readTheme(extract);
      expect(
        info.warnings.any((w) => w.contains('ModuleName')),
        isTrue,
      );
    });

    test('warns about a wrong path prefix in ScriptFile', () {
      final extract = makeExtract();
      final themeDir = Directory(
        path.join(extract, PlymouthThemeService.themeRelativePath),
      )..createSync(recursive: true);
      File(path.join(themeDir.path, 'vendor.plymouth')).writeAsStringSync('''
[Plymouth Theme]
Name=X
ModuleName=script

[script]
ScriptFile=/snap/gadget-snap/current/splash/plymouth/themes/vendor/vendor.script
''');
      File(path.join(themeDir.path, 'vendor.script')).writeAsStringSync('');

      final info = service.readTheme(extract);
      expect(
        info.warnings.any((w) => w.contains('/run/mnt/gadget/')),
        isTrue,
      );
    });

    test('warns when ScriptFile does not exist', () {
      final extract = makeExtract();
      final themeDir = Directory(
        path.join(extract, PlymouthThemeService.themeRelativePath),
      )..createSync(recursive: true);
      File(path.join(themeDir.path, 'vendor.plymouth')).writeAsStringSync('''
[Plymouth Theme]
Name=X
ModuleName=script

[script]
ScriptFile=/run/mnt/gadget/splash/plymouth/themes/vendor/missing.script
''');

      final info = service.readTheme(extract);
      expect(
        info.warnings.any((w) => w.contains('does not exist')),
        isTrue,
      );
      expect(info.scriptPresent, isFalse);
    });
  });

  group('importTheme', () {
    test('copies the whole theme directory recursively', () async {
      final extract = makeExtract();
      final source = _makeSourceTheme(tempDir);

      final info = await service.importTheme(extract, source.path);

      expect(info.present, isTrue);
      expect(info.themeName, 'My Vendor Theme');
      expect(info.scriptPresent, isTrue);
      expect(info.fileCount, 3);
      expect(info.warnings, isEmpty);
      // Nested layout check.
      expect(
        File(path.join(
          extract,
          PlymouthThemeService.themeRelativePath,
          'vendor.script',
        )).existsSync(),
        isTrue,
      );
    });

    test('replaces a previously imported theme', () async {
      final extract = makeExtract();
      await service.importTheme(extract, _makeSourceTheme(tempDir).path);

      final second = _makeSourceTheme(tempDir, dirName: 'second');
      // The helper copies logo.png in; drop it so the second theme has
      // exactly two files and the count proves the old tree is gone.
      File(path.join(second.path, 'logo.png')).deleteSync();
      File(path.join(second.path, 'vendor.plymouth')).writeAsStringSync('''
[Plymouth Theme]
Name=Second Theme
ModuleName=script

[script]
ScriptFile=/run/mnt/gadget/splash/plymouth/themes/vendor/vendor.script
''');
      File(path.join(second.path, 'vendor.script')).writeAsStringSync('');

      final info = await service.importTheme(extract, second.path);
      expect(info.themeName, 'Second Theme');
      // The old theme's files must be gone: only the new dir's two files.
      expect(info.fileCount, 2);
      expect(
        File(path.join(
          extract,
          PlymouthThemeService.themeRelativePath,
          'logo.png',
        )).existsSync(),
        isFalse,
      );
    });

    test('imports a nested bundle layout', () async {
      final extract = makeExtract();
      // Bundle: <tmp>/bundle/vendor/{vendor.plymouth, vendor.script}
      final bundle = Directory(path.join(tempDir.path, 'bundle'))
        ..createSync();
      final vendor = Directory(path.join(bundle.path, 'vendor'))
        ..createSync();
      File(path.join(vendor.path, 'vendor.plymouth')).writeAsStringSync('''
[Plymouth Theme]
Name=Bundled Theme
ModuleName=script

[script]
ScriptFile=/run/mnt/gadget/splash/plymouth/themes/vendor/vendor.script
''');
      File(path.join(vendor.path, 'vendor.script')).writeAsStringSync('');

      final info = await service.importTheme(extract, bundle.path);

      expect(info.present, isTrue);
      expect(info.themeName, 'Bundled Theme');
      // The vendor/ subdir contents were promoted to the theme root.
      expect(
        File(path.join(
          extract,
          PlymouthThemeService.themeRelativePath,
          'vendor.script',
        )).existsSync(),
        isTrue,
      );
    });

    test('rejects a directory without any theme config', () async {
      final extract = makeExtract();
      final bare = Directory(path.join(tempDir.path, 'bare2'))
        ..createSync();
      Directory(path.join(bare.path, 'subdir')).createSync();
      expect(
        () => service.importTheme(extract, bare.path),
        throwsA(isA<PlymouthThemeException>()),
      );
    });

    test('rejects a missing directory', () async {
      final extract = makeExtract();
      expect(
        () => service.importTheme(extract, '${tempDir.path}/nope'),
        throwsA(isA<PlymouthThemeException>()),
      );
    });

    test('rejects a directory without vendor.plymouth', () async {
      final extract = makeExtract();
      final bare = Directory(path.join(tempDir.path, 'bare'))
        ..createSync();
      File(path.join(bare.path, 'vendor.script')).writeAsStringSync('');
      expect(
        () => service.importTheme(extract, bare.path),
        throwsA(isA<PlymouthThemeException>()),
      );
      // Nothing was written.
      expect(
        Directory(path.join(extract, PlymouthThemeService.themeRelativePath))
            .existsSync(),
        isFalse,
      );
    });
  });

  group('removeTheme', () {
    test('deletes the theme and prunes emptied parent directories', () async {
      final extract = makeExtract();
      await service.importTheme(extract, _makeSourceTheme(tempDir).path);

      final removed = await service.removeTheme(extract);

      expect(removed, isTrue);
      expect(service.readTheme(extract).present, isFalse);
      // The whole splash/plymouth tree is gone.
      expect(
        Directory(path.join(extract, 'splash', 'plymouth')).existsSync(),
        isFalse,
      );
    });

    test('keeps splash/ when it still holds the vendor logo', () async {
      final extract = makeExtract();
      await service.importTheme(extract, _makeSourceTheme(tempDir).path);
      final splash = Directory(path.join(extract, 'splash'))
        ..createSync(recursive: true);
      File(path.join(splash.path, 'vendor-logo.png'))
          .writeAsBytesSync(List.filled(8, 0));

      await service.removeTheme(extract);

      expect(splash.existsSync(), isTrue);
      expect(
        File(path.join(splash.path, 'vendor-logo.png')).existsSync(),
        isTrue,
      );
      expect(
        Directory(path.join(extract, 'splash', 'plymouth')).existsSync(),
        isFalse,
      );
    });

    test('returns false when no theme is installed', () async {
      final extract = makeExtract();
      expect(await service.removeTheme(extract), isFalse);
    });
  });
}