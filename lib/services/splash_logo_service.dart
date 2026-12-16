import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:path/path.dart' as path;

/// Result of inspecting the vendor logo of an unpacked gadget snap.
class VendorLogoInfo {
  const VendorLogoInfo({
    required this.present,
    this.path,
    this.width,
    this.height,
    this.sizeBytes,
  });

  /// A logo is absent when [present] is false.
  final bool present;

  /// Absolute path of `splash/vendor-logo.png` (null when absent).
  final String? path;

  /// Pixel width (null when the image could not be decoded).
  final int? width;

  /// Pixel height (null when the image could not be decoded).
  final int? height;

  /// File size in bytes (null when absent).
  final int? sizeBytes;

  /// True when the image decodes and its aspect ratio is exactly 2:1 —
  /// the shape Ubuntu Core's Plymouth splash scales best.
  bool get isIdealRatio =>
      width != null && height != null && height! > 0 && width == height! * 2;
}

/// Thrown when a vendor logo cannot be installed or removed.
class SplashLogoException implements Exception {
  SplashLogoException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Manages the vendor splash logo of an unpacked gadget snap.
///
/// Ubuntu Core shows a boot splash screen when the kernel command line
/// carries `quiet splash`. The image it displays is `splash/vendor-logo.png`
/// at the root of the gadget snap (a PNG, 2:1 aspect ratio works best, e.g.
/// 800x400). Because `bin/snap_pack` copies the unpacked tree recursively,
/// anything placed here ships in the packed `.snap` automatically.
class SplashLogoService {
  const SplashLogoService();

  /// The fixed file name Ubuntu Core looks for.
  static const String logoFileName = 'vendor-logo.png';

  /// Reads the logo state of the unpacked snap at [extractPath]. Never
  /// throws: a missing directory or an undecodable image simply reports
  /// `present: false` / null dimensions.
  VendorLogoInfo readLogo(String extractPath) {
    final file = File(path.join(extractPath, 'splash', logoFileName));
    if (!file.existsSync()) {
      return const VendorLogoInfo(present: false);
    }
    int? width;
    int? height;
    try {
      final dims = _pngDimensions(file);
      width = dims.$1;
      height = dims.$2;
    } catch (_) {
      // Not a decodable PNG — still report it as present; the UI warns.
    }
    int? sizeBytes;
    try {
      sizeBytes = file.lengthSync();
    } catch (_) {
      // Length is best-effort only.
    }
    return VendorLogoInfo(
      present: true,
      path: file.path,
      width: width,
      height: height,
      sizeBytes: sizeBytes,
    );
  }

  /// Installs [sourcePath] as the vendor logo of the unpacked snap at
  /// [extractPath], replacing any previous logo.
  ///
  /// Validates that the source exists and is a PNG (by magic bytes) before
  /// touching the extraction directory. After writing, the target path is
  /// evicted from Flutter's image cache: the cache is keyed by path, so
  /// without eviction the preview would keep showing the previously
  /// decoded picture at the same path.
  Future<VendorLogoInfo> installLogo(
    String extractPath,
    String sourcePath,
  ) async {
    final source = File(sourcePath);
    if (!source.existsSync()) {
      throw SplashLogoException('File not found: $sourcePath');
    }
    if (!_isPng(source)) {
      throw SplashLogoException(
        'The splash logo must be a PNG image (vendor-logo.png).',
      );
    }
    final splashDir = Directory(path.join(extractPath, 'splash'));
    await splashDir.create(recursive: true);
    final target = File(path.join(splashDir.path, logoFileName));
    await source.copy(target.path);
    evictCachedLogo(target);
    return readLogo(extractPath);
  }

  /// Removes the vendor logo (and the `splash/` directory when it becomes
  /// empty). Returns false when no logo was installed.
  Future<bool> removeLogo(String extractPath) async {
    final splashDir = Directory(path.join(extractPath, 'splash'));
    final file = File(path.join(splashDir.path, logoFileName));
    if (!file.existsSync()) {
      return false;
    }
    await file.delete();
    evictCachedLogo(file);
    // Tidy up: drop the directory when nothing else lives in it.
    try {
      if (await splashDir.list().isEmpty) {
        await splashDir.delete();
      }
    } catch (_) {
      // Leaving an empty splash/ behind is harmless.
    }
    return true;
  }

  /// Drops any cached decode of [logoFile] from Flutter's image cache.
  ///
  /// [ImageCache] is keyed by the provider's URL — for [FileImage] that is
  /// the file path — so replacing the bytes at `splash/vendor-logo.png`
  /// would otherwise keep serving the old bitmap. Evicting the path forces
  /// the next load to re-read and re-decode the file.
  void evictCachedLogo(File logoFile) {
    // PaintingBinding.instance is non-nullable but throws when no binding
    // was initialized (pure-Dart service tests). Guard via runZoned-free
    // try/catch on the accessor itself.
    try {
      imageCache.evict(FileImage(logoFile));
    } catch (_) {
      // No binding in this context (e.g. headless service test); the UI
      // always runs with the Flutter binding installed.
    }
  }

  /// True when [file] starts with the PNG magic bytes.
  bool _isPng(File file) {
    try {
      final raf = file.openSync();
      try {
        final header = raf.readSync(8);
        const pngMagic = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
        for (var i = 0; i < pngMagic.length; i++) {
          if (i >= header.length || header[i] != pngMagic[i]) {
            return false;
          }
        }
        return true;
      } finally {
        raf.closeSync();
      }
    } catch (_) {
      return false;
    }
  }

  /// Decodes the pixel dimensions from a PNG's IHDR chunk without any
  /// image-decoding dependency. Throws [SplashLogoException] when the file
  /// is not a valid PNG.
  (int, int) _pngDimensions(File file) {
    final raf = file.openSync();
    try {
      final header = raf.readSync(8);
      const pngMagic = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
      for (var i = 0; i < pngMagic.length; i++) {
        if (i >= header.length || header[i] != pngMagic[i]) {
          throw SplashLogoException('Not a valid PNG image.');
        }
      }
      // First chunk must be IHDR: length(4) + 'IHDR'(4) + width(4) + height(4).
      final ihdr = raf.readSync(25);
      if (ihdr.length < 25) {
        throw SplashLogoException('Truncated PNG image.');
      }
      final chunkType = String.fromCharCodes(ihdr.sublist(4, 8));
      if (chunkType != 'IHDR') {
        throw SplashLogoException('PNG is missing its IHDR chunk.');
      }
      final width = ByteData.sublistView(ihdr, 8, 12).getUint32(0);
      final height = ByteData.sublistView(ihdr, 12, 16).getUint32(0);
      if (width == 0 || height == 0) {
        throw SplashLogoException('PNG has zero dimensions.');
      }
      return (width, height);
    } finally {
      raf.closeSync();
    }
  }
}