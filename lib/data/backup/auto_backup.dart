import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../providers.dart';
import 'data_export.dart';

/// Automatic backups: one JSON file that is replaced on every run, so the
/// folder never grows. Runs once a day (when the app is opened) and,
/// optionally, shortly after every change to your data.
class AutoBackupState {
  const AutoBackupState({
    this.enabled = false,
    this.onChange = false,
    this.customFolder,
    this.folderName = AutoBackupController.defaultFolderName,
    this.lastAt,
    this.lastPath,
    this.error,
    this.running = false,
  });

  final bool enabled;
  final bool onChange;

  /// A folder the user picked; the named backup folder is created inside it.
  final String? customFolder;
  final String folderName;
  final DateTime? lastAt;
  final String? lastPath;
  final String? error;
  final bool running;

  AutoBackupState copyWith({
    bool? enabled,
    bool? onChange,
    Object? customFolder = _keep,
    String? folderName,
    DateTime? lastAt,
    String? lastPath,
    Object? error = _keep,
    bool? running,
  }) => AutoBackupState(
    enabled: enabled ?? this.enabled,
    onChange: onChange ?? this.onChange,
    customFolder: identical(customFolder, _keep) ? this.customFolder : customFolder as String?,
    folderName: folderName ?? this.folderName,
    lastAt: lastAt ?? this.lastAt,
    lastPath: lastPath ?? this.lastPath,
    error: identical(error, _keep) ? this.error : error as String?,
    running: running ?? this.running,
  );
}

const Object _keep = Object();

class AutoBackupController extends Notifier<AutoBackupState> {
  static const defaultFolderName = 'Pckt Backup';
  static const fileName = 'pckt-auto-backup.json';
  static const _kEnabled = 'backup.auto.enabled';
  static const _kOnChange = 'backup.auto.onChange';
  static const _kFolder = 'backup.auto.folder';
  static const _kName = 'backup.auto.folderName';
  static const _kLast = 'backup.auto.lastMillis';
  static const _kLastPath = 'backup.auto.lastPath';

  Timer? _debounce;

  @override
  AutoBackupState build() {
    final db = ref.read(databaseProvider);
    // Data tables only: raw messages change in bulk during every sync.
    final sub = db
        .tableUpdates(
          TableUpdateQuery.onAllTables([
            db.transactions,
            db.accounts,
            db.categories,
            db.merchantRules,
            db.budgets,
            db.parserTemplates,
            db.txnLinks,
            db.bills,
            db.billPayments,
          ]),
        )
        .listen((_) => _changed());
    ref.onDispose(() {
      sub.cancel();
      _debounce?.cancel();
    });
    final p = ref.read(prefsProvider);
    final last = p.getInt(_kLast);
    return AutoBackupState(
      enabled: p.getBool(_kEnabled) ?? false,
      onChange: p.getBool(_kOnChange) ?? false,
      customFolder: p.getString(_kFolder),
      folderName: p.getString(_kName) ?? defaultFolderName,
      lastAt: last == null ? null : DateTime.fromMillisecondsSinceEpoch(last),
      lastPath: p.getString(_kLastPath),
    );
  }

  void _changed() {
    if (!state.enabled || !state.onChange) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 20), () => backupNow());
  }

  Future<void> setEnabled(bool on) async {
    await ref.read(prefsProvider).setBool(_kEnabled, on);
    state = state.copyWith(enabled: on, error: null);
    if (on) await backupNow();
  }

  Future<void> setOnChange(bool on) async {
    await ref.read(prefsProvider).setBool(_kOnChange, on);
    state = state.copyWith(onChange: on);
  }

  Future<void> setFolder(String? path) async {
    final p = ref.read(prefsProvider);
    path == null ? await p.remove(_kFolder) : await p.setString(_kFolder, path);
    state = state.copyWith(customFolder: path, error: null);
    if (state.enabled) await backupNow();
  }

  Future<void> setFolderName(String name) async {
    final clean = sanitizeFolderName(name);
    await ref.read(prefsProvider).setString(_kName, clean);
    state = state.copyWith(folderName: clean);
    if (state.enabled) await backupNow();
  }

  /// Safe single folder name (no slashes or odd characters).
  static String sanitizeFolderName(String s) {
    final c = s.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    return c.isEmpty || c == '.' || c == '..' ? defaultFolderName : c;
  }

  /// Daily check, called when the app opens or resumes.
  Future<void> runIfDue() async {
    if (!state.enabled) return;
    final last = state.lastAt;
    if (last != null && DateTime.now().difference(last) < const Duration(hours: 24)) return;
    await backupNow();
  }

  Future<Directory> _folder() async {
    final name = state.folderName;
    final custom = state.customFolder;
    if (custom != null) {
      try {
        final d = Directory('$custom/$name');
        await d.create(recursive: true);
        final probe = File('${d.path}/.write-test');
        await probe.writeAsString('ok', flush: true);
        await probe.delete();
        return d;
      } catch (e) {
        debugPrint('Backup folder not writable ($custom): $e');
        state = state.copyWith(
          error: 'Android blocked direct writes to that folder — saved in Pckt’s app folder instead (use Export backup to keep an off-device copy).',
        );
      }
    }
    final base = (Platform.isAndroid ? await getExternalStorageDirectory() : null) ?? await getApplicationDocumentsDirectory();
    final d = Directory('${base.path}/$name');
    await d.create(recursive: true);
    return d;
  }

  /// Writes the backup, replacing the previous one (temp file + rename, so a
  /// crash never leaves a half-written backup). Returns the file path.
  Future<String?> backupNow({bool manual = false}) async {
    if (state.running) return null;
    state = state.copyWith(running: true, error: null);
    try {
      final db = ref.read(databaseProvider);
      final dir = await _folder();
      final target = File('${dir.path}/$fileName');
      // Safety guard: never let an automatic backup overwrite a non-empty backup
      // with an empty database (e.g., right after an accidental "Reset imported data").
      if (!manual && await target.exists() && await target.length() > 512) {
        final existingTxns = await db.customSelect('SELECT COUNT(*) AS c FROM transactions').getSingle();
        if (existingTxns.read<int>('c') == 0) {
          state = state.copyWith(running: false);
          return target.path;
        }
      }
      final json = await DataExport(db).backupJson();
      final tmp = File('${dir.path}/$fileName.tmp');
      await tmp.writeAsBytes(utf8.encode(json), flush: true);
      if (await target.exists()) await target.delete();
      await tmp.rename(target.path);
      final now = DateTime.now();
      final p = ref.read(prefsProvider);
      await p.setInt(_kLast, now.millisecondsSinceEpoch);
      await p.setString(_kLastPath, target.path);
      state = state.copyWith(running: false, lastAt: now, lastPath: target.path);
      return target.path;
    } catch (e, st) {
      debugPrint('Auto backup failed: $e\n$st');
      state = state.copyWith(running: false, error: 'Backup failed: $e');
      return null;
    }
  }
}

final autoBackupProvider = NotifierProvider<AutoBackupController, AutoBackupState>(AutoBackupController.new);
