import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/theme/icons.dart';
import '../../data/backup/auto_backup.dart';
import '../../ui/widgets.dart';

/// Settings → Data: automatic daily backup into a folder you choose (or a
/// folder Pckt creates), always replacing the previous backup.
class AutoBackupTiles extends ConsumerWidget {
  const AutoBackupTiles({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(autoBackupProvider);
    final ctrl = ref.read(autoBackupProvider.notifier);
    final where = s.customFolder == null ? 'Pckt’s private folder' : s.customFolder!;
    return Column(
      children: [
        SwitchListTile(
          secondary: const Icon(PhosphorIconsRegular.archive),
          title: const Text('Automatic daily backup'),
          subtitle: Text(
            s.enabled
                ? (s.lastAt == null
                      ? 'Waiting for the first backup…'
                      : 'Last backup ${DateFormat('d MMM, h:mm a').format(s.lastAt!)}')
                : 'Saves one backup file a day and replaces the previous one',
          ),
          value: s.enabled,
          onChanged: ctrl.setEnabled,
        ),
        if (s.enabled) ...[
          SwitchListTile(
            secondary: const Icon(Icons.sync),
            title: const Text('Also after every change'),
            subtitle: const Text('Backs up shortly after a transaction is added or edited'),
            value: s.onChange,
            onChanged: ctrl.setOnChange,
          ),
          ListTile(
            leading: const Icon(Icons.folder_open),
            title: const Text('Backup folder'),
            subtitle: Text('${s.folderName} · in $where'),
            onTap: () => _folderSheet(context, ref),
          ),
          ListTile(
            leading: const Icon(PhosphorIconsRegular.downloadSimple),
            title: const Text('Back up now'),
            subtitle: Text(s.error ?? s.lastPath ?? 'Creates the backup immediately'),
            subtitleTextStyle: context.text.bodySmall?.copyWith(
              color: s.error == null ? context.colors.onSurfaceVariant : context.colors.error,
            ),
            trailing: s.running ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : null,
            onTap: s.running
                ? null
                : () async {
                    final messenger = ScaffoldMessenger.of(context);
                    final path = await ctrl.backupNow(manual: true);
                    messenger.showSnackBar(SnackBar(content: Text(path == null ? 'Backup failed' : 'Backed up to $path')));
                  },
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(72, 0, 16, 8),
            child: Text(
              s.customFolder == null || s.error != null || (s.lastPath?.contains('/Android/data/') ?? false)
                  ? 'Note: files in Pckt’s app folder are removed if you uninstall the app — export a backup occasionally to keep a copy outside. Backups are unencrypted.'
                  : 'Backup files are not encrypted and contain your messages, so keep the folder private.',
              style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _folderSheet(BuildContext context, WidgetRef ref) async {
    final ctrl = ref.read(autoBackupProvider.notifier);
    final s = ref.read(autoBackupProvider);
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(leading: const Icon(Icons.folder_open), title: const Text('Choose a folder…'), onTap: () => Navigator.pop(c, 'pick')),
            ListTile(leading: const Icon(PhosphorIconsRegular.tag), title: const Text('Name of the backup folder'), subtitle: Text(s.folderName), onTap: () => Navigator.pop(c, 'name')),
            if (s.customFolder != null)
              ListTile(leading: const Icon(PhosphorIconsRegular.arrowUUpLeft), title: const Text('Use Pckt’s private folder'), onTap: () => Navigator.pop(c, 'reset')),
          ],
        ),
      ),
    );
    if (choice == null || !context.mounted) return;
    switch (choice) {
      case 'pick':
        final path = await FilePicker.getDirectoryPath(dialogTitle: 'Where should Pckt keep the backup?');
        if (path != null) await ctrl.setFolder(path);
      case 'reset':
        await ctrl.setFolder(null);
      case 'name':
        final text = TextEditingController(text: s.folderName);
        final name = await showDialog<String>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('Backup folder name'),
            content: TextField(controller: text, autofocus: true, decoration: const InputDecoration(hintText: AutoBackupController.defaultFolderName)),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
              TextButton(onPressed: () => Navigator.pop(c, text.text), child: const Text('Save')),
            ],
          ),
        );
        text.dispose();
        if (name != null) await ctrl.setFolderName(name);
    }
  }
}
