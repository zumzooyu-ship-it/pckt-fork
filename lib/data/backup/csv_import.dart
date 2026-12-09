import 'package:drift/drift.dart' show Value;
import 'package:intl/intl.dart';

import '../../core/currency.dart';
import '../../core/theme/palette.dart';
import '../db/database.dart';
import '../db/extras.dart';
import '../db/extras2.dart';
import 'data_export.dart';

/// One transaction read from a CSV file.
class CsvRow {
  CsvRow({
    required this.at,
    required this.amountMinor,
    required this.currency,
    required this.direction,
    this.transfer = false,
    this.merchant,
    this.category,
    this.account,
    this.toAccount,
    this.mode,
    this.reference,
    this.note,
    this.convertedMinor,
    this.convertedCurrency,
    this.sourceId,
    this.pairSourceId,
    this.repaymentLinks,
  });

  final DateTime at;
  final int amountMinor;
  final String currency;
  final TxnDirection direction;
  final bool transfer;
  final String? merchant, category, account, toAccount, mode, reference, note;
  final int? convertedMinor;
  final String? convertedCurrency;

  /// `id` / `transfer_pair_id` of a Pckt export, to re-pair transfer legs.
  final int? sourceId, pairSourceId;
  final String? repaymentLinks;
}

class CsvParseResult {
  const CsvParseResult({required this.rows, required this.skipped, required this.format, required this.warnings});

  final List<CsvRow> rows;

  /// Data rows that couldn't be read (bad date or amount).
  final int skipped;

  /// "Pckt export" or "Generic CSV (Axio, bank statements, spreadsheets)".
  final String format;
  final List<String> warnings;
}

class CsvImportResult {
  const CsvImportResult({
    required this.imported,
    required this.duplicates,
    required this.newAccounts,
    required this.newCategories,
    required this.pairedTransfers,
  });

  final int imported, duplicates, newAccounts, newCategories, pairedTransfers;
}

/// Reads transaction CSVs: Pckt's own export (every column, so notes,
/// accounts, times, transfers and their pairs survive a round trip) and
/// other apps' exports such as Axio's, bank statements and hand-made
/// spreadsheets. Columns are recognised by name, in any order; dates in many
/// layouts, amounts either signed, with a type column, or in separate
/// debit / credit columns.
abstract final class CsvImporter {
  static String _norm(String h) => h.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

  static const _aliases = <String, List<String>>{
    'date': ['date', 'transactiondate', 'txndate', 'datetime', 'timestamp', 'paidon', 'valuedate', 'postingdate'],
    'time': ['time', 'transactiontime', 'txntime'],
    'amount': ['amount', 'transactionamount', 'amt', 'value', 'sum'],
    'debit': ['debit', 'debitamount', 'withdrawal', 'withdrawals', 'moneyout', 'paidout', 'dr', 'spent'],
    'credit': ['credit', 'creditamount', 'deposit', 'deposits', 'moneyin', 'paidin', 'cr', 'received'],
    'direction': ['direction', 'crdr', 'drcr'],
    'type': ['type', 'transactiontype', 'txntype', 'kind', 'entrytype'],
    'merchant': ['merchant', 'merchantname', 'description', 'payee', 'name', 'narration', 'particulars', 'details', 'to', 'title', 'vendor', 'counterparty', 'transactiondetails'],
    'category': ['category', 'categoryname', 'tag', 'tags'],
    'account': ['account', 'accountname', 'bankaccount', 'paymentaccount', 'wallet', 'card', 'fromaccount', 'bank'],
    'toAccount': ['toaccount', 'transferaccount', 'destinationaccount', 'transferto'],
    'note': ['note', 'notes', 'remark', 'remarks', 'memo', 'comment', 'comments'],
    'currency': ['currency', 'currencycode', 'ccy'],
    'reference': ['reference', 'referenceno', 'referencenumber', 'refno', 'utr', 'txnid', 'transactionid', 'rrn', 'chequeno'],
    'mode': ['mode', 'paymentmode', 'paymentmethod', 'method'],
    'convertedAmount': ['convertedamount'],
    'convertedCurrency': ['convertedcurrency'],
    'id': ['id'],
    'pairId': ['transferpairid'],
    'repaymentLinks': ['repaymentlinks', 'linkedto', 'splitlinks'],
  };

  static const _datePatterns = [
    'yyyy-MM-dd',
    'dd/MM/yyyy',
    'dd-MM-yyyy',
    'dd.MM.yyyy',
    'd/M/yyyy',
    'd-M-yyyy',
    'dd MMM yyyy',
    'd MMM yyyy',
    'dd-MMM-yyyy',
    'd-MMM-yyyy',
    'dd MMM, yyyy',
    'MMM d, yyyy',
    'MMM dd, yyyy',
    'MMMM d, yyyy',
    'EEE, d MMM yyyy',
    'dd/MM/yy',
    'dd-MM-yy',
    'd MMM yy',
    'yyyy/MM/dd',
    'MM/dd/yyyy',
  ];
  static const _timePatterns = [
    '',
    ' HH:mm:ss',
    ' HH:mm',
    ' h:mm a',
    ' hh:mm a',
    ' h:mm:ss a',
    ', h:mm a',
    ', HH:mm',
    ', HH:mm:ss',
    ' h.mm a',
  ];

  static final _formatCache = <String, DateFormat>{};

  static DateFormat _fmt(String p) => _formatCache.putIfAbsent(p, () => DateFormat(p, 'en_US'));

  /// Parses a date (optionally with a separate [time]) in any common layout.
  static DateTime? parseDate(String date, [String? time]) {
    var text = date.trim();
    if (text.isEmpty) return null;
    final t = time?.trim() ?? '';
    text = text.replaceAllMapped(RegExp(r'\b(am|pm)\b', caseSensitive: false), (m) => m.group(1)!.toUpperCase());
    final extra = t.replaceAllMapped(RegExp(r'\b(am|pm)\b', caseSensitive: false), (m) => m.group(1)!.toUpperCase());
    if (extra.isNotEmpty && !RegExp(r'\d:\d').hasMatch(text)) text = '$text $extra';
    final iso = DateTime.tryParse(text.replaceFirst(' ', 'T'));
    if (iso != null && RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch(text)) {
      return iso.isUtc ? iso.toLocal() : iso;
    }
    for (final tp in _timePatterns) {
      for (final dp in _datePatterns) {
        try {
          final d = _fmt('$dp$tp').parseStrict(text);
          if (d.year >= 1970) return d;
        } on FormatException {
          // try the next layout
        }
      }
    }
    return null;
  }

  /// "₹1,234.50", "(500.00)", "-12", "1.234,50", "250 Dr" → signed value
  /// text, or null. Returns the digits as `[-]123.45`, plus an optional
  /// Cr / Dr marker found next to it.
  static ({String digits, bool negative, bool? credit})? _amount(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return null;
    var negative = false;
    bool? credit;
    if (s.startsWith('(') && s.endsWith(')')) {
      negative = true;
      s = s.substring(1, s.length - 1);
    }
    final marker = RegExp(r'\b(cr|dr)\b\.?', caseSensitive: false).firstMatch(s);
    if (marker != null) {
      credit = marker.group(1)!.toLowerCase() == 'cr';
      s = s.replaceFirst(marker.group(0)!, '');
    }
    if (s.contains('-') || s.contains('−')) negative = true;
    s = s.replaceAll(RegExp(r'[^\d.,]'), '');
    if (s.isEmpty) return null;
    // European "1.234,50".
    if (RegExp(r'^\d{1,3}(\.\d{3})+,\d{1,2}$').hasMatch(s)) {
      s = s.replaceAll('.', '').replaceAll(',', '.');
    } else if (RegExp(r'^\d+,\d{1,2}$').hasMatch(s)) {
      s = s.replaceAll(',', '.');
    } else {
      s = s.replaceAll(',', '');
    }
    if (double.tryParse(s) == null) return null;
    return (digits: s, negative: negative, credit: credit);
  }

  static int? _minor(String digits, String currency) {
    final parts = digits.split('.');
    if (parts.length > 2) return null;
    final d = currencyDigits(currency);
    final whole = int.tryParse(parts[0].isEmpty ? '0' : parts[0]);
    if (whole == null) return null;
    var frac = parts.length == 2 ? parts[1] : '';
    frac = frac.length > d ? frac.substring(0, d) : frac.padRight(d, '0');
    final f = d == 0 ? 0 : int.tryParse(frac);
    if (f == null) return null;
    var unit = 1;
    for (var i = 0; i < d; i++) {
      unit *= 10;
    }
    return whole * unit + f;
  }

  static String? _clean(String? s) {
    final t = s?.trim();
    return t == null || t.isEmpty ? null : t;
  }

  /// Parses CSV [text]. Throws [BackupFormatException] when it has no
  /// recognisable date and amount columns.
  static CsvParseResult parse(String text, {String home = 'INR'}) {
    final table = decodeCsv(text).where((r) => r.any((c) => c.trim().isNotEmpty)).toList();
    if (table.length < 2) throw const BackupFormatException('The file has no transactions.');
    final header = table.first.map(_norm).toList();
    final col = <String, int>{};
    for (final e in _aliases.entries) {
      for (final alias in e.value) {
        final i = header.indexOf(alias);
        if (i >= 0 && !col.containsValue(i)) {
          col[e.key] = i;
          break;
        }
      }
    }
    // A "to" / "name" column can't also be the account.
    if (!col.containsKey('date')) {
      throw const BackupFormatException('No date column found. The first row should name the columns (Date, Amount…).');
    }
    if (!col.containsKey('amount') && !col.containsKey('debit') && !col.containsKey('credit')) {
      throw const BackupFormatException('No amount column found. The first row should name the columns (Date, Amount…).');
    }
    final isPckt = col.containsKey('id') || header.contains('yourshare') || header.contains('settledamount');
    final warnings = <String>[];

    String? cell(List<String> r, String k) {
      final i = col[k];
      return i == null || i >= r.length ? null : r[i];
    }

    // Does any row say which way the money went? If not, signs decide.
    final hasTypeInfo = col.containsKey('type') || col.containsKey('direction') || col.containsKey('debit') || col.containsKey('credit');
    final anyNegative = table.skip(1).any((r) => (cell(r, 'amount') ?? '').contains(RegExp(r'[-−(]')));
    if (!hasTypeInfo && !anyNegative) {
      warnings.add('The file does not say which entries are income, so every entry is imported as an expense.');
    }

    final rows = <CsvRow>[];
    var skipped = 0;
    for (final r in table.skip(1)) {
      final at = parseDate(cell(r, 'date') ?? '', cell(r, 'time'));
      if (at == null) {
        skipped++;
        continue;
      }
      final currency = () {
        final c = _clean(cell(r, 'currency'))?.toUpperCase();
        return c != null && isSupportedCurrency(c) ? c : home;
      }();

      // Amount and direction.
      TxnDirection? direction;
      int? minor;
      final debit = col.containsKey('debit') ? _amount(cell(r, 'debit') ?? '') : null;
      final credit = col.containsKey('credit') ? _amount(cell(r, 'credit') ?? '') : null;
      final amt = col.containsKey('amount') ? _amount(cell(r, 'amount') ?? '') : null;
      if (debit != null && (_minor(debit.digits, currency) ?? 0) > 0) {
        direction = TxnDirection.debit;
        minor = _minor(debit.digits, currency);
      } else if (credit != null && (_minor(credit.digits, currency) ?? 0) > 0) {
        direction = TxnDirection.credit;
        minor = _minor(credit.digits, currency);
      } else if (amt != null) {
        minor = _minor(amt.digits, currency);
        if (amt.credit != null) {
          direction = amt.credit! ? TxnDirection.credit : TxnDirection.debit;
        }
      }
      if (minor == null || minor <= 0) {
        skipped++;
        continue;
      }

      final type = (_clean(cell(r, 'type')) ?? '').toLowerCase();
      final dirText = (_clean(cell(r, 'direction')) ?? '').toLowerCase();
      var transfer = type.contains('transfer');
      if (direction == null) {
        bool? byWord(String w) {
          if (w.isEmpty) return null;
          if (RegExp(r'income|credit|received|deposit|refund|cashback|\bin\b|^cr$|inflow|salary').hasMatch(w)) return true;
          if (RegExp(r'expense|debit|spent|paid|payment|withdraw|purchase|\bout\b|^dr$|outflow|bill').hasMatch(w)) return false;
          return null;
        }

        final c = byWord(dirText) ?? byWord(type);
        if (c != null) {
          direction = c ? TxnDirection.credit : TxnDirection.debit;
        } else if (amt != null && amt.negative) {
          direction = TxnDirection.debit;
        } else if (amt != null && anyNegative && !hasTypeInfo) {
          direction = TxnDirection.credit;
        } else {
          direction = TxnDirection.debit;
        }
      }
      if (type.contains('transfer in') || type.contains('transfer from')) direction = TxnDirection.credit;
      if (type.contains('transfer out') || type.contains('transfer to')) direction = TxnDirection.debit;

      final cName = _clean(cell(r, 'category'));
      if (cName != null && cName.toLowerCase() == 'transfers') transfer = true;

      int? conv;
      final convCur = _clean(cell(r, 'convertedCurrency'))?.toUpperCase();
      final convAmt = _amount(cell(r, 'convertedAmount') ?? '');
      if (convAmt != null && convCur != null && isSupportedCurrency(convCur) && convCur != currency) {
        conv = _minor(convAmt.digits, convCur);
      }

      rows.add(
        CsvRow(
          at: at,
          amountMinor: minor,
          currency: currency,
          direction: direction,
          transfer: transfer,
          merchant: _clean(cell(r, 'merchant')),
          category: transfer ? null : cName,
          account: _clean(cell(r, 'account')),
          toAccount: _clean(cell(r, 'toAccount')),
          mode: _clean(cell(r, 'mode')),
          reference: _clean(cell(r, 'reference')),
          note: _clean(cell(r, 'note')),
          convertedMinor: conv != null && conv > 0 ? conv : null,
          convertedCurrency: conv != null && conv > 0 ? convCur : null,
          sourceId: int.tryParse(cell(r, 'id') ?? ''),
          pairSourceId: int.tryParse(cell(r, 'pairId') ?? ''),
          repaymentLinks: _clean(cell(r, 'repaymentLinks')),
        ),
      );
    }
    if (rows.isEmpty) throw const BackupFormatException('No readable transactions in this file.');
    if (skipped > 0) warnings.add('$skipped row${skipped == 1 ? '' : 's'} had an unreadable date or amount and will be skipped.');
    return CsvParseResult(
      rows: rows,
      skipped: skipped,
      format: isPckt ? 'Pckt export' : 'Generic CSV (Axio, bank statements, spreadsheets)',
      warnings: warnings,
    );
  }

  // ------------------------------------------------------------- importing

  static final _accountLabel = RegExp(r'^(.*?)\s*••\s*(\d{3,4})$');

  static AccountKind _kindFor(String name) {
    final n = name.toLowerCase();
    if (n.contains('cash')) return AccountKind.cash;
    if (n.contains('credit') || n.contains('card')) return AccountKind.creditCard;
    if (n.contains('wallet') || n.contains('paytm') || n.contains('gpay') || n.contains('phonepe')) return AccountKind.wallet;
    return AccountKind.bank;
  }

  static PaymentMode _modeFor(String? m) {
    final s = (m ?? '').toLowerCase();
    for (final v in PaymentMode.values) {
      if (v.name == s) return v;
    }
    if (s.contains('upi')) return PaymentMode.upi;
    if (s.contains('card')) return PaymentMode.card;
    if (s.contains('cash')) return PaymentMode.cash;
    if (s.contains('net')) return PaymentMode.netbanking;
    return PaymentMode.other;
  }

  /// Writes [rows] to [db] in one database transaction. Entries that already
  /// exist (same minute, amount, direction and merchant) are skipped, so
  /// importing the same file twice adds nothing. Unknown categories and
  /// accounts are created; transfer legs are paired.
  static Future<CsvImportResult> import(AppDatabase db, List<CsvRow> rows, {String home = 'INR'}) => db.transaction(() async {
    final cats = {for (final c in await db.allCategories()) c.name.toLowerCase(): c};
    final accounts = [...await db.allAccounts()];
    final transfersCat = await db.transfersCategoryId();
    var newAccounts = 0, newCategories = 0, duplicates = 0, imported = 0, paired = 0;

    Future<int?> accountId(String? label, String currency) async {
      if (label == null) return null;
      final m = _accountLabel.firstMatch(label);
      final name = (m?.group(1) ?? label).trim();
      final last4 = m?.group(2);
      for (final a in accounts) {
        if (a.name.toLowerCase() == name.toLowerCase() && (last4 == null || a.last4 == null || a.last4 == last4)) {
          return a.id;
        }
      }
      if (last4 != null) {
        final byLast4 = accounts.where((a) => a.last4 == last4).toList();
        if (byLast4.length == 1) return byLast4.single.id;
        final kind = _kindFor(name);
        final byKind = byLast4.where((a) => a.kind == kind).toList();
        if (byKind.length == 1) return byKind.single.id;
      }
      final color = Palette.categories[(accounts.length * 5 + 6) % Palette.categories.length].toARGB32();
      final id = await db.addAccount(name: name, kind: _kindFor(name), color: color, currency: currency);
      if (last4 != null) {
        await (db.update(db.accounts)..where((a) => a.id.equals(id))).write(AccountsCompanion(last4: Value(last4)));
      }
      final created = await db.accountById(id);
      if (created != null) accounts.add(created);
      newAccounts++;
      return id;
    }

    Future<int?> categoryId(String? name, bool income) async {
      if (name == null) return null;
      final hit = cats[name.toLowerCase()];
      if (hit != null) return hit.id;
      final color = Palette.categories[cats.length % Palette.categories.length].toARGB32();
      final id = await db.addCategory(name: name, icon: 'other', color: color, isIncome: income);
      final created = await (db.select(db.categories)..where((c) => c.id.equals(id))).getSingle();
      cats[name.toLowerCase()] = created;
      newCategories++;
      return id;
    }

    final newIdBySource = <int, int>{};
    final pendingPairs = <(int, int)>[];
    final pendingRepayments = <(int, int, int)>[];
    final importedTransfers = <int>[];
    final toAccountFor = <int, int>{};
    // Pre-existing DB duplicate quota per (minute, amount, direction, merchant)
    // so identical same-day entries within one CSV aren't dropped while re-imports remain idempotent.
    final existingQuota = <(int, int, TxnDirection, String), int>{};

    for (final r in rows) {
      final minuteKey = DateTime(r.at.year, r.at.month, r.at.day, r.at.hour, r.at.minute).millisecondsSinceEpoch;
      final dupKey = (minuteKey, r.amountMinor, r.direction, (r.merchant ?? '').trim().toLowerCase());
      final left = existingQuota[dupKey] ??= await db.countSimilarTxns(
        at: r.at,
        amountMinor: r.amountMinor,
        direction: r.direction,
        merchant: r.merchant,
      );
      if (left > 0) {
        existingQuota[dupKey] = left - 1;
        duplicates++;
        continue;
      }
      final acct = await accountId(r.account, r.currency);
      final acctHint = r.account == null ? null : _accountLabel.firstMatch(r.account!)?.group(2);
      final cat = r.transfer ? transfersCat : await categoryId(r.category, r.direction == TxnDirection.credit);
      final id = await db.into(db.transactions).insert(
        TransactionsCompanion.insert(
          amountMinor: r.amountMinor,
          currency: Value(r.currency),
          convertedMinor: Value(r.convertedMinor),
          convertedCurrency: Value(r.convertedCurrency),
          direction: r.direction,
          occurredAt: r.at,
          merchant: Value(r.merchant),
          note: Value(r.note),
          categoryId: Value(cat),
          accountId: Value(acct),
          accountHint: Value(acctHint),
          mode: _modeFor(r.mode),
          reference: Value(r.reference),
          status: TxnStatus.confirmed,
          isTransfer: Value(r.transfer),
          categoryLocked: const Value(true),
        ),
      );
      await db.into(db.rawMessages).insert(
        RawMessagesCompanion.insert(
          source: SourceKind.manual,
          externalId: 'import-$id',
          sender: 'Import',
          body: 'Imported from CSV',
          receivedAt: DateTime.now(),
          parseStatus: ParseStatus.parsed,
          transactionId: Value(id),
        ),
      );
      imported++;
      if (r.sourceId != null) newIdBySource[r.sourceId!] = id;
      if (r.repaymentLinks != null && r.sourceId != null) {
        for (final entry in r.repaymentLinks!.split(';')) {
          final parts = entry.trim().split(':');
          if (parts.length == 2) {
            final recSrcId = int.tryParse(parts[0].trim());
            final amtParsed = _amount(parts[1].trim());
            if (recSrcId != null && amtParsed != null) {
              final linkMinor = _minor(amtParsed.digits, r.currency);
              if (linkMinor != null && linkMinor > 0) {
                pendingRepayments.add((r.sourceId!, recSrcId, linkMinor));
              }
            }
          }
        }
      }
      if (r.transfer) {
        importedTransfers.add(id);
        if (r.pairSourceId != null && r.sourceId != null) pendingPairs.add((r.sourceId!, r.pairSourceId!));
        final to = await accountId(r.toAccount, r.currency);
        if (to != null) toAccountFor[id] = to;
      }
    }

    // 1. Legs that a Pckt export linked.
    final done = <int>{};
    for (final (a, b) in pendingPairs) {
      final x = newIdBySource[a], y = newIdBySource[b];
      if (x == null || y == null || done.contains(x) || done.contains(y)) continue;
      await db.pairTransfer(x, y);
      done.addAll([x, y]);
      paired++;
    }
    // 2. A row that names both accounts: create the other side.
    for (final e in toAccountFor.entries) {
      if (done.contains(e.key)) continue;
      final t = await db.txnById(e.key);
      if (t == null || t.accountId == e.value) continue;
      await db.convertToTransfer(e.key, otherAccountId: e.value);
      done.add(e.key);
      paired++;
    }
    // 3. Remaining transfer legs: pair a debit with an equal credit elsewhere.
    for (final id in importedTransfers) {
      if (done.contains(id)) continue;
      final t = await db.txnById(id);
      if (t == null || t.transferPairId != null) continue;
      final others = (await db.transferPairCandidates(t))
          .where((o) => o.isTransfer && o.accountId != t.accountId && !done.contains(o.id))
          .toList();
      if (others.isEmpty) continue;
      await db.pairTransfer(id, others.first.id);
      done.addAll([id, others.first.id]);
      paired++;
    }
    // 4. Restore split / repayment links exported in `repayment_links`.
    for (final (paySrc, recSrc, linkMinor) in pendingRepayments) {
      final payId = newIdBySource[paySrc];
      final recId = newIdBySource[recSrc];
      if (payId != null && recId != null) {
        await db.linkRepayment(paymentId: payId, receivedId: recId, amountMinor: linkMinor);
      }
    }
    return CsvImportResult(
      imported: imported,
      duplicates: duplicates,
      newAccounts: newAccounts,
      newCategories: newCategories,
      pairedTransfers: paired,
    );
  });
}
