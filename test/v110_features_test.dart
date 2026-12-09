import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pckt/core/currency.dart';
import 'package:pckt/core/format.dart';
import 'package:pckt/data/backup/csv_import.dart';
import 'package:pckt/data/db/database.dart';
import 'package:pckt/data/db/extras.dart';
import 'package:pckt/features/activity/activity_screen.dart';
import 'package:pckt/features/bills/bill_detection.dart';
import 'package:pckt/features/dashboard/hero_card.dart';
import 'package:pckt/features/insights/spending_breakdown_screen.dart';
import 'package:pckt/features/recurring/recurring_detector.dart';
import 'package:pckt/features/stats.dart';
import 'package:pckt/ingestion/categorizer.dart';
import 'package:pckt/ingestion/ingestion_service.dart';
import 'package:pckt/ingestion/parser/parsed_txn.dart';
import 'package:pckt/ingestion/templates/template_engine.dart';
import 'package:pckt/providers.dart';
import 'package:pckt/ui/amount_field.dart';
import 'package:shared_preferences/shared_preferences.dart';

TxnView _txn(
  int id, {
  int amountMinor = 10000,
  String currency = 'INR',
  TxnDirection direction = TxnDirection.debit,
  DateTime? at,
  String? merchant,
  String? counterparty,
  String? note,
  Category? category,
  PaymentMode mode = PaymentMode.upi,
  bool transfer = false,
}) => TxnView(
  Transaction(
    id: id,
    amountMinor: amountMinor,
    currency: currency,
    direction: direction,
    occurredAt: at ?? DateTime(2026, 10, 12, 10),
    merchant: merchant,
    counterparty: counterparty,
    note: note,
    categoryId: category?.id,
    mode: mode,
    status: TxnStatus.confirmed,
    isTransfer: transfer,
    categoryLocked: false,
    linkedMinor: 0,
    createdAt: DateTime(2026),
  ),
  category,
  null,
);

void main() {
  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    Currencies.home = 'INR';
  });

  group('v1.1.0 formatting & input', () {
    test('extractTags parses unique lowercase hashtags from notes', () {
      expect(extractTags(null), isEmpty);
      expect(extractTags('Lunch with Sam'), isEmpty);
      expect(extractTags('Flight #Work #trip_2026 and #work'), ['#work', '#trip_2026']);
    });

    test('AmountInputFormatter keeps cursor near edited digit', () {
      const f = AmountInputFormatter(currency: 'INR');
      // Editing "12,345" -> insert '9' after '2' -> "129,345" -> reformats to "1,29,345"
      // Cursor was right after '9' (index 3 -> 3 digits before cursor -> offset 4 after '1,29').
      final out = f.formatEditUpdate(
        const TextEditingValue(text: '12,345', selection: TextSelection.collapsed(offset: 2)),
        const TextEditingValue(text: '129,345', selection: TextSelection.collapsed(offset: 3)),
      );
      expect(out.text, '1,29,345');
      expect(out.selection.baseOffset, 4);
    });
  });

  group('v1.1.0 stats & grouping', () {
    test('MonthStats tracks incomeCategories, paymentModes and merges case-insensitive merchants', () {
      const food = Category(id: 1, name: 'Food', icon: 'food', color: 0xFF112233, isIncome: false, sortOrder: 0);
      const salary = Category(id: 2, name: 'Salary', icon: 'salary', color: 0xFF22AA55, isIncome: true, sortOrder: 1);
      final txns = [
        _txn(1, amountMinor: 25000, merchant: 'SWIGGY', category: food, mode: PaymentMode.upi),
        _txn(2, amountMinor: 35000, merchant: 'Swiggy', category: food, mode: PaymentMode.card),
        _txn(3, amountMinor: 1000000, direction: TxnDirection.credit, merchant: 'Acme Corp', category: salary),
      ];
      final stats = MonthStats(txns, DateTime(2026, 10));
      expect(stats.spent, 60000);
      expect(stats.income, 1000000);
      expect(stats.categories.single.amount, 60000);
      expect(stats.incomeCategories.single.category?.name, 'Salary');
      expect(stats.incomeCategories.single.amount, 1000000);
      expect(stats.paymentModes.map((m) => (m.mode, m.amount)), containsAll([(PaymentMode.card, 35000), (PaymentMode.upi, 25000)]));

      final merchants = topMerchants(txns);
      expect(merchants, hasLength(1));
      expect(merchants.single.name, 'Swiggy');
      expect(merchants.single.amount, 60000);
      expect(merchants.single.count, 2);

      final byNote = groupTxnsBy([
        _txn(4, amountMinor: 5000, merchant: 'Shop A', note: 'Alex dinner'),
        _txn(5, amountMinor: 7000, merchant: 'Shop B', note: 'alex dinner'),
      ], by: TxnGroupBy.note);
      expect(byNote, hasLength(1));
      expect(byNote.single.spent, 12000);
      expect(byNote.single.txns, hasLength(2));
    });
  });

  group('v1.1.0 bills & recurring fixes', () {
    test('sameBillName does not let short bill names suppress longer unrelated merchants', () {
      expect(sameBillName('Air', 'Airtel'), isFalse);
      expect(sameBillName('One', 'Google One'), isFalse);
      expect(sameBillName('Spotify Premium', 'Spotify'), isTrue);
    });

    test('RecurringPayment.next avoids 30-day drift across long/short months', () {
      final rp = RecurringPayment(
        name: 'Rent',
        cadence: 'monthly',
        periodDays: 30,
        typicalMinor: 1000000,
        count: 3,
        last: DateTime(2026, 1, 31),
      );
      expect(rp.next, DateTime(2026, 2, 28));
    });
  });

  group('v1.1.0 database, CSV import & ingestion fixes', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(DatabaseConnection(NativeDatabase.memory())));
    tearDown(() => db.close());

    test('CsvImporter imports identical same-day rows once and dedups on re-import; matches by last4', () async {
      await db.customStatement(
        "INSERT INTO accounts (name, kind, color, currency, archived, last4, balance_manual) VALUES ('HDFC Savings', 0, 1, 'INR', 0, '1234', 0)",
      );
      const csv = 'Date,Description,Amount,Account\n'
          '2026-04-01,Coffee,-150,HDFC ••1234\n'
          '2026-04-01,Coffee,-150,HDFC ••1234\n';
      final rows = CsvImporter.parse(csv).rows;
      final first = await CsvImporter.import(db, rows);
      expect(first.imported, 2);
      expect(first.duplicates, 0);
      expect(first.newAccounts, 0);

      final second = await CsvImporter.import(db, rows);
      expect(second.imported, 0);
      expect(second.duplicates, 2);
    });

    test('mergeInto preserves note & billPayment; deleteTxn syncs bills.lastPaidAt; deleteMerchantRule removes rule', () async {
      final tKeep = await db.addManual(amountMinor: 50000, direction: TxnDirection.debit, at: DateTime(2026, 10, 5), merchant: 'JioFiber');
      final tDup = await db.addManual(
        amountMinor: 50000,
        direction: TxnDirection.debit,
        at: DateTime(2026, 10, 5),
        merchant: 'JioFiber',
        note: 'Home wifi #work',
      );
      final billId = await db.saveBill(BillsCompanion.insert(name: 'JioFiber', nextDue: DateTime(2026, 11, 5)));
      final bill = (await (db.select(db.bills)..where((b) => b.id.equals(billId))).getSingle());
      await db.markBillPaid(bill, transactionId: tDup);

      await db.mergeInto(tDup, tKeep);
      final kept = (await db.txnById(tKeep))!;
      expect(kept.note, 'Home wifi #work');
      final bp = await (db.select(db.billPayments)..where((p) => p.billId.equals(billId))).getSingle();
      expect(bp.transactionId, tKeep);

      await db.deleteTxn(tKeep);
      final updatedBill = await (db.select(db.bills)..where((b) => b.id.equals(billId))).getSingle();
      expect(updatedBill.lastPaidAt, isNull);

      final food = (await db.allCategories()).firstWhere((c) => c.name == 'Food & Dining');
      final catOther = await db.addManual(amountMinor: 1000, direction: TxnDirection.debit, at: DateTime(2026, 10, 6), merchant: 'Bakery');
      await db.setCategory(catOther, food.id, learnPattern: 'bakery');
      final rules = await db.allMerchantRules();
      expect(rules, hasLength(1));
      await db.deleteMerchantRule(rules.single.id);
      expect(await db.allMerchantRules(), isEmpty);
    });

    test('markBillPaid records converted amount for foreign currency txn and addDetectedBill skips linked txn', () async {
      final usdTxnId = await db.addManual(
        amountMinor: 1000,
        currency: 'USD',
        convertedMinor: 84000,
        direction: TxnDirection.debit,
        at: DateTime(2026, 10, 1),
        merchant: 'CloudHost',
      );
      final b1Id = await db.saveBill(BillsCompanion.insert(name: 'CloudHost', currency: const Value('INR'), nextDue: DateTime(2026, 11, 1)));
      final b1 = (await (db.select(db.bills)..where((b) => b.id.equals(b1Id))).getSingle());
      await db.markBillPaid(b1, transactionId: usdTxnId);
      final bp = await (db.select(db.billPayments)..where((p) => p.billId.equals(b1Id))).getSingle();
      expect(bp.amountMinor, 84000);

      final txnObj = (await db.txnById(usdTxnId))!;
      final b2Id = await db.addDetectedBill(
        name: 'CloudHost Copy',
        frequency: 'monthly',
        amountMinor: 84000,
        currency: 'INR',
        isSubscription: true,
        nextDue: DateTime(2026, 11, 1),
        categoryId: null,
        accountId: null,
        payments: [txnObj],
      );
      final b2Payments = await (db.select(db.billPayments)..where((p) => p.billId.equals(b2Id))).get();
      expect(b2Payments, isEmpty);
    });

    test('Categorizer.suggest suggests keyword matches and returns null for unknown merchants', () async {
      final cats = await db.allCategories();
      final c = Categorizer(cats, const []);
      expect(c.suggest('Swiggy', income: false), cats.firstWhere((x) => x.name == 'Food & Dining').id);
      expect(c.suggest('TotallyUnknownPlaceXYZ', income: false), isNull);
    });

    test('applyTemplateToMessage updates direction, currency and re-categorizes', () async {
      final svc = IngestionService(db);
      await db.into(db.rawMessages).insert(
        RawMessagesCompanion.insert(
          source: SourceKind.sms,
          externalId: 'm1',
          sender: 'TESTBK',
          body: 'USD 20.00 Cr received from ACME on 01-10',
          receivedAt: DateTime(2026, 10, 1),
          parseStatus: ParseStatus.pendingLlm,
        ),
      );
      final msg = (await db.select(db.rawMessages).getSingle());
      final tpl = TemplateSpec(
        direction: TxnDirection.credit,
        amount: const TemplateField(before: 'USD ', after: ' Cr'),
        merchant: const TemplateField(before: 'from ', after: ' on'),
      );
      final tid = await db.into(db.parserTemplates).insert(
        ParserTemplatesCompanion.insert(
          name: 'Test credit',
          specJson: tpl.encode(),
          sampleBody: msg.body,
        ),
      );
      final savedTpl = await (db.select(db.parserTemplates)..where((t) => t.id.equals(tid))).getSingle();
      expect(await svc.applyTemplateToMessage(msg, savedTpl), isTrue);
      final created = (await db.select(db.transactions).getSingle());
      expect(created.direction, TxnDirection.credit);
      expect(created.merchant, 'ACME');

      // Now flip template to debit (static override) and re-apply to the linked raw message.
      final debitSpec = TemplateSpec(
        direction: TxnDirection.debit,
        dynamicDirection: false,
        amount: const TemplateField(before: 'USD ', after: ' Cr'),
        merchant: const TemplateField(before: 'from ', after: ' on'),
      );
      await db.update(db.parserTemplates).write(ParserTemplatesCompanion(specJson: Value(debitSpec.encode())));
      final refreshedMsg = await (db.select(db.rawMessages)..where((m) => m.id.equals(msg.id))).getSingle();
      final refreshedTpl = await (db.select(db.parserTemplates)..where((t) => t.id.equals(tid))).getSingle();
      expect(await svc.applyTemplateToMessage(refreshedMsg, refreshedTpl), isTrue);
      final flipped = await (db.select(db.transactions)..where((t) => t.id.equals(created.id))).getSingle();
      expect(flipped.direction, TxnDirection.debit);
    });
  });

  group('v1.1.0 widgets', () {
    testWidgets('SpendingBreakdownScreen supports Income mode and CategoryDetailScreen searches notes/merchants', (tester) async {
      final db = AppDatabase(DatabaseConnection(NativeDatabase.memory()));
      addTearDown(db.close);
      final cats = await db.allCategories();
      final food = cats.firstWhere((c) => c.name == 'Food & Dining');
      final salary = cats.firstWhere((c) => c.isIncome);
      final now = DateTime.now();
      await db.addManual(
        amountMinor: 25000,
        direction: TxnDirection.debit,
        at: now,
        merchant: 'Zomato',
        categoryId: food.id,
        note: 'Biryani night',
      );
      await db.addManual(
        amountMinor: 15000,
        direction: TxnDirection.debit,
        at: now,
        merchant: 'Swiggy',
        categoryId: food.id,
        note: 'Coffee break',
      );
      await db.addManual(
        amountMinor: 500000,
        direction: TxnDirection.credit,
        at: now,
        merchant: 'Freelance Client',
        categoryId: salary.id,
      );

      SharedPreferences.setMockInitialValues({'onboarded': true});
      final prefs = await SharedPreferences.getInstance();
      await tester.binding.setSurfaceSize(const Size(420, 900));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [prefsProvider.overrideWithValue(prefs), databaseProvider.overrideWithValue(db)],
          child: MaterialApp(theme: ThemeData(useMaterial3: true), home: const SpendingBreakdownScreen()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Food & Dining'), findsOneWidget);
      await tester.tap(find.text('Income'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(salary.name), findsWidgets);

      await tester.tap(find.text('Spent').first);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Food & Dining').first);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Zomato'), findsWidgets);
      expect(find.text('Swiggy'), findsWidgets);

      await tester.enterText(find.byType(TextField), 'Biryani');
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Zomato'), findsWidgets);
      expect(find.text('Swiggy'), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 200));
    });

    testWidgets('ActivityScreen filters #tags cleanly', (tester) async {
      final db = AppDatabase(DatabaseConnection(NativeDatabase.memory()));
      addTearDown(db.close);
      final now = DateTime.now();
      await db.addManual(amountMinor: 40000, direction: TxnDirection.debit, at: now, merchant: 'CabCo', note: 'Airport #work');
      await db.addManual(amountMinor: 20000, direction: TxnDirection.debit, at: now, merchant: 'Cinema', note: 'Weekend');
      SharedPreferences.setMockInitialValues({'onboarded': true});
      final prefs = await SharedPreferences.getInstance();
      await tester.binding.setSurfaceSize(const Size(420, 900));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [prefsProvider.overrideWithValue(prefs), databaseProvider.overrideWithValue(db)],
          child: MaterialApp(theme: ThemeData(useMaterial3: true), home: const ActivityScreen()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('CabCo'), findsOneWidget);
      expect(find.text('Cinema'), findsOneWidget);
      expect(find.widgetWithText(FilterChip, '#work'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilterChip, '#work'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('CabCo'), findsOneWidget);
      expect(find.text('Cinema'), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 200));
    });

    testWidgets('HeroCard renders MoM comparison pill cleanly', (tester) async {
      final stats = MonthStats([_txn(1, amountMinor: 120000, merchant: 'Test')], DateTime(2026, 10));
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(useMaterial3: true),
          home: Scaffold(body: HeroCard(stats: stats, month: DateTime(2026, 10), previousSpent: 100000)),
        ),
      );
      expect(find.text('+20% vs Sep'), findsOneWidget);
    });
  });
}
