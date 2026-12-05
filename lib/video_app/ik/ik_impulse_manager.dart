import '../../l10n/windows_music_strings.dart';
import '../../l10n/ik_strings.dart';
import '../../l10n/ik_impulse_strings.dart';

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'ik_impulse_library.dart';
import 'ik_impulse_runtime.dart';
import 'mobile/ik_mobile_scope.dart';

Future<void> showIkImpulseManager(BuildContext context) {
  if (IkMobileScope.isEnabled(context)) {
    return showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const _ImpulseManager(mobile: true),
    );
  }
  return showDialog<void>(
    context: context,
    builder: (_) =>
        const Dialog(child: SizedBox(width: 520, child: _ImpulseManager())),
  );
}

class _ImpulseManager extends ConsumerStatefulWidget {
  const _ImpulseManager({this.mobile = false});

  final bool mobile;

  @override
  ConsumerState<_ImpulseManager> createState() => _ImpulseManagerState();
}

class _ImpulseManagerState extends ConsumerState<_ImpulseManager> {
  bool _busy = false;
  bool _confirmingRemoval = false;
  bool _supportsVpf = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (!widget.mobile && Platform.isWindows) _checkVpfSupport();
  }

  Future<void> _checkVpfSupport() async {
    final supported = await ref
        .read(ikImpulseRuntimeProvider.notifier)
        .supportsVpfImports();
    if (mounted) setState(() => _supportsVpf = supported);
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error is FormatException
              ? error.message
              : error is UnsupportedError
              ? error.message
              : IkImpulseStrings.operationFailed;
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _confirmingRemoval = false;
        });
      }
    }
  }

  Future<void> _import() => _run(() async {
    final actions = ref.read(ikImpulseRuntimeProvider.notifier);
    final library = ref.read(ikImpulseLibraryProvider.notifier);
    final selection = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['wav', 'irs', if (_supportsVpf) 'vpf'],
    );
    final picked = selection?.files.single;
    if (picked == null) return;
    if (picked.path == null) {
      throw const FormatException(IkImpulseStrings.pickedFileUnavailable);
    }
    IkImportedImpulse imported;
    if (picked.name.toLowerCase().endsWith('.vpf')) {
      try {
        imported = await library.importVpfFile(
          File(picked.path!),
          picked.name,
          validate: actions.validateVpfImport,
        );
      } on VpfImportException catch (error) {
        if (error.code != 7) rethrow;
        final companion = await FilePicker.pickFiles(
          dialogTitle: IkImpulseStrings.selectPairedImpulse(picked.name),
          type: FileType.custom,
          allowedExtensions: ['wav', 'irs'],
        );
        final impulse = companion?.files.single;
        if (impulse == null) return;
        if (impulse.path == null) {
          throw const FormatException(
            IkImpulseStrings.pairedImpulseUnavailable,
          );
        }
        imported = await library.importVpfFile(
          File(picked.path!),
          picked.name,
          impulse: File(impulse.path!),
          validate: actions.validateVpfImport,
        );
      }
    } else {
      imported = await library.importFile(
        File(picked.path!),
        picked.name,
        validate: actions.validateImport,
      );
    }
    await actions.selectPreset(imported.id);
  });

  Future<void> _addKugou3d() => _run(() async {
    final actions = ref.read(ikImpulseRuntimeProvider.notifier);
    final imported = await ref
        .read(ikImpulseLibraryProvider.notifier)
        .addKugou3d(validate: actions.validateKugou3d);
    await actions.selectPreset(imported.id);
  });

  Future<void> _remove(int id) => _run(() async {
    final preset = ref.read(ikImpulseLibraryProvider).presetById(id);
    if (preset == null) return;
    _confirmingRemoval = true;
    final active = ref.read(ikImpulseRuntimeProvider).desired;
    final title = IkImpulseStrings.removeTitle(preset.name);
    final message = [
      id >= 0 ||
              ref.read(ikImpulseLibraryProvider).importedById(id)?.bundled ==
                  true
          ? IkImpulseStrings.restoreBuiltInHint
          : ref
                    .read(ikImpulseLibraryProvider)
                    .importedById(id)
                    ?.isKugouBuiltin ==
                true
          ? IkImpulseStrings.restoreKugou3dHint
          : IkImpulseStrings.removeImportedHint,
      if (active.enabled && active.presetId == id)
        IkImpulseStrings.removeActiveHint,
    ].join('\n\n');
    List<Widget> buttons(BuildContext confirmation) => [
      TextButton(
        key: const ValueKey('ik-impulse-remove-cancel'),
        onPressed: () => Navigator.pop(confirmation, false),
        child: const Text(WindowsMusicStrings.cancel),
      ),
      FilledButton(
        key: const ValueKey('ik-impulse-remove-confirm'),
        onPressed: () => Navigator.pop(confirmation, true),
        child: const Text(IkImpulseStrings.remove),
      ),
    ];
    final confirmed = widget.mobile
        ? await showModalBottomSheet<bool>(
            context: context,
            useRootNavigator: true,
            useSafeArea: true,
            isScrollControlled: true,
            showDragHandle: true,
            builder: (sheet) => SafeArea(
              top: false,
              child: SingleChildScrollView(
                key: const ValueKey('ik-impulse-remove-confirmation'),
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(title, style: Theme.of(sheet).textTheme.titleLarge),
                    const SizedBox(height: 8),
                    Text(message),
                    const SizedBox(height: 12),
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 8,
                      children: buttons(sheet),
                    ),
                  ],
                ),
              ),
            ),
          )
        : await showDialog<bool>(
            context: context,
            builder: (dialog) => AlertDialog(
              key: const ValueKey('ik-impulse-remove-confirmation'),
              title: Text(title),
              content: Text(message),
              scrollable: true,
              actions: buttons(dialog),
            ),
          );
    if (!mounted || confirmed != true) return;
    setState(() => _confirmingRemoval = false);
    final actions = ref.read(ikImpulseRuntimeProvider.notifier);
    final library = ref.read(ikImpulseLibraryProvider.notifier);
    await library.remove(id, beforeRemove: () => actions.prepareRemoval(id));
    if (!mounted) return;
    final remaining = ref.read(ikImpulseLibraryProvider).presets;
    final selectedId = ref.read(ikImpulseRuntimeProvider).desired.presetId;
    if (remaining.isNotEmpty &&
        !remaining.any((preset) => preset.id == selectedId)) {
      await actions.selectPreset(remaining.first.id);
    }
  });

  @override
  Widget build(BuildContext context) {
    final library = ref.watch(ikImpulseLibraryProvider);
    final active = ref.watch(ikImpulseRuntimeProvider).desired.presetId;
    final colors = Theme.of(context).colorScheme;
    final maxHeight = MediaQuery.sizeOf(context).height * .78;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, widget.mobile ? 0 : 12, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    IkImpulseStrings.manage,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  tooltip: IkStrings.close,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  key: const ValueKey('ik-impulse-import'),
                  onPressed: _busy ? null : _import,
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text(IkImpulseStrings.add),
                ),
                if (_supportsVpf &&
                    !library.imported.any((item) => item.isKugouBuiltin))
                  TextButton(
                    key: const ValueKey('ik-kugou-3d-add'),
                    onPressed: _busy ? null : _addKugou3d,
                    child: const Text(IkImpulseStrings.addKugou3d),
                  ),
                if (library.hasRemovedBuiltIns)
                  TextButton(
                    key: const ValueKey('ik-impulse-restore'),
                    onPressed: _busy
                        ? null
                        : () => _run(
                            ref
                                .read(ikImpulseLibraryProvider.notifier)
                                .restoreBuiltIns,
                          ),
                    child: const Text(IkImpulseStrings.restoreBuiltIn),
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                _supportsVpf
                    ? IkImpulseStrings.supportedWindowsFiles
                    : IkImpulseStrings.supportedFiles,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            if (_busy && !_confirmingRemoval)
              const LinearProgressIndicator(minHeight: 2),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(_error!, style: TextStyle(color: colors.error)),
              ),
            Flexible(
              child: library.presets.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: 24),
                      child: Text(IkImpulseStrings.emptyLibrary),
                    )
                  : ListView.separated(
                      shrinkWrap: true,
                      itemCount: library.presets.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final preset = library.presets[index];
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          minTileHeight: 52,
                          title: Text(preset.name),
                          selected: preset.id == active,
                          onTap: _busy
                              ? null
                              : () => _run(
                                  () => ref
                                      .read(ikImpulseRuntimeProvider.notifier)
                                      .selectPreset(preset.id),
                                ),
                          trailing: IconButton(
                            key: ValueKey('ik-impulse-remove-${preset.id}'),
                            tooltip: IkImpulseStrings.removeNamed(preset.name),
                            onPressed: _busy ? null : () => _remove(preset.id),
                            icon: const Icon(Icons.remove_circle_outline),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
