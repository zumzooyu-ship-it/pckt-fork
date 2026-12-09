import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pckt/data/db/database.dart';
import 'package:pckt/data/db/extras.dart';
import 'package:pckt/features/accounts/balances_card.dart';
import 'package:pckt/features/activity/activity_screen.dart';
import 'package:pckt/features/activity/add_transaction_sheet.dart';
import 'package:pckt/features/activity/transaction_sheet.dart';
import 'package:pckt/features/dashboard/dashboard_screen.dart';
import 'package:pckt/features/dashboard/category_donut.dart';
import 'package:pckt/features/insights/insights_screen.dart';
import 'package:pckt/providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late AppDatabase db;
  late int hdfc, sbi, txnId;
  final realErrors = <String>[];

  Future<void> pumpApp(WidgetTester tester, Widget home) async {
    // Layout overflows with the test font (wide glyphs) say nothing about a
    // phone, so only other errors fail these tests.
    final original = FlutterError.onError;
    realErrors.clear();
    FlutterError.onError = (d) {
      final m = d.exceptionAsString();
      if (!m.contains('overflowed by')) realErrors.add(m);
    };
    addTearDown(() => FlutterError.onError = original);
    SharedPreferences.setMockInitialValues({'onboarded': true});
    final prefs = await SharedPreferences.getInstance();
    await tester.binding.setSurfaceSize(const Size(420, 900));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [prefsProvider.overrideWithValue(prefs), databaseProvider.overrideWithValue(db)],
        child: MaterialApp(theme: ThemeData(useMaterial3: true), home: home),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// Lets real database I/O finish, then rebuilds.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = AppDatabase(DatabaseConnection(NativeDatabase.memory()));
    hdfc = await db.addAccount(name: 'HDFC', kind: AccountKind.bank, color: 0xFF336699);
    sbi = await db.addAccount(name: 'SBI', kind: AccountKind.bank, color: 0xFF993366);
    await db.applyBalance(hdfc, 1234500, DateTime.now());
    final cats = await db.allCategories();
    txnId = await db.addManual(
      amountMinor: 50000,
      direction: TxnDirection.debit,
      at: DateTime.now(),
      merchant: 'Cinema',
      accountId: hdfc,
      note: 'Movie night',
      categoryId: cats.first.id,
    );
    await db.addManual(amountMinor: 900000, direction: TxnDirection.credit, at: DateTime.now(), merchant: 'Employer', accountId: hdfc);
  });
  tearDown(() async {
    await db.close();
  });

  testWidgets('Home hides balances until the eye is tapped; no pie chart; recent + bills card shown', (tester) async {
    await pumpApp(tester, const DashboardScreen());
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Account balances'), findsOneWidget);
    expect(find.text(hiddenAmount), findsWidgets);
    expect(find.textContaining('12,345'), findsNothing);
    await tester.tap(find.byTooltip('Show balances'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('12,345'), findsWidgets);
    expect(find.text('Where it went'), findsNothing);
    expect(find.text('Recent transactions'), findsOneWidget);
    expect(find.text('Bills & subscriptions'), findsOneWidget);
    // One combined create button (no bills yet), never two.
    expect(find.text('Add bill / subscription'), findsOneWidget);
    expect(find.text('Add bill'), findsNothing);
    expect(find.text('Add subscription'), findsNothing);
    // Tapping an account while balances are hidden must not reveal anything.
    await tester.tap(find.byTooltip('Show balances'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byTooltip('Hide balances'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text(hiddenAmount).first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('12,345'), findsNothing);
    expect(find.byTooltip('Show balances'), findsOneWidget);
    expect(realErrors, isEmpty);
    await unmount(tester);
  });

  testWidgets('Add sheet: time, account, collapsible category, notes, transfer', (tester) async {
    await pumpApp(tester, Builder(builder: (c) => Scaffold(body: Center(child: ElevatedButton(onPressed: () => showAddTransactionSheet(c), child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Paid from'), findsOneWidget);
    expect(find.text('Choose a category'), findsOneWidget);
    expect(find.text('Groceries'), findsNothing); // list is collapsed
    expect(find.byIcon(Icons.access_time), findsNothing);
    expect(find.text('Notes (optional)'), findsOneWidget);
    await tester.tap(find.text('Choose a category'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Close'), findsOneWidget);
    await tester.tap(find.text('Income'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Received in'), findsOneWidget);
    await tester.tap(find.text('Transfer'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('From account'), findsOneWidget);
    expect(find.text('To account'), findsOneWidget);
    expect(realErrors, isEmpty);
    await unmount(tester);
  });

  testWidgets('Transaction sheet shows a compact category, notes and the transfer action', (tester) async {
    await pumpApp(tester, Builder(builder: (c) => Scaffold(body: Center(child: ElevatedButton(onPressed: () => showTransactionSheet(c, txnId), child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    expect(find.text('Movie night'), findsOneWidget);
    expect(find.text('Make transfer'), findsNothing); // redundant with Edit details → Transfer
    expect(find.text('Edit details'), findsOneWidget);
    expect(find.text('Change'), findsOneWidget);
    expect(find.text('Salary'), findsNothing);
    await tester.tap(find.text('Edit details'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Transfer'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('From account'), findsOneWidget);
    expect(find.text('Swap'), findsOneWidget);
    expect(realErrors, isEmpty);
    await unmount(tester);
  });

  testWidgets('Activity: filter sheet filters by account', (tester) async {
    // A transaction on SBI only.
    await db.addManual(amountMinor: 1000, direction: TxnDirection.debit, at: DateTime.now(), merchant: 'OnlySbi', accountId: sbi);
    await pumpApp(tester, const ActivityScreen());
    expect(find.text('OnlySbi'), findsOneWidget);
    expect(find.text('Cinema'), findsOneWidget);
    await tester.tap(find.byTooltip('Filters'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.widgetWithText(FilterChip, 'SBI'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Apply filters'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('OnlySbi'), findsOneWidget);
    expect(find.text('Cinema'), findsNothing);
    expect(find.text('Clear all'), findsOneWidget);
    // Date range preset
    await tester.tap(find.byTooltip('Filters'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Last 7 days'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Apply filters'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('OnlySbi'), findsOneWidget);
    expect(realErrors, isEmpty);
    await unmount(tester);
  });

  testWidgets('Insights: pie chart, monthly totals and category drill-down', (tester) async {
    await pumpApp(tester, const InsightsScreen());
    await tester.drag(find.byType(ListView).first, const Offset(0, -700));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('Where it went'), findsOneWidget);
    final name = (await db.allCategories()).first.name;
    final row = find.descendant(of: find.byType(CategoryDonutCard), matching: find.text(name));
    await tester.ensureVisible(row.first);
    await tester.tap(row.first);
    await settle(tester);
    expect(find.text('Cinema'), findsWidgets); // the payment behind the category total
    expect(find.textContaining('1 transaction'), findsOneWidget);
    expect(realErrors, isEmpty);
    await unmount(tester);
  });

  testWidgets('Split indicator shows on the tile', (tester) async {
    final inc = await db.addManual(amountMinor: 20000, direction: TxnDirection.credit, at: DateTime.now(), merchant: 'Friend', accountId: hdfc);
    expect(await db.linkRepayment(paymentId: txnId, receivedId: inc, amountMinor: 20000), isNull);
    await pumpApp(tester, const ActivityScreen());
    expect(find.textContaining('your share'), findsOneWidget);
    expect(find.textContaining('repayment'), findsOneWidget);
    await unmount(tester);
  });
}
