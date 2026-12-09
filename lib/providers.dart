import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/format.dart';
import 'core/notifications.dart';
import 'core/secrets.dart';
import 'core/txn_notifier.dart';
import 'data/db/database.dart';
import 'ingestion/ingestion_service.dart';
import 'ingestion/parser/email_parser.dart';
import 'ingestion/parser/parsed_txn.dart';
import 'ingestion/parser/sms_parser.dart';
import 'ingestion/share/share_intake.dart';
import 'ingestion/sms/live_sms.dart';
import 'ingestion/sms/sms_source.dart';

// ------------------------------------------------------------------ infra

final prefsProvider = Provider<SharedPreferences>((ref) => throw UnimplementedError('overridden in main'));

final databaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

const smsParserVersion = 4;

/// Notifications for transactions the app adds by itself.
final txnNotificationsProvider = Provider((ref) => LocalNotifications());

final ingestionProvider = Provider((ref) {
  final home = ref.watch(homeCurrencyProvider);
  final db = ref.watch(databaseProvider);
  return IngestionService(
    db,
    homeCurrency: home,
    parsers: {SourceKind.email: EmailParser(sms: SmsParser(home: home))},
    onAdded: (ids) async {
      // While Pckt is on screen the snackbar already says it.
      if (_appOnScreen()) return;
      await TxnAddedNotifier(
        db: db,
        notifications: ref.read(txnNotificationsProvider),
        prefs: ref.read(prefsProvider),
      ).notify(ids);
    },
  );
});

bool _appOnScreen() {
  try {
    return WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  } catch (_) {
    return false; // no binding (unit tests)
  }
}
final smsSourceProvider = Provider((ref) => SmsSource());
final secretStoreProvider = Provider((ref) => SecretStore());

// --------------------------------------------------------------- settings

abstract final class PrefKeys {
  static const onboarded = 'onboarded';
  static const smsEnabled = 'sms.enabled';
  static const smsLastSync = 'sms.lastSyncMillis';
  static const smsImportFrom = 'sms.importFromMillis';
  static const smsParserVersion = 'sms.parserVersion';

  /// Written natively by SmsAlertReceiver.kt when a new SMS arrives while
  /// the app is in the background (`flutter.sms.pendingRealtimeMillis`).
  static const smsPendingRealtime = 'sms.pendingRealtimeMillis';

  /// "Add transactions instantly": a bank SMS is read and added the moment it
  /// arrives, even with the app closed. Read natively by SmsAlertReceiver.kt as
  /// `flutter.sms.alerts` — keep the name in sync. Missing = on.
  static const smsAlerts = 'sms.alerts';
  static const themeMode = 'themeMode';

  /// ISO 4217 code. Read natively by SmsAlertReceiver.kt as
  /// `flutter.currency.home` — keep the name in sync.
  static const homeCurrency = 'currency.home';

  /// Set once the messages v1.0's parser skipped (foreign amounts, mostly)
  /// have been re-read with the current rules.
  static const skippedReparsed = 'sms.skippedReparsed';

  /// Set once account balances have been read out of already-stored messages.
  static const balancesBackfilled = 'sms.balancesBackfilled';
}

/// The home currency: totals, budgets and the assistant use it, and amounts
/// that name no currency are read as it. Installs from before currencies
/// existed keep INR; a new install starts from the device locale and the
/// user confirms it during onboarding.
class HomeCurrencyNotifier extends Notifier<String> {
  @override
  String build() {
    final prefs = ref.read(prefsProvider);
    final stored = prefs.getString(PrefKeys.homeCurrency);
    final String code;
    if (stored != null && isSupportedCurrency(stored)) {
      code = stored;
    } else if (prefs.getBool(PrefKeys.onboarded) ?? false) {
      code = 'INR';
      prefs.setString(PrefKeys.homeCurrency, code);
    } else {
      code = defaultCurrencyForLocale(PlatformDispatcher.instance.locale.toString());
    }
    Currencies.home = code;
    return code;
  }

  Future<void> set(String code) async {
    if (!isSupportedCurrency(code)) throw ArgumentError('Unsupported currency $code');
    await ref.read(prefsProvider).setString(PrefKeys.homeCurrency, code);
    Currencies.home = code;
    state = code;
  }
}

final homeCurrencyProvider = NotifierProvider<HomeCurrencyNotifier, String>(HomeCurrencyNotifier.new);

class ThemeModeNotifier extends Notifier<ThemeMode> {
  @override
  ThemeMode build() => ThemeMode.values[ref.read(prefsProvider).getInt(PrefKeys.themeMode) ?? ThemeMode.dark.index];

  void set(ThemeMode mode) {
    ref.read(prefsProvider).setInt(PrefKeys.themeMode, mode.index);
    state = mode;
  }
}

final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(ThemeModeNotifier.new);

class OnboardedNotifier extends Notifier<bool> {
  @override
  bool build() => ref.read(prefsProvider).getBool(PrefKeys.onboarded) ?? false;

  void complete() {
    final prefs = ref.read(prefsProvider);
    // Pin the currency picked (or defaulted) during onboarding.
    prefs.setString(PrefKeys.homeCurrency, ref.read(homeCurrencyProvider));
    prefs.setBool(PrefKeys.onboarded, true);
    state = true;
  }
}

final onboardedProvider = NotifierProvider<OnboardedNotifier, bool>(OnboardedNotifier.new);

// -------------------------------------------------------------- SMS sync

class SmsSyncState {
  const SmsSyncState({this.running = false, this.lastSync, this.lastReport, this.error, this.enabled = false});

  final bool running;
  final bool enabled;
  final DateTime? lastSync;
  final IngestReport? lastReport;
  final String? error;

  SmsSyncState copyWith({bool? running, bool? enabled, DateTime? lastSync, IngestReport? lastReport, String? error}) =>
      SmsSyncState(
        running: running ?? this.running,
        enabled: enabled ?? this.enabled,
        lastSync: lastSync ?? this.lastSync,
        lastReport: lastReport ?? this.lastReport,
        error: error,
      );
}

class SmsSyncController extends Notifier<SmsSyncState> {
  SharedPreferences get _prefs => ref.read(prefsProvider);

  @override
  SmsSyncState build() {
    final last = _prefs.getInt(PrefKeys.smsLastSync);
    return SmsSyncState(
      enabled: _prefs.getBool(PrefKeys.smsEnabled) ?? false,
      lastSync: last == null ? null : DateTime.fromMillisecondsSinceEpoch(last),
    );
  }

  /// Asks for permission and optionally imports the last [months] of messages.
  /// Pass [months] < 0 ("From now on") to connect SMS for future incoming
  /// transactions without scanning past inbox history.
  Future<bool> connect({int months = 6}) async {
    final sms = ref.read(smsSourceProvider);
    if (!sms.isSupported) {
      state = state.copyWith(error: 'SMS access is only available on Android');
      return false;
    }
    if (!await sms.requestPermission()) {
      state = state.copyWith(error: 'SMS permission was denied');
      return false;
    }
    if ((_prefs.getBool(PrefKeys.smsAlerts) ?? true) || (_prefs.getBool(TxnNotifyPrefs.added) ?? true)) {
      await sms.requestNotifications();
    }
    final now = DateTime.now();
    final from = months < 0 ? now : _fromMonths(months);
    await _prefs.setBool(PrefKeys.smsEnabled, true);
    await _prefs.setInt(PrefKeys.smsImportFrom, from.millisecondsSinceEpoch);
    // Persist the sync marker immediately so opening the app later NEVER
    // re-scans the initial setup period.
    await _prefs.setInt(PrefKeys.smsLastSync, now.millisecondsSinceEpoch);
    await _prefs.setInt(PrefKeys.smsParserVersion, smsParserVersion);
    await _prefs.setBool(PrefKeys.skippedReparsed, true);
    await _prefs.setBool(PrefKeys.balancesBackfilled, true);
    state = state.copyWith(enabled: true, lastSync: now);
    if (months >= 0) {
      await scanPeriod(from: from);
    }
    return true;
  }

  /// [months] ago; 0 means every message on the phone; < 0 means from right now.
  DateTime _fromMonths(int months) => months < 0
      ? DateTime.now()
      : months == 0
      ? DateTime.fromMillisecondsSinceEpoch(0)
      : DateTime(DateTime.now().year, DateTime.now().month - months, DateTime.now().day);

  /// Where the scan currently starts (null = all messages / not set).
  DateTime? get scanFrom {
    final v = _prefs.getInt(PrefKeys.smsImportFrom);
    return v == null || v <= 0 ? null : DateTime.fromMillisecondsSinceEpoch(v);
  }

  /// Explicit manual scan triggered by the user in Settings → Scan period.
  /// Pass [months] < 0 to only read new messages from now on.
  Future<IngestReport?> rescan({required int months}) async {
    if (!state.enabled) return null;
    final now = DateTime.now();
    final from = _fromMonths(months);
    await _prefs.setInt(PrefKeys.smsImportFrom, from.millisecondsSinceEpoch);
    await _prefs.setInt(PrefKeys.smsLastSync, now.millisecondsSinceEpoch);
    state = state.copyWith(lastSync: now);
    if (months < 0) return IngestReport();
    return scanPeriod(from: from);
  }

  /// Pull-to-refresh: reads ONLY the newest messages (today and yesterday)
  /// and advances the sync marker. Never re-reads historical scan periods.
  Future<IngestReport?> refreshLatest() async {
    if (state.running || !state.enabled) return null;
    final sms = ref.read(smsSourceProvider);
    if (!await sms.hasPermission()) {
      state = state.copyWith(error: 'SMS permission missing — reconnect in Settings');
      return null;
    }
    state = state.copyWith(running: true);
    try {
      final now = DateTime.now();
      final floor = DateTime(now.year, now.month, now.day).subtract(const Duration(days: 1));
      final last = _prefs.getInt(PrefKeys.smsLastSync);
      var since = last == null ? floor : DateTime.fromMillisecondsSinceEpoch(last).subtract(const Duration(hours: 2));
      if (since.isBefore(floor)) since = floor;
      await _prefs.setInt(PrefKeys.smsLastSync, now.millisecondsSinceEpoch);
      final report = await ref.read(ingestionProvider).ingest(await sms.readSince(since));
      state = state.copyWith(running: false, lastSync: now, lastReport: report);
      return report;
    } catch (e, st) {
      debugPrint('SMS refresh failed: $e\n$st');
      state = state.copyWith(running: false, error: 'Refresh failed: $e');
      return null;
    }
  }

  /// Dry-run scan of a chosen period: reads SMS from the inbox and returns the
  /// parsed preview list WITHOUT importing anything into the database yet.
  Future<List<ScanPreviewItem>?> previewScanPeriod({required DateTime from, DateTime? to, bool latest = false}) async {
    if (state.running || !state.enabled) return null;
    final sms = ref.read(smsSourceProvider);
    if (!await sms.hasPermission()) {
      state = state.copyWith(error: 'SMS permission was revoked');
      return null;
    }
    state = state.copyWith(running: true);
    try {
      final now = DateTime.now();
      var start = from;
      if (latest) {
        final floor = DateTime(now.year, now.month, now.day).subtract(const Duration(days: 1));
        final last = _prefs.getInt(PrefKeys.smsLastSync);
        start = last == null ? floor : DateTime.fromMillisecondsSinceEpoch(last).subtract(const Duration(hours: 2));
        if (start.isBefore(floor)) start = floor;
      }
      var messages = await sms.readSince(start);
      if (to != null) {
        final end = DateTime(to.year, to.month, to.day).add(const Duration(days: 1));
        messages = messages.where((m) => m.receivedAt.isBefore(end)).toList();
      }
      final items = await ref.read(ingestionProvider).preview(messages);
      state = state.copyWith(running: false);
      return items;
    } catch (e, st) {
      debugPrint('SMS preview scan failed: $e\n$st');
      state = state.copyWith(running: false, error: 'Preview scan failed: $e');
      return null;
    }
  }

  /// Imports only the SMS items the user explicitly confirmed in the preview sheet.
  Future<IngestReport?> importPreviewed(List<RawInput> selected) async {
    if (state.running || !state.enabled) return null;
    state = state.copyWith(running: true);
    try {
      final now = DateTime.now();
      await _prefs.setInt(PrefKeys.smsLastSync, now.millisecondsSinceEpoch);
      final report = await ref.read(ingestionProvider).ingest(selected);
      state = state.copyWith(running: false, lastSync: now, lastReport: report);
      return report;
    } catch (e, st) {
      debugPrint('SMS confirmed import failed: $e\n$st');
      state = state.copyWith(running: false, error: 'Import failed: $e');
      return null;
    }
  }

  /// One-off manual scan of a chosen period (top-right Scan button on Home).
  /// Messages already read are skipped, so this only adds what was missed.
  Future<IngestReport?> scanPeriod({required DateTime from, DateTime? to}) async {
    if (state.running || !state.enabled) return null;
    final sms = ref.read(smsSourceProvider);
    if (!await sms.hasPermission()) {
      state = state.copyWith(error: 'SMS permission missing — reconnect in Settings');
      return null;
    }
    state = state.copyWith(running: true);
    try {
      final now = DateTime.now();
      await _prefs.setInt(PrefKeys.smsLastSync, now.millisecondsSinceEpoch);
      var messages = await sms.readSince(from);
      if (to != null) {
        final end = DateTime(to.year, to.month, to.day).add(const Duration(days: 1));
        messages = [for (final m in messages) if (m.receivedAt.isBefore(end)) m];
      }
      final report = await ref.read(ingestionProvider).ingest(messages);
      // Messages that were skipped earlier may match a template taught since.
      await ref.read(ingestionProvider).applyTemplatesToStored();
      state = state.copyWith(running: false, lastSync: now, lastReport: report);
      return report;
    } catch (e, st) {
      debugPrint('SMS period scan failed: $e\n$st');
      state = state.copyWith(running: false, error: 'Scan failed: $e');
      return null;
    }
  }

  Future<void> disconnect() async {
    await _prefs.setBool(PrefKeys.smsEnabled, false);
    state = state.copyWith(enabled: false);
  }

  /// Lightweight check on app open / resume: ONLY picks up brand-new incoming
  /// SMS messages that arrived since the app was last open.
  ///
  /// It NEVER scans `smsImportFrom` (the 1-month / 6-month setup period),
  /// NEVER wipes or resets the database, and if `smsLastSync` was not set
  /// (e.g. after "Reset imported data" or migrating), it pins `smsLastSync`
  /// to `now` immediately so historical messages are never auto-imported.
  Future<IngestReport?> pickupIncomingSms() async {
    if (state.running || !state.enabled) return null;
    final sms = ref.read(smsSourceProvider);
    if (!await sms.hasPermission()) {
      state = state.copyWith(error: 'SMS permission missing — reconnect in Settings');
      return null;
    }
    state = state.copyWith(running: true);
    try {
      await _prefs.reloadQuietly();
      final started = DateTime.now();
      final last = _prefs.getInt(PrefKeys.smsLastSync);
      final pendingRealtime = _prefs.getInt(PrefKeys.smsPendingRealtime);
      await _prefs.setInt(PrefKeys.smsLastSync, started.millisecondsSinceEpoch);
      await _prefs.setInt(PrefKeys.smsParserVersion, smsParserVersion);
      if (pendingRealtime != null) {
        await _prefs.remove(PrefKeys.smsPendingRealtime);
      }

      // If there was no previous sync marker and no real-time SMS arrived while
      // closed, do NOT scan historical inbox messages on app open.
      if (last == null && pendingRealtime == null) {
        state = state.copyWith(running: false, lastSync: started);
        return null;
      }

      DateTime since;
      if (pendingRealtime != null && (last == null || pendingRealtime < last)) {
        since = DateTime.fromMillisecondsSinceEpoch(pendingRealtime).subtract(const Duration(minutes: 2));
      } else {
        since = DateTime.fromMillisecondsSinceEpoch(last!).subtract(const Duration(minutes: 2));
      }
      // Never look back more than 7 days on automatic incoming pickup;
      // older history is only scanned when the user presses Scan.
      final maxLookback = started.subtract(const Duration(days: 7));
      if (since.isBefore(maxLookback)) since = maxLookback;

      final messages = await sms.readSince(since);
      final report = await ref.read(ingestionProvider).ingest(messages);
      final finished = DateTime.now();
      await _prefs.setInt(PrefKeys.smsLastSync, finished.millisecondsSinceEpoch);
      state = state.copyWith(running: false, lastSync: finished, lastReport: report);
      return report;
    } catch (e, st) {
      debugPrint('SMS incoming pickup failed: $e\n$st');
      state = state.copyWith(running: false, error: 'Sync failed: $e');
      return null;
    }
  }

  /// A bank SMS just arrived (SmsAlertReceiver.kt told us). Waits for it to
  /// show up in the inbox (Android writes it a moment after the broadcast),
  /// then runs the normal ingest so the transaction is added immediately and
  /// the "Expense added" notification is posted.
  ///
  /// Used by the open app (`pckt/live`) and by the headless engine that runs
  /// when the app is closed. Reading from the inbox, never from the broadcast
  /// text, means the message has its real id and can never be added twice.
  Future<IngestReport?> pickupLive(List<LiveSmsHint> hints, {Duration retryDelay = const Duration(milliseconds: 1200)}) async {
    if (!(_prefs.getBool(PrefKeys.smsEnabled) ?? false)) return null;
    final sms = ref.read(smsSourceProvider);
    if (!await sms.hasPermission()) return null;
    // A scan the user started may be in flight; wait for it (briefly).
    for (var i = 0; i < 50 && state.running; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (state.running) return null;
    state = state.copyWith(running: true);
    try {
      await _prefs.reloadQuietly();
      final started = DateTime.now();
      final last = _prefs.getInt(PrefKeys.smsLastSync);
      final pending = _prefs.getInt(PrefKeys.smsPendingRealtime);
      final marks = <int>[
        ?last,
        ?pending,
        for (final h in hints) h.at.millisecondsSinceEpoch,
      ];
      var since = marks.isEmpty
          ? started.subtract(const Duration(minutes: 10))
          : DateTime.fromMillisecondsSinceEpoch(marks.reduce((a, b) => a < b ? a : b)).subtract(const Duration(minutes: 5));
      final maxLookback = started.subtract(const Duration(days: 7));
      if (since.isBefore(maxLookback)) since = maxLookback;

      bool complete(List<RawInput> inbox) {
        final keys = {for (final m in inbox) LiveSmsHint.normalize(m.body)};
        return hints.every((h) => keys.contains(h.key));
      }

      var messages = await sms.readSince(since);
      for (var attempt = 0; attempt < 3 && hints.isNotEmpty && !complete(messages); attempt++) {
        await Future<void>.delayed(retryDelay);
        messages = await sms.readSince(since);
      }
      final report = await ref.read(ingestionProvider).ingest(messages);
      final finished = DateTime.now();
      await _prefs.setInt(PrefKeys.smsLastSync, finished.millisecondsSinceEpoch);
      await _prefs.setInt(PrefKeys.smsParserVersion, smsParserVersion);
      // Keep the marker if the inbox never showed the message: the next app
      // open then looks for it again.
      if (complete(messages)) await _prefs.remove(PrefKeys.smsPendingRealtime);
      state = state.copyWith(running: false, lastSync: finished, lastReport: report);
      return report;
    } catch (e, st) {
      debugPrint('Live SMS pickup failed: $e\n$st');
      state = state.copyWith(running: false);
      return null;
    }
  }

  /// Kept as an alias for [pickupIncomingSms] so nothing ever triggers an
  /// unintended historical scan.
  Future<IngestReport?> sync() => pickupIncomingSms();
}

extension on SharedPreferences {
  Future<void> reloadQuietly() async {
    try {
      await reload();
    } catch (_) {}
  }
}

final smsSyncProvider = NotifierProvider<SmsSyncController, SmsSyncState>(SmsSyncController.new);

/// "Add transactions instantly": incoming bank SMS are read and added the
/// moment they arrive, even with the app closed. The native receiver checks the
/// pref itself, so this only stores the choice and asks for the permissions it
/// needs.
class SmsAlertsController extends Notifier<bool> {
  @override
  bool build() => ref.read(prefsProvider).getBool(PrefKeys.smsAlerts) ?? true;

  Future<void> set(bool on) async {
    await ref.read(prefsProvider).setBool(PrefKeys.smsAlerts, on);
    state = on;
    if (!on) return;
    final sms = ref.read(smsSourceProvider);
    // Same permission group as READ_SMS, so this is normally granted silently.
    if (!await sms.hasReceivePermission()) await sms.requestPermission();
    await sms.requestNotifications();
  }

  /// Users who connected SMS before alerts existed have READ_SMS but not
  /// RECEIVE_SMS; grant it (silently, same group) and ask for notifications,
  /// once.
  Future<void> ensurePermission() async {
    final prefs = ref.read(prefsProvider);
    if (!state || !(prefs.getBool(PrefKeys.smsEnabled) ?? false) || (prefs.getBool(_asked) ?? false)) return;
    final sms = ref.read(smsSourceProvider);
    if (!sms.isSupported) return;
    final needReceive = !await sms.hasReceivePermission();
    final needNotify = !await sms.notificationsAllowed();
    if (!needReceive && !needNotify) return;
    await prefs.setBool(_asked, true);
    if (needReceive) await sms.requestPermission();
    if (needNotify) await sms.requestNotifications();
  }

  static const _asked = 'sms.alertsPermissionAsked';
}

/// "Notify me when a transaction is added" (expense, income or transfer).
class TxnAddedAlertsController extends Notifier<bool> {
  @override
  bool build() => ref.read(prefsProvider).getBool(TxnNotifyPrefs.added) ?? true;

  Future<void> set(bool on) async {
    await ref.read(prefsProvider).setBool(TxnNotifyPrefs.added, on);
    state = on;
    if (on) await ref.read(txnNotificationsProvider).requestPermission();
  }
}

final txnAddedAlertsProvider = NotifierProvider<TxnAddedAlertsController, bool>(TxnAddedAlertsController.new);

final smsAlertsProvider = NotifierProvider<SmsAlertsController, bool>(SmsAlertsController.new);

// ------------------------------------------------- share / shortcut intake

/// Ingests text shared to Pckt (share sheet, pckt://ingest links) through
/// the normal pipeline. State is the latest outcome, for a snackbar.
class ShareIntakeController extends Notifier<ShareOutcome?> {
  bool _busy = false;

  @override
  ShareOutcome? build() {
    final sub = IncomingShares.instance.onPending.listen((_) => _process());
    ref.onDispose(sub.cancel);
    Future.microtask(_process);
    return null;
  }

  Future<void> _process() async {
    if (_busy) return;
    _busy = true;
    try {
      while (IncomingShares.instance.hasPending) {
        for (final s in IncomingShares.instance.drain()) {
          try {
            state = await ingestShared(ref.read(ingestionProvider), s);
          } catch (e, st) {
            debugPrint('Shared text ingest failed: $e\n$st');
            state = ShareOutcome(ShareOutcomeKind.unreadable, reason: '$e');
          }
        }
      }
    } finally {
      _busy = false;
    }
  }
}

final shareIntakeProvider = NotifierProvider<ShareIntakeController, ShareOutcome?>(ShareIntakeController.new);

// ------------------------------------------------------------------ data

class SelectedMonth extends Notifier<DateTime> {
  @override
  DateTime build() => monthStart(DateTime.now());

  void shift(int delta) => state = DateTime(state.year, state.month + delta);
  void setMonth(DateTime m) => state = DateTime(m.year, m.month);
  bool get isCurrent => state == monthStart(DateTime.now());
}

final selectedMonthProvider = NotifierProvider<SelectedMonth, DateTime>(SelectedMonth.new);

// The transaction streams watch the home currency so every total and
// formatted amount is recomputed when it changes.

final monthTxnsProvider = StreamProvider<List<TxnView>>((ref) {
  ref.watch(homeCurrencyProvider);
  final m = ref.watch(selectedMonthProvider);
  return ref.watch(databaseProvider).watchTxns(from: m, to: nextMonth(m));
});

/// Last 6 months ending with the selected month — for trend charts.
final trendTxnsProvider = StreamProvider<List<TxnView>>((ref) {
  ref.watch(homeCurrencyProvider);
  final m = ref.watch(selectedMonthProvider);
  return ref.watch(databaseProvider).watchTxns(from: DateTime(m.year, m.month - 5), to: nextMonth(m));
});

final allTxnsProvider = StreamProvider<List<TxnView>>((ref) {
  ref.watch(homeCurrencyProvider);
  return ref.watch(databaseProvider).watchTxns(limit: 10000);
});

final categoriesProvider = StreamProvider<List<Category>>((ref) => ref.watch(databaseProvider).watchCategories());

final accountsProvider = StreamProvider<List<Account>>((ref) => ref.watch(databaseProvider).watchAccounts());

final reviewCountProvider = StreamProvider<int>((ref) => ref.watch(databaseProvider).watchReviewCount());

final txnProvider = StreamProvider.family<TxnView?, int>((ref, id) {
  ref.watch(homeCurrencyProvider);
  return ref.watch(databaseProvider).watchTxn(id);
});

final txnSourcesProvider = StreamProvider.family<List<RawMessage>, int>(
  (ref, id) => ref.watch(databaseProvider).watchSourcesFor(id),
);

final smsStatsProvider = StreamProvider<Map<ParseStatus, int>>(
  (ref) => ref.watch(databaseProvider).watchParseStats(SourceKind.sms),
);
