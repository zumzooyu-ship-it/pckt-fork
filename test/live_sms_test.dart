import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pckt/core/notifications.dart';
import 'package:pckt/data/db/database.dart';
import 'package:pckt/ingestion/parser/parsed_txn.dart';
import 'package:pckt/ingestion/sms/live_sms.dart';
import 'package:pckt/ingestion/sms/sms_source.dart';
import 'package:pckt/providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeInbox extends SmsSource {
  _FakeInbox(this.rounds);

  /// What each successive inbox read returns.
  final List<List<RawInput>> rounds;
  int reads = 0;

  @override
  bool get isSupported => true;

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<List<RawInput>> readSince(DateTime since, {int limit = 20000}) async {
    final i = reads < rounds.length ? reads : rounds.length - 1;
    reads++;
    return rounds[i];
  }
}

class _RecordingNotifications extends LocalNotifications {
  final shown = <(String, String)>[];

  @override
  Future<void> showTxnAdded({required int id, required String title, required String body}) async {
    shown.add((title, body));
  }

  @override
  Future<bool> requestPermission() async => true;
}

const _body = 'Sent Rs.250.00 from HDFC Bank A/c *1234 to SWIGGY on 12-11-26 UPI Ref 432112345678. Not you? Call 18002586161';

RawInput _sms() => RawInput(
  source: SourceKind.sms,
  externalId: '77',
  sender: 'VM-HDFCBK-S',
  body: _body,
  receivedAt: DateTime.now(),
);

Future<(ProviderContainer, AppDatabase, _FakeInbox, _RecordingNotifications, SharedPreferences)> _setup(
  List<List<RawInput>> rounds,
) async {
  SharedPreferences.setMockInitialValues({
    'sms.enabled': true,
    'onboarded': true,
    'sms.lastSyncMillis': DateTime.now().subtract(const Duration(hours: 1)).millisecondsSinceEpoch,
    'sms.pendingRealtimeMillis': DateTime.now().millisecondsSinceEpoch,
  });
  final prefs = await SharedPreferences.getInstance();
  final db = AppDatabase(NativeDatabase.memory());
  final inbox = _FakeInbox(rounds);
  final notes = _RecordingNotifications();
  final c = ProviderContainer(
    overrides: [
      prefsProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      smsSourceProvider.overrideWithValue(inbox),
      txnNotificationsProvider.overrideWithValue(notes),
    ],
  );
  return (c, db, inbox, notes, prefs);
}

void main() {
  final hint = LiveSmsHint(sender: 'VM-HDFCBK-S', body: _body, at: DateTime.now());

  test('live SMS: waits for the inbox, adds the transaction and notifies once', () async {
    // The inbox does not have the message on the first read (Android writes it
    // a moment after the broadcast), then does.
    final (c, db, inbox, notes, prefs) = await _setup([
      const [],
      [_sms()],
    ]);
    addTearDown(() async {
      c.dispose();
      await db.close();
    });

    final report = await c.read(smsSyncProvider.notifier).pickupLive([hint], retryDelay: const Duration(milliseconds: 5));
    expect(report, isNotNull);
    expect(report!.added, 1);
    expect(inbox.reads, 2);
    final txns = await db.select(db.transactions).get();
    expect(txns, hasLength(1));
    expect(txns.single.amountMinor, 25000);
    expect(txns.single.direction, TxnDirection.debit);
    expect(notes.shown, hasLength(1));
    expect(notes.shown.single.$1, contains('Expense added'));
    expect(notes.shown.single.$1, contains('250'));
    // The "pending" safety marker is cleared once the message was handled.
    expect(prefs.getInt(PrefKeys.smsPendingRealtime), isNull);

    // A second delivery of the same SMS never duplicates or re-notifies.
    final again = await c.read(smsSyncProvider.notifier).pickupLive([hint], retryDelay: const Duration(milliseconds: 5));
    expect(again!.added, 0);
    expect(await db.select(db.transactions).get(), hasLength(1));
    expect(notes.shown, hasLength(1));
  });

  test('live SMS: if the message never reaches the inbox the marker stays for the next app open', () async {
    final (c, db, _, notes, prefs) = await _setup([const []]);
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    final report = await c.read(smsSyncProvider.notifier).pickupLive([hint], retryDelay: const Duration(milliseconds: 5));
    expect(report!.added, 0);
    expect(notes.shown, isEmpty);
    expect(prefs.getInt(PrefKeys.smsPendingRealtime), isNotNull);
  });

  test('live SMS: does nothing when SMS is not connected', () async {
    final (c, db, inbox, _, prefs) = await _setup([
      [_sms()],
    ]);
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await prefs.setBool(PrefKeys.smsEnabled, false);
    expect(await c.read(smsSyncProvider.notifier).pickupLive([hint]), isNull);
    expect(inbox.reads, 0);
  });

  test('hints parse from the native payload and compare whitespace-insensitively', () {
    final hints = LiveSmsHint.fromArguments({
      'messages': [
        {'sender': 'VM-HDFCBK-S', 'body': 'Rs 5\n debited', 'at': 1700000000000},
        {'sender': 'x'}, // no body: skipped
      ],
    });
    expect(hints, hasLength(1));
    expect(hints.single.key, 'Rs 5 debited');
    expect(LiveSmsHint.fromArguments(null), isEmpty);
  });
}
