import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;
import 'package:yaru/yaru.dart';

import '../../services/splash_logo_service.dart';

/// The "Splash Screen" section card: manages the vendor logo Ubuntu Core
/// shows on boot (`splash/vendor-logo.png` in the gadget snap).
///
/// The card follows the same visual language as the other sections (tinted
/// icon chip + title, surface-filled rounded card). It offers:
///   * an "Add logo…" picker when no logo is installed (PNG only),
///   * a checkerboard preview thumbnail plus dimensions / 2:1 guidance and
///     a replace + remove action once a logo is installed,
///   * a hint when the logo will not actually be shown because the kernel
///     command line lacks `quiet splash` ([quietSplashPresent]).
///
/// All file-system work is delegated to [logoService]; the widget only
/// reports status through [onStatusUpdate] and asks the parent to refresh
/// through [onChanged].
class SplashSection extends StatefulWidget {
  /// Path of the unpacked snap directory (the parent of `meta/`).
  final String extractPath;

  /// Service performing the file-system work.
  final SplashLogoService logoService;

  /// Current logo state, owned by the parent so it survives rebuilds.
  final VendorLogoInfo logo;

  /// Bumped by the parent after every install/replace/remove. The preview
  /// image is keyed by it so new bytes at the same path bypass Flutter's
  /// per-URL image cache (a constant key + same path would keep showing
  /// the first decoded picture forever).
  final int logoRevision;

  /// True when the gadget's kernel-cmdline contains `quiet splash` (the
  /// parameter that actually enables the splash screen). Drives the hint.
  final bool quietSplashPresent;

  /// Called after a successful install or removal so the parent can re-read
  /// the logo state.
  final VoidCallback onChanged;

  /// Status line updates (same channel as the other sections).
  final ValueChanged<String> onStatusUpdate;

  const SplashSection({
    super.key,
    required this.extractPath,
    required this.logoService,
    required this.logo,
    required this.logoRevision,
    required this.quietSplashPresent,
    required this.onChanged,
    required this.onStatusUpdate,
  });

  @override
  State<SplashSection> createState() => _SplashSectionState();
}

class _SplashSectionState extends State<SplashSection> {
  bool _busy = false;

  Future<void> _pickAndInstall() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'PNG image',
            extensions: <String>['png'],
            mimeTypes: <String>['image/png'],
          ),
        ],
      );
      if (file == null) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      final info =
          await widget.logoService.installLogo(widget.extractPath, file.path);
      widget.onStatusUpdate('Splash logo added (${path.basename(file.path)})');
      widget.onChanged();
      _warnIfNotIdealRatio(info);
    } catch (e) {
      widget.onStatusUpdate('Error adding splash logo: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove() async {
    if (_busy) return;
    final confirmed = await _confirmRemove();
    if (!confirmed) return;
    if (!mounted) return;
    setState(() => _busy = true);
    try {
      await widget.logoService.removeLogo(widget.extractPath);
      widget.onStatusUpdate('Splash logo removed');
      widget.onChanged();
    } catch (e) {
      widget.onStatusUpdate('Error removing splash logo: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirmRemove() async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove splash logo'),
        content: const Text(
          'Are you sure you want to remove the vendor logo from this '
          'gadget snap?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  void _warnIfNotIdealRatio(VendorLogoInfo info) {
    if (info.present && !info.isIdealRatio) {
      widget.onStatusUpdate(
        'Note: a 2:1 aspect ratio (e.g. 800x400) works best for the '
        'splash logo.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final divider = Theme.of(context).dividerColor;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surface,
        border: Border.all(color: divider),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header: tinted icon chip + title, matching the other sections.
            Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(
                    YaruIcons.image,
                    size: 20,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    'Splash Screen',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Vendor logo shown by the boot splash screen '
              '(splash/vendor-logo.png).',
              style: TextStyle(
                fontSize: 12,
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (!widget.quietSplashPresent) ...[
              const SizedBox(height: 8),
              _QuietSplashHint(),
            ],
            const SizedBox(height: 10),
            if (widget.logo.present)
              _buildPopulated(context)
            else
              _buildEmpty(context),
          ],
        ),
      ),
    );
  }

  /// Empty state: a dashed drop-zone-style add button, like the other
  /// sections' empty states.
  Widget _buildEmpty(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return OutlinedButton.icon(
      key: const ValueKey('splash-add-button'),
      onPressed: _busy ? null : _pickAndInstall,
      icon: const Icon(YaruIcons.plus, size: 16),
      label: const Text('Add logo…'),
      style: OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        foregroundColor: scheme.onSurface,
        side: BorderSide(color: Theme.of(context).dividerColor),
      ),
    );
  }

  /// Populated state: checkerboard preview + metadata + replace/remove.
  Widget _buildPopulated(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final logo = widget.logo;
    final logoPath = logo.path;
    final file = logoPath != null ? File(logoPath) : null;
    final readable = file != null && file.existsSync();
    return Row(
      children: [
        // Preview thumbnail on a checkerboard so transparency is visible.
        Container(
          width: 96,
          height: 48,
          decoration: BoxDecoration(
            border: Border.all(color: Theme.of(context).dividerColor),
            borderRadius: BorderRadius.circular(6),
          ),
          clipBehavior: Clip.antiAlias,
          child: readable
              ? Image.file(
                  file,
                  // Keyed by the parent-bumped revision: the service
                  // evicts the path-keyed image-cache entry on every
                  // install/replace/remove, and this key forces a new
                  // ImageStream so the preview re-reads the new bytes.
                  key: ValueKey<int>(widget.logoRevision),
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const _PreviewFallback(),
                )
              : const _PreviewFallback(),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'vendor-logo.png',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
              ),
              const SizedBox(height: 2),
              Text(
                _metadataLine(logo),
                style: TextStyle(
                  fontSize: 12,
                  color: logo.isIdealRatio
                      ? scheme.onSurfaceVariant
                      : scheme.error,
                ),
              ),
            ],
          ),
        ),
        IconButton(
          key: const ValueKey('splash-replace-button'),
          tooltip: 'Replace logo',
          icon: const Icon(YaruIcons.image, size: 18),
          onPressed: _busy ? null : _pickAndInstall,
        ),
        IconButton(
          key: const ValueKey('splash-remove-button'),
          tooltip: 'Remove logo',
          icon: const Icon(Icons.delete_outline, size: 18),
          onPressed: _busy ? null : _remove,
        ),
      ],
    );
  }

  String _metadataLine(VendorLogoInfo logo) {
    final parts = <String>[];
    if (logo.width != null && logo.height != null) {
      parts.add('${logo.width}×${logo.height}');
    }
    if (logo.sizeBytes != null) {
      parts.add(_formatBytes(logo.sizeBytes!));
    }
    if (parts.isEmpty) {
      return 'Installed';
    }
    final line = parts.join(' · ');
    return logo.isIdealRatio ? '$line · 2:1 ✓' : '$line · 2:1 works best';
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(0)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// Hint shown when `quiet splash` is missing from the kernel command line:
/// the logo ships in the snap but Plymouth will not display it.
class _QuietSplashHint extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline, size: 14, color: scheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'Add "quiet splash" to the "append" list under Boot Options '
              'to display the splash screen.',
              style: TextStyle(
                fontSize: 12,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Placeholder shown when the preview image cannot be decoded.
class _PreviewFallback extends StatelessWidget {
  const _PreviewFallback();

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: const Center(
        child: Icon(Icons.image_not_supported_outlined, size: 18),
      ),
    );
  }
}