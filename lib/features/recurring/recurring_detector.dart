import 'package:collection/collection.dart';

import '../../data/db/database.dart';
import '../bills/bill_detection.dart';
import '../bills/bill_schedule.dart';

/// A subscription or other payment that repeats at a steady cadence.
class RecurringPayment {
  const RecurringPayment({
    required this.name,
    required this.cadence,
    required this.periodDays,
    required this.typicalMinor,
    required this.count,
    required this.last,
    this.category,
    this.payments = const [],
  });

  final String name;

  /// 'weekly', 'monthly' or 'quarterly'.
  final String cadence;
  final int periodDays;

  /// Median amount of the matching payments, in home-currency minor units.
  final int typicalMinor;
  final int count;
  final DateTime last;
  final Category? category;

  /// The matching payments, oldest first.
  final List<TxnView> payments;

  DateTime get next => advanceDue(dateOnly(last), cadence);

  /// Cost normalised to an average month (30.4 days), in home-currency
  /// minor units.
  double get monthlyCostMinor => typicalMinor * 30.4 / periodDays;

  /// True when the next payment date has already passed.
  bool isOverdue(DateTime today) => next.isBefore(DateTime(today.year, today.month, today.day));
}

/// Sum of [RecurringPayment.monthlyCostMinor], rounded to minor units.
int monthlyTotalMinor(Iterable<RecurringPayment> found) =>
    found.fold<double>(0, (s, r) => s + r.monthlyCostMinor).round();

String _recurringKey(TxnView v) {
  final raw = (v.txn.merchant ?? v.txn.counterparty ?? '').trim();
  if (raw.isEmpty) return '';
  final low = raw.toLowerCase();
  if (low == 'debit' || low == 'credit' || low == 'upi' || low == 'payment') return '';
  // Strip payment gateway prefixes like INFLOWPAY*, INFLWPAY*, PYU*, RAZ*, PAYTM*
  final stripped = raw
      .replaceAll(RegExp(r'^[A-Za-z0-9]{2,12}\*\s*'), '')
      .replaceAll(RegExp(r'\b(subscription|payments?\s*ban(?:k)?|limited|ltd|pvt|private|india|bill|recharge)\b', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final norm = normalizeBillName(stripped.isEmpty ? raw : stripped);
  return norm.isEmpty ? low : norm;
}

/// Detects subscriptions & recurring payments across both normalized merchant
/// names (e.g. `INFLOWPAY* TORBOX` + `INFLWPAY* TORBOX` + `TORBOX SUBSCRIPTION`)
/// and identical recurring bill amounts across gateways (e.g. ₹824.82 Airtel Wi-Fi).
List<RecurringPayment> detectRecurring(List<TxnView> txns, {required DateTime today}) {
  const cadences = [('weekly', 7, 5, 9), ('monthly', 30, 24, 38), ('quarterly', 91, 78, 105)];
  final debits = txns
      .where((v) => !v.txn.isTransfer && v.txn.direction == TxnDirection.debit && v.txn.homeMinor != null)
      .toList();

  final out = <RecurringPayment>[];
  final usedTxnIds = <int>{};

  RecurringPayment? tryBuild(List<TxnView> bucket, {required String fallbackName, required double tolerance}) {
    if (bucket.length < 2) return null;
    final sorted = bucket.sortedBy((v) => v.txn.occurredAt);
    final amounts = sorted.map((v) => v.txn.homeMinor!).sorted((a, b) => a.compareTo(b));
    final median = amounts[amounts.length ~/ 2];
    if (median <= 0) return null;
    final similar = sorted.where((v) => (v.txn.homeMinor! - median).abs() <= median * tolerance).toList();
    if (similar.length < 2) return null;
    final gaps = [
      for (var i = 1; i < similar.length; i++)
        similar[i].txn.occurredAt.difference(similar[i - 1].txn.occurredAt).inHours / 24,
    ];
    for (final (label, period, lo, hi) in cadences) {
      final minCount = label == 'quarterly' ? 2 : 3;
      if (similar.length < minCount) continue;
      final fitting = gaps.where((g) => g >= lo && g <= hi).length;
      final minFitting = label == 'quarterly' ? 1 : 2;
      if (fitting < minFitting || fitting / gaps.length < 0.55) continue;
      final last = similar.last.txn.occurredAt;
      if (today.difference(last).inDays > period * 2 + hi - period) break;
      final displayName = similar.last.txn.merchant ?? similar.last.txn.counterparty ?? fallbackName;
      return RecurringPayment(
        name: displayName,
        cadence: label,
        periodDays: period,
        typicalMinor: median,
        count: similar.length,
        last: last,
        category: similar.last.category,
        payments: similar,
      );
    }
    return null;
  }

  // Pass 1: Group by normalized merchant key (±20% amount tolerance).
  final byMerchant = groupBy(debits, _recurringKey);
  for (final e in byMerchant.entries) {
    if (e.key.isEmpty || e.value.length < 2) continue;
    final rp = tryBuild(e.value, fallbackName: e.key, tolerance: 0.20);
    if (rp != null) {
      out.add(rp);
      for (final p in rp.payments) {
        usedTxnIds.add(p.txn.id);
      }
    }
  }

  // Pass 2: Group remaining non-round bills by exact amount (e.g., ₹824.82 paid via Airtel/Paytm).
  final remaining = debits.where((v) => !usedTxnIds.contains(v.txn.id) && v.txn.homeMinor! >= 10000).toList();
  final byExactAmount = groupBy(remaining, (TxnView v) => v.txn.homeMinor!);
  for (final e in byExactAmount.entries) {
    // Skip round cash-like amounts like ₹200 / ₹500 unless they share a category like Subscriptions/Bills/Mobile
    final isRound = e.key % 10000 == 0;
    final list = e.value;
    if (list.length < 3) continue;
    if (isRound) {
      final catName = (list.last.category?.name ?? '').toLowerCase();
      if (!catName.contains('sub') && !catName.contains('bill') && !catName.contains('mobile') && !catName.contains('rent')) {
        continue;
      }
    }
    final rp = tryBuild(list, fallbackName: list.last.category?.name ?? 'Recurring bill', tolerance: 0.02);
    if (rp != null) {
      out.add(rp);
      for (final p in rp.payments) {
        usedTxnIds.add(p.txn.id);
      }
    }
  }

  out.sort((a, b) => b.monthlyCostMinor.compareTo(a.monthlyCostMinor));
  return out;
}
