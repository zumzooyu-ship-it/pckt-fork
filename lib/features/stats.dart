import '../data/db/database.dart';

class CategoryTotal {
  const CategoryTotal(this.category, this.amount);
  final Category? category;
  final int amount;
}

class PaymentModeTotal {
  const PaymentModeTotal(this.mode, this.amount, this.count);
  final PaymentMode mode;
  final int amount;
  final int count;
}

/// Aggregates for one month, in the home currency. Transfers are excluded
/// everywhere; foreign transactions count once they have a home-currency
/// amount and are tallied in [unconverted] until then.
class MonthStats {
  MonthStats(List<TxnView> txns, DateTime month)
    : daily = List.filled(DateTime(month.year, month.month + 1, 0).day, 0) {
    final byCat = <int?, CategoryTotal>{};
    final byIncomeCat = <int?, CategoryTotal>{};
    final byMode = <PaymentMode, (int, int)>{};
    for (final v in txns) {
      final t = v.txn;
      if (t.isTransfer) continue;
      final amount = t.homeMinor;
      if (amount == null) {
        unconverted++;
        continue;
      }
      if (t.direction == TxnDirection.credit) {
        income += amount;
        final prev = byIncomeCat[t.categoryId];
        byIncomeCat[t.categoryId] = CategoryTotal(v.category, (prev?.amount ?? 0) + amount);
        continue;
      }
      spent += amount;
      count++;
      if (t.occurredAt.year == month.year && t.occurredAt.month == month.month) {
        daily[t.occurredAt.day - 1] += amount;
      }
      final prev = byCat[t.categoryId];
      byCat[t.categoryId] = CategoryTotal(v.category, (prev?.amount ?? 0) + amount);
      final pm = byMode[t.mode];
      byMode[t.mode] = ((pm?.$1 ?? 0) + amount, (pm?.$2 ?? 0) + 1);
    }
    categories = byCat.values.toList()..sort((a, b) => b.amount.compareTo(a.amount));
    incomeCategories = byIncomeCat.values.toList()..sort((a, b) => b.amount.compareTo(a.amount));
    paymentModes = [
      for (final e in byMode.entries) PaymentModeTotal(e.key, e.value.$1, e.value.$2),
    ]..sort((a, b) => b.amount.compareTo(a.amount));
  }

  int spent = 0;
  int income = 0;
  int count = 0;

  /// Foreign-currency transactions left out because they have no amount in
  /// the home currency yet.
  int unconverted = 0;
  final List<int> daily;
  late final List<CategoryTotal> categories;
  late final List<CategoryTotal> incomeCategories;
  late final List<PaymentModeTotal> paymentModes;

  int get net => income - spent;
}

class MerchantTotal {
  const MerchantTotal(this.name, this.amount, this.count, this.category);
  final String name;
  final int amount;
  final int count;
  final Category? category;
}

String _bestDisplay(String current, String next) {
  final cHasLower = current != current.toUpperCase();
  final nHasLower = next != next.toUpperCase();
  if (!cHasLower && nHasLower) return next;
  return current;
}

List<MerchantTotal> topMerchants(List<TxnView> txns, {int take = 5}) {
  final m = <String, ({String label, int amount, int count, Category? category})>{};
  for (final v in txns) {
    final t = v.txn;
    final amount = t.homeMinor;
    final raw = t.merchant?.trim();
    if (t.isTransfer || t.direction == TxnDirection.credit || raw == null || raw.isEmpty || amount == null) {
      continue;
    }
    final key = raw.toLowerCase();
    final prev = m[key];
    m[key] = (
      label: prev == null ? raw : _bestDisplay(prev.label, raw),
      amount: (prev?.amount ?? 0) + amount,
      count: (prev?.count ?? 0) + 1,
      category: prev?.category ?? v.category,
    );
  }
  final list = [for (final e in m.values) MerchantTotal(e.label, e.amount, e.count, e.category)]
    ..sort((a, b) => b.amount.compareTo(a.amount));
  return list.take(take).toList();
}

enum TxnGroupBy { merchant, note }

class TxnGroup {
  const TxnGroup({
    required this.label,
    required this.spent,
    required this.received,
    required this.txns,
    this.category,
  });

  final String label;
  final int spent;
  final int received;
  final List<TxnView> txns;
  final Category? category;

  int get totalAbs => spent > 0 ? spent : received;
}

/// Groups [txns] case-insensitively by merchant/counterparty header or by note.
List<TxnGroup> groupTxnsBy(List<TxnView> txns, {required TxnGroupBy by}) {
  final buckets = <String, ({String label, int spent, int received, List<TxnView> list, Category? cat})>{};
  for (final v in txns) {
    final t = v.txn;
    final raw = switch (by) {
      TxnGroupBy.merchant =>
        _firstNonBlank([t.merchant, t.counterparty, t.note]) ?? (t.isTransfer ? 'Self-transfer' : 'Other'),
      TxnGroupBy.note =>
        _firstNonBlank([t.note, t.counterparty, t.merchant]) ?? 'No note',
    };
    final key = raw.toLowerCase();
    final amt = t.homeMinor ?? 0;
    final prev = buckets[key];
    if (prev == null) {
      buckets[key] = (
        label: raw,
        spent: t.direction == TxnDirection.debit && !t.isTransfer ? amt : 0,
        received: t.direction == TxnDirection.credit && !t.isTransfer ? amt : 0,
        list: [v],
        cat: v.category,
      );
    } else {
      prev.list.add(v);
      buckets[key] = (
        label: _bestDisplay(prev.label, raw),
        spent: prev.spent + (t.direction == TxnDirection.debit && !t.isTransfer ? amt : 0),
        received: prev.received + (t.direction == TxnDirection.credit && !t.isTransfer ? amt : 0),
        list: prev.list,
        cat: prev.cat ?? v.category,
      );
    }
  }
  return [
    for (final b in buckets.values)
      TxnGroup(label: b.label, spent: b.spent, received: b.received, txns: b.list, category: b.cat),
  ]..sort((a, b) => (b.spent + b.received).compareTo(a.spent + a.received));
}

String? _firstNonBlank(List<String?> options) {
  for (final o in options) {
    final trimmed = o?.trim();
    if (trimmed != null && trimmed.isNotEmpty) return trimmed;
  }
  return null;
}
