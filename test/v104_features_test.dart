import 'package:flutter_test/flutter_test.dart';
import 'package:pckt/data/backup/auto_backup.dart';
import 'package:pckt/data/db/database.dart';
import 'package:pckt/features/bills/bill_detection.dart';
import 'package:pckt/features/bills/bill_schedule.dart';
import 'package:pckt/ingestion/parser/parsed_txn.dart';
import 'package:pckt/ingestion/parser/sms_parser.dart';
import 'package:pckt/ingestion/templates/template_engine.dart';

TxnView _txn(int id, String merchant, int amount, DateTime at, {String? note}) => TxnView(
  Transaction(
    id: id,
    amountMinor: amount,
    currency: 'INR',
    direction: TxnDirection.debit,
    occurredAt: at,
    merchant: merchant,
    note: note,
    mode: PaymentMode.other,
    status: TxnStatus.confirmed,
    isTransfer: false,
    categoryLocked: false,
    linkedMinor: 0,
    createdAt: DateTime(2026),
  ),
  null,
  null,
);

void main() {
  group('template "Acc Bal" label', () {
    const body = 'Rs 450.00 debited from A/c XX1234 at SWIGGY on 12-Sep. Closing bal is Rs 10,250.50';
    test('reads the labelled balance next to the amount', () {
      final amount = Sel(body.indexOf('450.00'), body.indexOf('450.00') + 6);
      final bal = Sel(body.indexOf('10,250.50'), body.indexOf('10,250.50') + 9);
      final spec = TemplateEngine.build(body, direction: TxnDirection.debit, amount: amount, balance: bal);
      final other = body.replaceAll('450.00', '99.00').replaceAll('10,250.50', '10,151.50');
      final r = TemplateEngine.read(spec.encode(), other);
      expect(r?.amountMinor, 9900);
      expect(r?.balanceMinor, 1015150);
    });
    test('balance stays optional', () {
      final amount = Sel(body.indexOf('450.00'), body.indexOf('450.00') + 6);
      final spec = TemplateEngine.build(body, direction: TxnDirection.debit, amount: amount);
      expect(TemplateEngine.read(spec.encode(), body)?.balanceMinor, isNull);
    });
  });

  group('bill schedule', () {
    test('retreatDue undoes advanceDue', () {
      for (final f in ['weekly', 'biweekly', 'monthly', 'quarterly', 'yearly']) {
        final d = DateTime(2026, 5, 15);
        expect(retreatDue(advanceDue(d, f), f), d, reason: f);
      }
    });
  });

  group('bill auto-detection', () {
    final today = DateTime(2026, 6, 10);
    test('finds a steady subscription with varying amounts', () {
      final txns = [
        _txn(1, 'Netflix', 64900, DateTime(2026, 3, 5)),
        _txn(2, 'Netflix', 64900, DateTime(2026, 4, 5)),
        _txn(3, 'Netflix', 65000, DateTime(2026, 5, 5)),
        _txn(4, 'Netflix', 64900, DateTime(2026, 6, 5)),
        _txn(5, 'Random shop', 20000, DateTime(2026, 6, 1)),
      ];
      final s = suggestBills(txns, today: today, existingNames: {}, dismissed: {});
      expect(s, hasLength(1));
      expect(s.single.name, 'Netflix');
      expect(s.single.frequency, 'monthly');
      expect(s.single.isSubscription, isTrue);
      expect(s.single.payments, hasLength(4));
      expect(s.single.nextDue, DateTime(2026, 7, 5));
    });
    test('two payments are enough when the text looks like a bill', () {
      final txns = [
        _txn(1, 'HDFC Life Insurance Premium', 250000, DateTime(2026, 4, 12)),
        _txn(2, 'HDFC Life Insurance Premium', 250000, DateTime(2026, 5, 12)),
      ];
      expect(suggestBills(txns, today: today, existingNames: {}, dismissed: {}), hasLength(1));
      // …but not for an ordinary shop.
      final shop = [_txn(1, 'Corner Store', 25000, DateTime(2026, 4, 12)), _txn(2, 'Corner Store', 25000, DateTime(2026, 5, 12))];
      expect(suggestBills(shop, today: today, existingNames: {}, dismissed: {}), isEmpty);
    });
    test('skips bills already added and dismissed ones', () {
      final txns = [for (var i = 0; i < 4; i++) _txn(i, 'Spotify', 11900, DateTime(2026, 3 + i, 8))];
      expect(suggestBills(txns, today: today, existingNames: {'spotify premium'}, dismissed: {}), isEmpty);
      expect(suggestBills(txns, today: today, existingNames: {}, dismissed: {'spotify'}), isEmpty);
    });
  });

  test('backup folder names are made safe', () {
    expect(AutoBackupController.sanitizeFolderName('  My/Backups: 2026 '), 'My Backups 2026');
    expect(AutoBackupController.sanitizeFolderName('..'), AutoBackupController.defaultFolderName);
    expect(AutoBackupController.sanitizeFolderName('   '), AutoBackupController.defaultFolderName);
  });

  group('template "Debit / Credit" (Dr / Cr) label & SmsParser direction', () {

    test('SmsParser parses Union Bank Fv. credit counterparty and ignores balance Cr suffix', () {
      final parser = SmsParser();
      final res = parser.parse(
        RawInput(
          source: SourceKind.sms,
          externalId: 'u1',
          sender: 'AD-UBINBK-S',
          body: 'A/c *2914 debited by Rs. 250.00 on 18-Nov-26 Ref 123456789012. Avl Bal Rs. 15,000.00 Cr.',
          receivedAt: DateTime(2026, 11, 18),
        ),
      );
      expect(res, isA<Parsed>());
      final p = (res as Parsed).txn;
      expect(p.direction, TxnDirection.debit);
      expect(p.amountMinor, 25000);
    });

    test('teaches Cr = Income (credit) and automatically recognizes Dr = Expense (debit) in same template', () {
      const sample = 'A/c XX1234: Rs. 500.00 Cr on 18-Nov-26 Ref 998877665544. Avl Bal Rs. 12,500.00';
      final amount = Sel(sample.indexOf('500.00'), sample.indexOf('500.00') + 6);
      final crSel = Sel(sample.indexOf('Cr'), sample.indexOf('Cr') + 2);
      final spec = TemplateEngine.build(
        sample,
        direction: TxnDirection.credit,
        amount: amount,
        directionSel: crSel,
        dynamicDirection: true,
      );
      final rCredit = TemplateEngine.read(spec.encode(), sample)!;
      expect(rCredit.amountMinor, 50000);
      expect(rCredit.direction, TxnDirection.credit);
      expect(rCredit.matchedDirectionToken, 'Cr');

      const debitMsg = 'A/c XX1234: Rs. 250.00 Dr on 19-Nov-26 Ref 112233445566. Avl Bal Rs. 12,250.00';
      final rDebit = TemplateEngine.read(spec.encode(), debitMsg)!;
      expect(rDebit.amountMinor, 25000);
      expect(rDebit.direction, TxnDirection.debit);
    });
  });

}
