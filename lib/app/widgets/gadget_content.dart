import 'package:flutter/material.dart';

import 'package:gadget_editor/services/gadget_yaml_service.dart';
import 'package:gadget_editor/services/prepare_device_hook_service.dart';

import 'api_key_section.dart';
import 'gadget_section.dart';
import 'gadget_volumes.dart';
import 'simple_connections_editor.dart';
import 'simple_defaults_editor.dart';
import 'simple_kernel_cmdline_editor.dart';
import 'simple_slots_editor.dart';
import 'splash_section.dart';

import '../../services/plymouth_theme_service.dart';
import '../../services/splash_logo_service.dart';

/// Displays the content of a gadget.yaml.
///
/// The widget is a pure viewer: it renders the sections of the current
/// document and forwards user actions (delete, add) to the [GadgetYaml]
/// service, which performs the format-preserving YAML edits on disk.
///
/// Delete callbacks from the section widgets are section-aware:
///   * Defaults      -> (data, keyIndex)          key = defaults[keyIndex]
///   * Connections   -> (data, listIndex)
///   * Boot Options  -> (data, (section, index))  section in allow/append/remove
class GadgetContent extends StatefulWidget {
  final String? content;
  final String? filePath;

  /// Path to `meta/snap.yaml` – the file carrying `hooks.prepare-device`
  /// (the store API key). Distinct from [filePath], which is `gadget.yaml`.
  final String? snapFilePath;

  /// Directory of the unpacked snap (parent of `meta/`). Required for the
  /// Splash Screen section, which manages `splash/vendor-logo.png` there.
  final String? extractPath;

  /// Current vendor splash logo state (owned by the parent screen).
  final VendorLogoInfo splashLogo;

  /// Bumped by the parent after every logo install/replace/remove; keys
  /// the preview image so replaced files are re-decoded (see
  /// [SplashSection.logoRevision]).
  final int splashLogoRevision;

  /// Service performing the splash logo file-system work.
  final SplashLogoService splashLogoService;

  /// Service managing the replacement Plymouth theme.
  final PlymouthThemeService plymouthThemeService;

  /// Current Plymouth theme state (owned by the parent screen).
  final PlymouthThemeInfo plymouthTheme;

  /// Called after the splash logo was installed or removed.
  final VoidCallback? onSplashLogoChanged;
  final Function(String)? onContentChanged; // Add callback for content changes
  final Function(String) onStatusUpdate; // Add status update callback

  const GadgetContent({
    super.key,
    required this.content,
    this.filePath,
    this.snapFilePath,
    this.extractPath,
    this.splashLogo = const VendorLogoInfo(present: false),
    this.splashLogoRevision = 0,
    this.splashLogoService = const SplashLogoService(),
    this.plymouthThemeService = const PlymouthThemeService(),
    this.plymouthTheme = const PlymouthThemeInfo.absent(),
    this.onSplashLogoChanged,
    this.onContentChanged,
    required this.onStatusUpdate,
  });

  @override
  State<GadgetContent> createState() => _GadgetContentState();
}

class _GadgetContentState extends State<GadgetContent> {
  /// Creates/ensures the prepare-device hook script next to snap.yaml.
  final PrepareDeviceHookService _hookService = PrepareDeviceHookService();
  Map<String, dynamic> _yamlData = const {};
  String _error = '';

  @override
  void initState() {
    super.initState();
    // The first build may already carry content (e.g. right after a
    // download), so parse eagerly; didUpdateWidget covers later changes.
    _parseContent();
  }

  @override
  void didUpdateWidget(covariant GadgetContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    // When widget updates with new content, re-parse it
    if (widget.content != oldWidget.content) {
      _parseContent();
    }
  }

  void _parseContent() {
    // Handle null or empty content
    if (widget.content == null || widget.content!.isEmpty) {
      setState(() {
        _error = 'No gadget content to display';
      });
      return;
    }

    try {
      final yaml = GadgetYaml.fromContent(widget.content!);
      // The display widgets are written against YamlMap/YamlList types, so
      // hand them the shallow view (String keys, Yaml values).
      _yamlData = yaml.view();
      _error = '';
    } catch (e) {
      setState(() {
        _error = 'Error parsing YAML: $e';
        _yamlData = const {};
      });
      return;
    }
    if (mounted) setState(() {});
  }

  // Re-read the backing file and refresh the rendered sections.
  void _refreshContentFromFile() {
    final filePath = widget.filePath;
    if (filePath == null) {
      _parseContent();
      return;
    }
    try {
      final yaml = GadgetYaml.fromFile(filePath);
      widget.onContentChanged?.call(yaml.toYaml());
      _yamlData = yaml.view();
      _error = '';
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Error reading file: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error.isNotEmpty) {
      return Center(
        child: Text(_error),
      );
    }

    // If we have no data but no error, show empty state
    if (_yamlData.isEmpty) {
      return const Center(
        child: Text('No gadget content to display'),
      );
    }

    final volumes = _yamlData['volumes'];
    final defaults = _yamlData['defaults'];
    final connections = _yamlData['connections'];
    final kernelCmdline = _yamlData['kernel-cmdline'];
    final extras = <String, dynamic>{};
    final mainKeys = [
      'volumes',
      'schema',
      'bootloader',
      'defaults',
      'connections',
      'kernel-cmdline'
    ];
    for (var key in _yamlData.keys) {
      if (!mainKeys.contains(key)) {
        extras[key] = _yamlData[key];
      }
    }

    return SingleChildScrollView(
      // No bottom inset: the last section card should run up to the footer
      // (the outer pane already dropped its bottom padding too).
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Volumes Section
          GadgetVolumesSection(
            volumes: volumes,
            filePath: widget.filePath,
            refreshCallback: _refreshContentFromFile,
            onStatusUpdate: widget.onStatusUpdate,
          ),
          const SizedBox(height: 16),

          // Defaults Section
          GadgetSection(
            title: 'Defaults',
            data: defaults,
            onEdit: () {
              _showEditorDialog(context, 'Defaults', defaults, (data) {
                // Refresh the content after saving
                _refreshContentFromFile();
              });
            },
            onDeleteEntry: (data, path) {
              _deleteDefaultEntry(data, path);
            },
          ),
          const SizedBox(height: 16),

          // Connections Section
          GadgetSection(
            title: 'Connections',
            data: connections,
            onEdit: () {
              _showEditorDialog(context, 'Connections', connections, (data) {
                // Refresh the content after saving
                _refreshContentFromFile();
              });
            },
            onDelete: (data, index) {
              _deleteConnection(data, index);
            },
          ),
          const SizedBox(height: 16),

          // Kernel Cmdline Section
          GadgetSection(
            title: 'Boot Options',
            data: kernelCmdline,
            onEdit: () {
              _showEditorDialog(context, 'Boot Options', kernelCmdline, (data) {
                // Refresh the content after saving
                _refreshContentFromFile();
              });
            },
            onDelete: (data, index) {
              _deleteKernelCmdline(data, index);
            },
          ),
          const SizedBox(height: 16),

          // Splash Screen section: the vendor logo Ubuntu Core shows on
          // boot (splash/vendor-logo.png in the unpacked snap). Placed
          // right after Boot Options because the logo only displays when
          // the kernel command line carries `quiet splash`.
          if (widget.extractPath != null) ...[
            SplashSection(
              extractPath: widget.extractPath!,
              logoService: widget.splashLogoService,
              themeService: widget.plymouthThemeService,
              theme: widget.plymouthTheme,
              logo: widget.splashLogo,
              logoRevision: widget.splashLogoRevision,
              quietSplashPresent: _hasQuietSplash(kernelCmdline),
              onChanged: () => widget.onSplashLogoChanged?.call(),
              onStatusUpdate: widget.onStatusUpdate,
            ),
            const SizedBox(height: 16),
          ],

          // Slots Section (snap.yaml, not gadget.yaml). Slots are interface
          // declarations of the gadget snap itself, so the section only
          // appears once a snap.yaml is available (it is, for every
          // downloaded or locally loaded gadget).
          if (widget.snapFilePath != null) ...[
            GadgetSection(
              title: 'Slots',
              data: _slotsNode(),
              onEdit: () {
                SimpleSlotsEditor.show(
                  context,
                  snapFilePath: widget.snapFilePath,
                  onSaved: _refreshContentFromFile,
                  onStatusUpdate: widget.onStatusUpdate,
                );
              },
              onEditEntry: (data, name) {
                SimpleSlotsEditor.show(
                  context,
                  snapFilePath: widget.snapFilePath,
                  onSaved: _refreshContentFromFile,
                  onStatusUpdate: widget.onStatusUpdate,
                  name: name.toString(),
                  initialAttributes: (data is Map && data[name] is Map)
                      ? Map<String, dynamic>.from(data[name] as Map)
                      : null,
                );
              },
              onDelete: (data, index) {
                _deleteSlot(data, index);
              },
            ),
            const SizedBox(height: 16),
          ],

          // Show the Extras section whenever the document has keys the editor
          // does not have a dedicated section for. It is not architecture-
          // dependent.
          if (extras.isNotEmpty)
            GadgetSection(
              title: 'Extras (unknown keys)',
              data: extras,
            ),
          const SizedBox(height: 16),

          // Store API Key (MODEL_APIKEY for the prepare-device hook). Always
          // shown for a loaded gadget; a single scalar, so it is edited inline
          // rather than through a dialog.
          ApiKeySection(
            currentKey: _currentApiKey(),
            onSave: _saveApiKey,
          ),
        ],
      ),
    );
  }

  /// Removes a single setting from a snap ID's defaults. [path] is
  /// `[rootKey, entryKey]` (or deeper for list items: `[rootKey, index]`).
  ///
  /// Only top-level settings under a snap ID are deletable this way; the
  /// card's own trash icon removes the whole snap-ID block.
  void _deleteDefaultEntry(dynamic data, Object? pathArg) {
    final path = pathArg is List ? pathArg : <Object?>[];
    if (path.length < 2) {
      _status('Error deleting default: unknown position');
      return;
    }
    final snapId = path[0]?.toString() ?? '';
    // List items pass their int index straight through; map keys are
    // YamlNodes that stringify to their key text.
    final entry = path[1] is int ? path[1] : path[1]?.toString() ?? '';
    _mutate(
      (yaml) => yaml.removeDefaultEntry(snapId, entry),
      'Default setting deleted successfully',
      'Error deleting default: ',
    );
  }

  /// Removes the [index]th entry of the top-level connections list.
  void _deleteConnection(dynamic data, Object? index) {
    if (index is! int) {
      _status('Error deleting connection: unknown position');
      return;
    }
    if (data is! List || index < 0 || index >= data.length) {
      _status('Error deleting connection: no entry at index $index');
      return;
    }
    _mutate(
      (yaml) => yaml.removeConnection(index),
      'Connection deleted successfully',
      'Error deleting connection: ',
    );
  }

  /// Removes one kernel-cmdline entry. The section widget reports the item
  /// as (section, index) so the right list is targeted.
  void _deleteKernelCmdline(dynamic data, Object? index) {
    if (index is! List ||
        index.length != 2 ||
        index[0] is! String ||
        index[1] is! int) {
      _status('Error deleting kernel parameter: unknown position');
      return;
    }
    final section = index[0] as String;
    final itemIndex = index[1] as int;
    _mutate(
      (yaml) => yaml.removeKernelCmdlineItem(section, itemIndex),
      'Kernel parameter deleted successfully',
      'Error deleting kernel parameter: ',
    );
  }

  /// Removes the slot [index] (the slot name reported by the card) from
  /// `meta/snap.yaml`.
  void _deleteSlot(dynamic data, Object? index) {
    final name = index?.toString();
    if (name == null || name.isEmpty) {
      _status('Error deleting slot: unknown position');
      return;
    }
    _mutate(
      (yaml) => yaml.removeSlot(name),
      'Slot deleted successfully',
      'Error deleting slot: ',
      filePathOverride: widget.snapFilePath,
    );
  }

  /// The `slots` node of `meta/snap.yaml`, or `null` when the section is
  /// absent or the snap.yaml cannot be read (the section then renders its
  /// empty state).
  dynamic _slotsNode() {
    final path = widget.snapFilePath;
    if (path == null) return null;
    try {
      final yaml = GadgetYaml.fromFile(path);
      return yaml.nodeAt(const ['slots']);
    } catch (_) {
      return null;
    }
  }

  /// Runs [edit] against a fresh [GadgetYaml] loaded from the backing file,
  /// persists it and refreshes the rendered content. All error reporting and
  /// the read-edit-write ritual lives here so the individual delete
  /// handlers only describe *what* to change.
  /// True when the gadget's `kernel-cmdline` enables the Plymouth boot
  /// splash screen, i.e. BOTH the `quiet` and `splash` kernel parameters
  /// are present in the `allow` or `append` lists (`remove` entries never
  /// count).
  ///
  /// The common workflow adds them as two separate list entries
  /// (`- quiet` and `- splash`), so detection works on whitespace-
  /// separated TOKENS, not on the literal string "quiet splash": each
  /// list item is split on whitespace and every token is collected.
  /// Handles both the list form (`append: [quiet, splash]`) and the
  /// single-string form (`append: "quiet splash"`).
  bool _hasQuietSplash(dynamic kernelCmdline) {
    if (kernelCmdline is! Map) return false;
    final tokens = <String>{};
    for (final section in const ['allow', 'append']) {
      final value = kernelCmdline[section];
      if (value == null) continue;
      final items = value is List ? value : <dynamic>[value];
      for (final item in items) {
        tokens.addAll(item.toString().split(RegExp(r'\s+')));
      }
    }
    return tokens.contains('quiet') && tokens.contains('splash');
  }

  void _mutate(
    void Function(GadgetYaml yaml) edit,
    String successMessage,
    String errorPrefix, {
    String? filePathOverride,
  }) {
    final filePath = filePathOverride ?? widget.filePath;
    if (filePath == null) {
      _status('$errorPrefix no file loaded');
      return;
    }
    try {
      final yaml = GadgetYaml.fromFile(filePath);
      edit(yaml);
      yaml.save();
      _status(successMessage);
      _refreshContentFromFile();
    } on GadgetYamlException catch (e) {
      _status('$errorPrefix${e.message}');
    } catch (e) {
      _status('$errorPrefix$e');
    }
  }

  /// The current value of the store API key, read from `meta/snap.yaml`
  /// (`hooks.prepare-device.environment.MODEL_APIKEY`), or `''` when absent
  /// or when no snap.yaml path is available.
  String _currentApiKey() {
    final path = widget.snapFilePath;
    if (path == null) return '';
    try {
      return GadgetYaml.fromFile(path).getApiKey() ?? '';
    } catch (_) {
      return '';
    }
  }

  /// Persists a new store API key in `meta/snap.yaml` through the
  /// [GadgetYaml] service (the key lives in snap.yaml, not gadget.yaml).
  void _saveApiKey(String key) {
    final path = widget.snapFilePath;
    if (path == null) {
      _status('Error saving store key: no snap.yaml loaded');
      return;
    }
    try {
      final yaml = GadgetYaml.fromFile(path);
      yaml.setApiKey(key);
      yaml.save();

      // A non-empty key means the device will call home on first boot, so the
      // prepare-device hook must exist to consume MODEL_APIKEY. It is only
      // created when missing (never overwritten) and only when a key is set,
      // so clearing the key does not conjure a hook.
      if (key.isNotEmpty) {
        _hookService.ensureScript(path);
      }
      _status('Store key saved');
    } on GadgetYamlException catch (e) {
      _status('Error saving store key: ${e.message}');
    } on PrepareDeviceHookException catch (e) {
      _status('Error saving store key: ${e.message}');
    } catch (e) {
      _status('Error saving store key: $e');
    }
  }

  void _status(String message) => widget.onStatusUpdate(message);

  void _showEditorDialog(BuildContext context, String title, dynamic data,
      Function(dynamic) onSave) {
    Widget editorWidget;

    switch (title) {
      case 'Defaults':
        editorWidget = SimpleDefaultsEditor(
          defaults: data,
          filePath: widget.filePath,
          onSave: (updatedData) {
            Navigator.of(context).pop();
            // Refresh the content after saving
            _refreshContentFromFile();
            onSave(updatedData);
          },
          onCancel: () {
            Navigator.of(context).pop();
          },
          onStatusUpdate: widget.onStatusUpdate,
        );
        break;
      case 'Connections':
        editorWidget = SimpleConnectionsEditor(
          connections: data,
          filePath: widget.filePath,
          onSave: (updatedData) {
            Navigator.of(context).pop();
            // Refresh the content after saving
            _refreshContentFromFile();
            onSave(updatedData);
          },
          onCancel: () {
            Navigator.of(context).pop();
          },
          onStatusUpdate: widget.onStatusUpdate,
        );
        break;
      case 'Boot Options':
        editorWidget = SimpleKernelCmdlineEditor(
          kernelCmdline: data,
          filePath: widget.filePath,
          onSave: (updatedData) {
            Navigator.of(context).pop();
            // Refresh the content after saving
            _refreshContentFromFile();
            onSave(updatedData);
          },
          onCancel: () {
            Navigator.of(context).pop();
          },
          onStatusUpdate: widget.onStatusUpdate,
        );
        break;
      default:
        editorWidget = const Padding(
          padding: EdgeInsets.all(16),
          child: Text('Editor for this section is not implemented yet.'),
        );
    }

    // Make dialogs fit content size with 50% width instead of 80%
    double dialogWidth = MediaQuery.of(context).size.width * 0.5;

    showDialog(
      context: context,
      builder: (BuildContext context) {
        // Change the dialog title to be singular
        String singularTitle = title;
        if (title == 'Connections') {
          singularTitle = 'Connection';
        }
        // Special handling for defaults editor caption
        if (title == 'Defaults') {
          return AlertDialog(
            title: const Text('Add new Configuration for Snap'),
            content: SizedBox(
              width: dialogWidth,
              child: SingleChildScrollView(
                child: editorWidget,
              ),
            ),
          );
        }
        if (title == 'Boot Options') {
          singularTitle = 'Boot Option';
        }
        return AlertDialog(
          title: Text('Add new $singularTitle'),
          content: SizedBox(
            width: dialogWidth,
            child: SingleChildScrollView(
              child: editorWidget,
            ),
          ),
        );
      },
    );
  }
}
