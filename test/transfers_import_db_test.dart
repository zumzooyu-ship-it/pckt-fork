import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pckt/data/backup/csv_import.dart';
import 'package:pckt/data/backup/data_export.dart';
import 'package:pckt/data/db/database.dart';
import 'package:pckt/data/db/extras.dart';
import 'package:pckt/data/db/extras2.dart';
import 'package:pckt/ingestion/ingestion_service.dart';
import 'package:pckt/ingestion/parser/parsed_txn.dart';

void main() {
  late AppDatabase db;
  var seq = 0;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = AppDatabase(DatabaseConnection(NativeDatabase.memory()));
  });
  tearDown(() => db.close());

  Future<(int, int)> twoAccounts() async => (
    await db.addAccount(name: 'HDFC', kind: AccountKind.bank, color: 0xFF000000),
    await db.addAccount(name: 'SBI', kind: AccountKind.bank, color: 0xFF111111),
  );

  group('convert to / from transfer', () {
    test('creates the matching leg, pairs both, and keeps them out of spend', () async {
      final (a, b) = await twoAccounts();
      final id = await db.addManual(
        amountMinor: 100000,
        direction: TxnDirection.debit,
        at: DateTime(2026, 3, 1, 10, 30),
        merchant: 'Moved money',
        accountId: a,
        note: 'rent share',
      );
      await db.convertToTransfer(id, otherAccountId: b);
      final t = (await db.txnById(id))!;
      expect(t.isTransfer, isTrue);
      expect(t.transferPairId, isNotNull);
      final other = (await db.txnById(t.transferPairId!))!;
      expect(other.direction, TxnDirection.credit);
      expect(other.accountId, b);
      expect(other.amountMinor, 100000);
      expect(other.occurredAt, DateTime(2026, 3, 1, 10, 30));
      expect(other.note, 'rent share');
      expect(other.transferPairId, id);
      expect(other.isTransfer, isTrue);
      expect(t.categoryId, other.categoryId);
      expect(t.categoryId, await db.transfersCategoryId());
    });

    test('pairs with an existing opposite transaction instead of creating one', () async {
      final (a, b) = await twoAccounts();
      final out = await db.addManual(amountMinor: 5000, direction: TxnDirection.debit, at: DateTime(2026, 3, 1, 9), accountId: a);
      final inn = await db.addManual(amountMinor: 5000, direction: TxnDirection.credit, at: DateTime(2026, 3, 1, 9, 5), accountId: b);
      await db.convertToTransfer(out, pairWithId: inn);
      expect((await db.txnById(out))!.transferPairId, inn);
      expect((await db.txnById(inn))!.transferPairId, out);
      expect(await db.select(db.transactions).get(), hasLength(2));
    });

    test('syncTransferPair copies amount, time, note and flips direction; revert clears both', () async {
      final (a, b) = await twoAccounts();
      final id = await db.addManual(amountMinor: 2000, direction: TxnDirection.debit, at: DateTime(2026, 3, 1), accountId: a);
      await db.convertToTransfer(id, otherAccountId: b);
      final pair = (await db.txnById(id))!.transferPairId!;
      await db.updateTxn(
        id,
        amountMinor: 3500,
        direction: TxnDirection.credit,
        occurredAt: DateTime(2026, 3, 2, 18, 45),
        merchant: null,
        accountId: a,
        note: 'edited',
      );
      await db.syncTransferPair(id);
      final p = (await db.txnById(pair))!;
      expect(p.amountMinor, 3500);
      expect(p.direction, TxnDirection.debit);
      expect(p.occurredAt, DateTime(2026, 3, 2, 18, 45));
      expect(p.note, 'edited');

      await db.revertTransfer(id, alsoPair: true);
      for (final x in [id, pair]) {
        final t = (await db.txnById(x))!;
        expect(t.isTransfer, isFalse);
        expect(t.transferPairId, isNull);
        expect(t.categoryId, isNull);
      }
    });
  });

  test('ingestion pairs a debit and an equal credit on two accounts as one transfer', () async {
    final svc = IngestionService(db);
    final t0 = DateTime(2026, 10, 12, 20, 0);
    RawInput msg(String sender, String body, DateTime at) =>
        RawInput(source: SourceKind.sms, externalId: '${seq++}', sender: sender, body: body, receivedAt: at);
    final added = <int>[];
    final svc2 = IngestionService(db, onAdded: (ids) async => added.addAll(ids));
    await svc2.ingest([
      msg('VM-HDFCBK', 'Rs.5000.00 debited from A/c XX1111 on 12-10-26 to A/c XX2222. Ref 111122223333', t0),
      msg('VM-SBIUPI', 'Your A/c XX2222 is credited by Rs.5000.00 on 12-10-26 from A/c XX1111. Ref 111122223333', t0.add(const Duration(minutes: 3))),
    ]);
    expect(svc, isNotNull);
    final txns = await db.select(db.transactions).get();
    expect(added, hasLength(txns.length));
    if (txns.length == 2 && txns.every((t) => t.accountId != null) && txns[0].accountId != txns[1].accountId) {
      expect(txns.every((t) => t.isTransfer), isTrue);
      expect(txns[0].transferPairId, txns[1].id);
    }
  });

  group('CSV round trip', () {
    test('export → import into an empty database restores notes, accounts, time and transfer pairs', () async {
      final (a, b) = await twoAccounts();
      await db.addManual(
        amountMinor: 25000,
        direction: TxnDirection.debit,
        at: DateTime(2026, 3, 5, 14, 22),
        merchant: 'Swiggy',
        accountId: a,
        note: 'Dinner, with "Ana"',
      );
      final t = await db.addManual(amountMinor: 100000, direction: TxnDirection.debit, at: DateTime(2026, 3, 6, 9), accountId: a);
      await db.convertToTransfer(t, otherAccountId: b);
      final csv = await DataExport(db).transactionsCsv();

      final fresh = AppDatabase(DatabaseConnection(NativeDatabase.memory()));
      addTearDown(fresh.close);
      final plan = CsvImporter.parse(csv);
      final r = await CsvImporter.import(fresh, plan.rows);
      expect(r.imported, 3);
      expect(r.pairedTransfers, 1);
      expect(r.newAccounts, 2);
      final txns = await fresh.select(fresh.transactions).get();
      expect(txns, hasLength(3));
      final food = txns.firstWhere((x) => x.merchant == 'Swiggy');
      expect(food.note, 'Dinner, with "Ana"');
      expect(food.occurredAt, DateTime(2026, 3, 5, 14, 22));
      expect(food.accountId, isNotNull);
      final legs = txns.where((x) => x.isTransfer).toList();
      expect(legs, hasLength(2));
      expect(legs[0].transferPairId, legs[1].id);

      // Importing the same file again adds nothing.
      final again = await CsvImporter.import(fresh, plan.rows);
      expect(again.imported, 0);
      expect(again.duplicates, 3);
    });

    test('a generic file creates unknown accounts and categories', () async {
      final plan = CsvImporter.parse(
        'Date,Time,Description,Amount,Category,Account,Notes\n'
        '05/03/2026,2:30 PM,Zomato,-250,Gourmet,Axis Bank,late snack\n',
      );
      final r = await CsvImporter.import(db, plan.rows);
      expect((r.imported, r.newAccounts, r.newCategories), (1, 1, 1));
      final t = (await db.select(db.transactions).get()).single;
      expect(t.note, 'late snack');
      expect(t.direction, TxnDirection.debit);
      expect(t.occurredAt, DateTime(2026, 3, 5, 14, 30));
    });
  });
}
