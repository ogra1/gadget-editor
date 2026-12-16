import 'dart:io';

import 'package:path/path.dart' as path;

/// Result of inspecting the Plymouth vendor theme of an unpacked gadget
/// snap.
class PlymouthThemeInfo {
  /// Const "no theme installed" value (for widget defaults).
  const PlymouthThemeInfo.absent()
      : present = false,
        themeDir = null,
        configName = null,
        themeName = null,
        scriptFile = null,
        scriptPresent = false,
        fileCount = 0,
        warnings = const [];

  PlymouthThemeInfo({
    required this.present,
    this.themeDir,
    this.configName,
    this.themeName,
    this.scriptFile,
    this.scriptPresent = false,
    this.fileCount = 0,
    this.warnings = const [],
  });

  /// A theme is present when `splash/plymouth/themes/vendor/` exists.
  final bool present;

  /// Absolute path of the theme directory (null when absent).
  final String? themeDir;

  /// Name of the config file found in the theme directory (must be
  /// `vendor.plymouth`; null when no `.plymouth` file exists).
  final String? configName;

  /// The `Name=` value from the config file, when readable.
  final String? themeName;

  /// The `ScriptFile=` value from the config file, when present.
  final String? scriptFile;

  /// True when the script file referenced by `ScriptFile` exists inside
  /// the theme directory (resolved against the theme dir for relative
  /// values; absolute values are checked as-is).
  final bool scriptPresent;

  /// Number of files inside the theme directory (recursive).
  final int fileCount;

  /// Human-readable validation warnings (wrong config name, missing
  /// script, wrong path prefix, ...). Empty when the theme looks sound.
  final List<String> warnings;
}

/// Thrown when a Plymouth theme cannot be imported or removed.
class PlymouthThemeException implements Exception {
  PlymouthThemeException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Manages the replacement Plymouth theme of an unpacked gadget snap.
///
/// Ubuntu Core only supports Plymouth's Scripts plugin. A custom theme
/// lives at `splash/plymouth/themes/vendor/` in the gadget snap root and
/// must contain a `vendor.plymouth` config file pointing at a `.script`
/// file. Paths inside the config must use the `/run/mnt/gadget/` prefix
/// (the gadget is mounted there in the initramfs; the
/// `/snap/gadget-snap/current/` prefix is NOT mounted when Plymouth
/// starts, so themes using it never display).
///
/// Because `bin/snap_pack` copies the unpacked tree recursively, anything
/// placed here ships in the packed `.snap` automatically.
class PlymouthThemeService {
  const PlymouthThemeService();

  /// The fixed theme directory relative to the snap root.
  /// (Plain string literal: `path.join` is not a const expression.)
  static const String themeRelativePath =
      'splash/plymouth/themes/vendor';

  /// The config file name Ubuntu Core requires inside the theme dir.
  static const String configFileName = 'vendor.plymouth';

  /// The path prefix config files must use (initramfs mount point).
  static const String requiredPathPrefix = '/run/mnt/gadget/';

  /// Reads the theme state of the unpacked snap at [extractPath]. Never
  /// throws: a missing directory simply reports `present: false`.
  PlymouthThemeInfo readTheme(String extractPath) {
    final themeDir = Directory(path.join(extractPath, themeRelativePath));
    if (!themeDir.existsSync()) {
      return const PlymouthThemeInfo.absent();
    }

    final warnings = <String>[];

    // Config file: Ubuntu Core requires it to be named vendor.plymouth
    // (directly in the theme dir). Other names are accepted for
    // inspection but flagged, since Plymouth would not pick them up.
    final configFile = File(path.join(themeDir.path, configFileName));
    String? configName;
    String? themeName;
    String? scriptFile;
    Map<String, String> parsed = const {};
    if (configFile.existsSync()) {
      configName = configFileName;
      parsed = _parseIni(configFile);
      themeName = parsed['Name'];
      scriptFile = parsed['ScriptFile'];
    } else {
      // Look for a .plymouth file one level down (e.g. a bundle that
      // nests everything in a vendor/ subdir) or any other name.
      final nested = _findNestedConfig(themeDir);
      final alternatives = themeDir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.plymouth'))
          .toList();
      if (nested != null) {
        configName = path.relative(nested.path, from: themeDir.path);
        parsed = _parseIni(nested);
        themeName = parsed['Name'];
        scriptFile = parsed['ScriptFile'];
        warnings.add(
          'Config file is at "$configName" but Ubuntu Core expects it '
          'directly in the theme directory as "$configFileName".',
        );
      } else if (alternatives.isNotEmpty) {
        warnings.add(
          'Config file must be named "$configFileName" '
          '(found ${alternatives.map((f) => path.basename(f.path)).join(', ')}).',
        );
      } else {
        warnings.add('No .plymouth configuration file found.');
      }
    }

    // ModuleName must be "script" (Ubuntu Core only supports the Scripts
    // plugin).
    if (configName != null) {
      final moduleName = parsed['ModuleName'];
      if (moduleName != null && moduleName != 'script') {
        warnings.add(
          'ModuleName must be "script" (found "$moduleName"); '
          'Ubuntu Core only supports the Scripts plugin.',
        );
      }
    }

    // ScriptFile: must exist and use the initramfs path prefix.
    var scriptPresent = false;
    if (scriptFile != null && scriptFile.isNotEmpty) {
      if (!scriptFile.startsWith(requiredPathPrefix)) {
        warnings.add(
          'ScriptFile/ImageDir paths must start with "$requiredPathPrefix" '
          '(the initramfs mount); "$scriptFile" will not be found at boot.',
        );
      }
      // Resolve the runtime path onto the on-disk layout: the
      // /run/mnt/gadget/splash/... prefix maps onto the snap's splash/,
      // i.e. onto the theme directory itself.
      final relative = scriptFile.replaceFirst(
        RegExp('^${RegExp.escape(requiredPathPrefix)}splash/plymouth/themes/vendor/?'),
        '',
      );
      final candidate = File(path.join(themeDir.path, relative));
      // Fallback: relative to the config file's own directory (handles
      // nested bundles like vendor/vendor.plymouth + vendor/x.script).
      final configDir = configName != null
          ? path.dirname(path.join(themeDir.path, configName))
          : themeDir.path;
      scriptPresent = candidate.existsSync() ||
          File(path.join(configDir, relative)).existsSync();
      if (!scriptPresent) {
        warnings.add('ScriptFile "$scriptFile" does not exist in the theme.');
      }
    } else if (configFile.existsSync()) {
      warnings.add('Config file has no ScriptFile entry.');
    }

    // File count (recursive) for the UI.
    var fileCount = 0;
    try {
      for (final entity in themeDir.listSync(recursive: true)) {
        if (entity is File) fileCount++;
      }
    } catch (_) {
      // Best-effort only.
    }

    return PlymouthThemeInfo(
      present: true,
      themeDir: themeDir.path,
      configName: configName,
      themeName: themeName,
      scriptFile: scriptFile,
      scriptPresent: scriptPresent,
      fileCount: fileCount,
      warnings: warnings,
    );
  }

  /// Imports the theme directory at [sourceDir] into the unpacked snap at
  /// [extractPath], replacing any previous theme.
  ///
  /// Validates that [sourceDir] contains a `vendor.plymouth` config file
  /// before touching the extraction directory. The whole directory is
  /// copied recursively (scripts, images, fonts).
  Future<PlymouthThemeInfo> importTheme(
    String extractPath,
    String sourceDir,
  ) async {
    final source = Directory(sourceDir);
    if (!source.existsSync()) {
      throw PlymouthThemeException('Directory not found: $sourceDir');
    }
    // The theme root is either [sourceDir] itself or the single
    // subdirectory that contains the vendor.plymouth config (a common
    // bundle layout: <bundle>/vendor/vendor.plymouth).
    final themeRoot = _resolveThemeRoot(source);
    if (themeRoot == null) {
      throw PlymouthThemeException(
        'No Plymouth theme found: the directory (or one of its '
        'subdirectories) must contain a "$configFileName" file.',
      );
    }

    final target = Directory(path.join(extractPath, themeRelativePath));
    // Replace any previous theme.
    if (target.existsSync()) {
      await target.delete(recursive: true);
    }
    await target.create(recursive: true);
    await _copyDirectory(themeRoot, target);
    return readTheme(extractPath);
  }

  /// Returns the directory holding the theme config: [source] itself when
  /// it contains `vendor.plymouth`, otherwise the first subdirectory that
  /// does (depth-first, deterministic order). Null when nowhere to be
  /// found.
  Directory? _resolveThemeRoot(Directory source) {
    if (File(path.join(source.path, configFileName)).existsSync()) {
      return source;
    }
    final children = source
        .listSync()
        .whereType<Directory>()
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final child in children) {
      if (File(path.join(child.path, configFileName)).existsSync()) {
        return child;
      }
    }
    return null;
  }

  /// Finds a `vendor.plymouth` nested at most one level below [themeDir]
  /// (for the readTheme warning path).
  File? _findNestedConfig(Directory themeDir) {
    try {
      for (final child in themeDir.listSync().whereType<Directory>()) {
        final candidate = File(path.join(child.path, configFileName));
        if (candidate.existsSync()) {
          return candidate;
        }
      }
    } catch (_) {
      // Unreadable directory: no nested config.
    }
    return null;
  }

  /// Removes the Plymouth theme (and prunes `splash/plymouth/...` parent
  /// directories that become empty). Returns false when no theme was
  /// installed.
  Future<bool> removeTheme(String extractPath) async {
    final themeDir = Directory(path.join(extractPath, themeRelativePath));
    if (!themeDir.existsSync()) {
      return false;
    }
    await themeDir.delete(recursive: true);

    // Tidy up: prune now-empty ancestors up to (but not including) the
    // splash/ directory itself, which may still hold vendor-logo.png.
    var dir = themeDir.parent;
    final stop = Directory(path.join(extractPath, 'splash'));
    while (dir.existsSync() &&
        dir.path != stop.path &&
        dir.path.startsWith(stop.path)) {
      final entries = await dir.list().toList();
      if (entries.isNotEmpty) break;
      await dir.delete();
      dir = dir.parent;
    }
    return true;
  }

  /// Recursively copies [source] into [target].
  Future<void> _copyDirectory(Directory source, Directory target) async {
    await for (final entity in source.list(recursive: false)) {
      final name = path.basename(entity.path);
      final dest = path.join(target.path, name);
      if (entity is Directory) {
        await _copyDirectory(entity, Directory(dest));
      } else if (entity is File) {
        await entity.copy(dest);
      }
    }
  }

  /// Minimal INI reader for the subset the Plymouth config uses:
  /// `[section]` headers and `Key=Value` pairs. Returns the flattened
  /// key/value map (section-qualified keys are stored as `Key` within
  /// each section; duplicates keep the first value).
  Map<String, String> _parseIni(File file) {
    final result = <String, String>{};
    try {
      for (final line in file.readAsLinesSync()) {
        final trimmed = line.trim();
        if (trimmed.isEmpty || trimmed.startsWith('#') || trimmed.startsWith(';')) {
          continue;
        }
        if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
          continue; // Section headers are irrelevant for our checks.
        }
        final eq = trimmed.indexOf('=');
        if (eq <= 0) continue;
        final key = trimmed.substring(0, eq).trim();
        final value = trimmed.substring(eq + 1).trim();
        result.putIfAbsent(key, () => value);
      }
    } catch (_) {
      // Unreadable config: report as-is, warnings handle the rest.
    }
    return result;
  }
}