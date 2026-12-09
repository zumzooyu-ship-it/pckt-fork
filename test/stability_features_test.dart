import 'package:flutter_test/flutter_test.dart';
import 'package:pckt/data/backup/csv_import.dart';
import 'package:pckt/data/backup/data_export.dart';
import 'package:pckt/data/db/tables.dart';
import 'package:pckt/ingestion/templates/template_engine.dart';
import 'package:pckt/ingestion/templates/template_io.dart';

void main() {
  group('CSV import', () {
    test('reads Pckt\'s own export, keeping notes, accounts, time and transfer pairs', () {
      final csv = encodeCsv([
        DataExport.csvHeader,
        [
          '2026-03-05 14:22:10', '250.00', 'debit', 'Swiggy', 'Food', 'HDFC ••1234', 'upi', '', 'Dinner with Ana',
          'sms', 'INR', '', '', 'expense', '', '', '7', '',
        ],
        [
          '2026-03-06 09:00:00', '1000.00', 'debit', 'Transfer to SBI', 'Transfers', 'HDFC ••1234', 'other', '', '',
          'manual', 'INR', '', '', 'transfer', '', '', '8', '9',
        ],
        [
          '2026-03-06 09:00:00', '1000.00', 'credit', 'Transfer from HDFC', 'Transfers', 'SBI ••5678', 'other', '',
          '', 'manual', 'INR', '', '', 'transfer', '', '', '9', '8',
        ],
      ]);
      final r = CsvImporter.parse(csv);
      expect(r.format, 'Pckt export');
      expect(r.rows, hasLength(3));
      final a = r.rows[0];
      expect(a.at, DateTime(2026, 3, 5, 14, 22, 10));
      expect(a.amountMinor, 25000);
      expect(a.note, 'Dinner with Ana');
      expect(a.account, 'HDFC ••1234');
      expect(a.direction, TxnDirection.debit);
      expect(r.rows[1].transfer, isTrue);
      expect(r.rows[2].direction, TxnDirection.credit);
      expect(r.rows[1].pairSourceId, 9);
      expect(r.rows[2].sourceId, 9);
    });

    test('reads a generic export with day-first dates, a time column and signed amounts', () {
      final csv = 'Date,Time,Description,Amount,Category,Account,Notes\n'
          '05/03/2026,2:30 PM,Zomato,"-1,250.50",Food,HDFC Bank,lunch\n'
          '06/03/2026,09:15,Salary,"50,000.00",Salary,HDFC Bank,\n';
      final r = CsvImporter.parse(csv);
      expect(r.rows, hasLength(2));
      expect(r.rows[0].at, DateTime(2026, 3, 5, 14, 30));
      expect(r.rows[0].amountMinor, 125050);
      expect(r.rows[0].direction, TxnDirection.debit);
      expect(r.rows[0].note, 'lunch');
      expect(r.rows[1].direction, TxnDirection.credit);
      expect(r.rows[1].at, DateTime(2026, 3, 6, 9, 15));
    });

    test('reads separate debit / credit columns and a Type column', () {
      final r1 = CsvImporter.parse('Date,Narration,Debit,Credit\n01-04-2026,ATM,500.00,\n02-04-2026,Refund,,120.00\n');
      expect(r1.rows.map((e) => e.direction), [TxnDirection.debit, TxnDirection.credit]);
      final r2 = CsvImporter.parse('Date,Name,Amount,Type\n2026-04-01,Rent,15000,Expense\n2026-04-02,Pay,40000,Income\n2026-04-03,Move,2000,Transfer\n');
      expect(r2.rows.map((e) => e.direction), [TxnDirection.debit, TxnDirection.credit, TxnDirection.debit]);
      expect(r2.rows[2].transfer, isTrue);
    });

    test('rejects files without date or amount columns, skips bad rows', () {
      expect(() => CsvImporter.parse('a,b\n1,2\n'), throwsA(isA<BackupFormatException>()));
      final r = CsvImporter.parse('Date,Amount\nnot a date,5\n2026-01-02,7\n');
      expect(r.rows, hasLength(1));
      expect(r.skipped, 1);
    });

    test('parses many date layouts', () {
      expect(CsvImporter.parseDate('2026-03-05 14:22'), DateTime(2026, 3, 5, 14, 22));
      expect(CsvImporter.parseDate('5 Mar 2026'), DateTime(2026, 3, 5));
      expect(CsvImporter.parseDate('05-Mar-2026'), DateTime(2026, 3, 5));
      expect(CsvImporter.parseDate('Mar 5, 2026'), DateTime(2026, 3, 5));
      expect(CsvImporter.parseDate('05/03/2026 02:30 pm'), DateTime(2026, 3, 5, 14, 30));
      expect(CsvImporter.parseDate('garbage'), isNull);
    });
  });

  group('message rules import / regex rules', () {
    const sample = 'Rs.450.00 debited from A/c XX1234 at SWIGGY on 12-Sep. Ref 556677889900';

    test('a regex rule with named groups reads a message', () {
      final spec = TemplateSpec(
        direction: TxnDirection.debit,
        amount: const TemplateField(before: '', after: ''),
        regex: r'Rs\.(?<amount>[\d,.]+) debited from A/c XX(?<account>\d+) at (?<merchant>[A-Z ]+?) on',
      );
      final r = TemplateEngine.read(spec.encode(), sample)!;
      expect(r.amountMinor, 45000);
      expect(r.account, '1234');
      expect(r.merchant, 'SWIGGY');
      expect(TemplateSpec.decode(spec.encode())!.isRegex, isTrue);
    });

    test('imports generic rules, numbered groups and rejects bad ones', () {
      final out = TemplateIo.parse('''
{"rules": [
  {"name":"Good","sender":"VM-HDFCBK","direction":"debit",
   "pattern":"Rs\\\\.(?<amount>[\\\\d,.]+) debited","sample":"Rs.450.00 debited from A/c"},
  {"name":"Numbered","pattern":"paid Rs (\\\\d+) to (\\\\w+)","groups":{"amount":1,"merchant":2},"type":"expense"},
  {"name":"NoAmount","pattern":"debited (?<x>\\\\d+)"},
  {"name":"BadRegex","pattern":"(unclosed (?<amount>1)"}
]}''');
      expect(out.templates, hasLength(2));
      expect(out.skipped, hasLength(2));
      expect(out.templates.first.senderPattern.value, 'HDFCBK');
      final numbered = out.templates[1].specJson.value;
      final r = TemplateEngine.read(numbered, 'you paid Rs 300 to ZOMATO today')!;
      expect(r.amountMinor, 30000);
      expect(r.merchant, 'ZOMATO');
    });

    test('rejects files that are not rules', () {
      expect(() => TemplateIo.parse('not json'), throwsA(isA<TemplateFormatException>()));
      expect(() => TemplateIo.parse('{"a":1}'), throwsA(isA<TemplateFormatException>()));
    });

    test('locate() finds the saved selections again', () {
      const body = 'Dear Customer, INR 1,250.00 spent on Card 4321 at PVR CINEMAS on 12-Sep-25. Ref 998877665544.';
      final s = TemplateEngine.suggest(body);
      final m = body.indexOf('PVR');
      final spec = TemplateEngine.build(
        body,
        direction: s.direction,
        amount: s.amount!,
        merchant: Sel(m, m + 'PVR CINEMAS'.length),
        account: s.account,
        reference: s.reference,
      );
      final loc = TemplateEngine.locate(spec.encode(), body);
      expect(loc.amount!.of(body), '1,250.00');
      expect(loc.merchant!.of(body), 'PVR CINEMAS');
      expect(loc.account!.of(body), '4321');
      expect(loc.reference!.of(body), '998877665544');
    });
  });

  test('CSV header keeps the older columns in place and appends the new ones', () {
    final h = DataExport.csvHeader;
    expect(h.sublist(0, 10), ['date', 'amount', 'direction', 'merchant', 'category', 'account', 'mode', 'reference', 'note', 'sources']);
    expect(h.sublist(h.length - 3), ['id', 'transfer_pair_id', 'repayment_links']);
    expect(h, contains('note'));
  });
}
