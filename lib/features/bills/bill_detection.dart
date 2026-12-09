import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/currency.dart';
import '../../data/db/database.dart';
import '../../providers.dart';
import '../../providers_extra.dart';
import '../recurring/recurring_detector.dart';
import 'bill_schedule.dart';

/// A bill or subscription the app noticed in the user's transactions (which
/// come from SMS and email) but that isn't in Bills yet.
class BillSuggestion {
  const BillSuggestion({
    required this.name,
    required this.frequency,
    required this.typicalMinor,
    required this.nextDue,
    required this.isSubscription,
    required this.payments,
    this.categoryId,
    this.accountId,
    this.currency,
  });

  final String name;
  final String frequency;
  final int typicalMinor;
  final DateTime nextDue;
  final bool isSubscription;
  final int? categoryId;
  final int? accountId;
  final String? currency;

  /// The payments already made, oldest first.
  final List<Transaction> payments;

  String get key => normalizeBillName(name);
}

String normalizeBillName(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();

/// Matches normalized bill/merchant names without false-matching tiny 2-3 char
/// words like "air" against "airtel" or "one" against "google one".
bool sameBillName(String a, String b) {
  final na = normalizeBillName(a);
  final nb = normalizeBillName(b);
  if (na.isEmpty || nb.isEmpty) return false;
  if (na == nb) return true;
  if (na.length >= 4 && nb.length >= 4 && (na.contains(nb) || nb.contains(na))) return true;
  final ta = na.split(' ').where((t) => t.length >= 3).toSet();
  final tb = nb.split(' ').where((t) => t.length >= 3).toSet();
  if (ta.isEmpty || tb.isEmpty) return false;
  final shorter = ta.length <= tb.length ? ta : tb;
  final longer = ta.length <= tb.length ? tb : ta;
  if (shorter.length == 1 && shorter.single.length < 4) return false;
  return longer.containsAll(shorter);
}

final _billWords = RegExp(
  r'\b(emi|loan|insurance|premium|lic|rent|electricity|power|water|gas|broadband|wifi|fibre|fiber|dth|recharge|'
  r'postpaid|mandate|autopay|auto pay|nach|ecs|standing instruction|subscription|membership|renewal|'
  r'netflix|spotify|prime|hotstar|disney|youtube|google one|icloud|apple|gym|sip|mutual fund|credit card)\b',
);

final _subscriptionWords = RegExp(
  r'\b(netflix|spotify|prime|hotstar|disney|youtube|google|icloud|apple|subscription|membership|gym|zee5|sony ?liv|'
  r'jio ?cinema|audible|canva|chatgpt|openai|notion|adobe|microsoft|dropbox|linkedin)\b',
);

DateTime _nextAfter(DateTime last, String frequency, DateTime today) {
  var d = advanceDue(dateOnly(last), frequency);
  var guard = 0;
  while (d.isBefore(dateOnly(today)) && guard++ < 400) {
    d = advanceDue(d, frequency);
  }
  return d;
}

String _frequencyOf(String cadence) => cadence; // weekly / monthly / quarterly share their names

/// Finds repeating payments to add as bills: steady cadence + similar amount
/// (the shared recurring detector, 3+ payments), plus two-payment matches
/// when the merchant text looks like a bill (EMI, insurance, Netflix, rent,
/// autopay / mandate…). Names already in [existingNames] or [dismissed] are skipped.
List<BillSuggestion> suggestBills(
  List<TxnView> txns, {
  required DateTime today,
  required Set<String> existingNames,
  required Set<String> dismissed,
}) {
  bool known(String key) =>
      key.isEmpty ||
      dismissed.contains(key) ||
      existingNames.any((e) => sameBillName(e, key));

  final out = <BillSuggestion>[];
  final usedKeys = <String>{};

  for (final r in detectRecurring(txns, today: today)) {
    final key = normalizeBillName(r.name);
    if (known(key) || r.payments.isEmpty) continue;
    final frequency = _frequencyOf(r.cadence);
    final last = r.payments.last;
    usedKeys.add(key);
    out.add(
      BillSuggestion(
        name: r.name,
        frequency: frequency,
        typicalMinor: r.typicalMinor,
        nextDue: _nextAfter(last.txn.occurredAt, frequency, today),
        isSubscription: _subscriptionWords.hasMatch(key),
        categoryId: r.category?.id ?? last.txn.categoryId,
        accountId: last.txn.accountId,
        currency: Currencies.home,
        payments: [for (final v in r.payments) v.txn],
      ),
    );
  }

  // Looser pass: two payments are enough when the text says "bill".
  final debits = txns.where((v) => !v.txn.isTransfer && v.txn.direction == TxnDirection.debit && v.txn.homeMinor != null);
  final groups = groupBy(debits, (TxnView v) => normalizeBillName(v.txn.merchant ?? v.txn.counterparty ?? ''));
  for (final e in groups.entries) {
    if (e.value.length < 2 || usedKeys.contains(e.key) || known(e.key)) continue;
    final hay = '${e.key} ${e.value.map((v) => v.txn.note ?? '').join(' ').toLowerCase()}';
    if (!_billWords.hasMatch(hay)) continue;
    final sorted = e.value.sortedBy((v) => v.txn.occurredAt);
    final tail = sorted.sublist(sorted.length - 2);
    final a = tail[0].txn.homeMinor!, b = tail[1].txn.homeMinor!;
    if ((a - b).abs() > (a > b ? a : b) * 0.35) continue;
    final gap = tail[1].txn.occurredAt.difference(tail[0].txn.occurredAt).inHours / 24;
    final frequency = gap >= 25 && gap <= 36
        ? 'monthly'
        : gap >= 80 && gap <= 100
        ? 'quarterly'
        : gap >= 350 && gap <= 380
        ? 'yearly'
        : null;
    if (frequency == null) continue;
    final last = tail[1];
    if (_nextAfter(last.txn.occurredAt, frequency, today).difference(today).inDays > 400) continue;
    final periodDays = frequency == 'monthly' ? 31 : frequency == 'quarterly' ? 92 : 366;
    if (today.difference(last.txn.occurredAt).inDays > periodDays * 2) continue;
    out.add(
      BillSuggestion(
        name: last.txn.merchant ?? last.txn.counterparty ?? e.key,
        frequency: frequency,
        typicalMinor: b,
        nextDue: _nextAfter(last.txn.occurredAt, frequency, today),
        isSubscription: _subscriptionWords.hasMatch(e.key),
        categoryId: last.txn.categoryId,
        accountId: last.txn.accountId,
        currency: Currencies.home,
        payments: [for (final v in tail) v.txn],
      ),
    );
  }
  out.sort((a, b) => a.nextDue.compareTo(b.nextDue));
  return out;
}

const _dismissedKey = 'bills.dismissedSuggestions';

/// Suggestions the user said "not a bill" to.
class DismissedBillSuggestions extends Notifier<Set<String>> {
  @override
  Set<String> build() => (ref.read(prefsProvider).getStringList(_dismissedKey) ?? const <String>[]).toSet();

  Future<void> dismiss(String key) async {
    state = {...state, key};
    await ref.read(prefsProvider).setStringList(_dismissedKey, state.toList());
  }
}

final dismissedBillSuggestionsProvider =
    NotifierProvider<DismissedBillSuggestions, Set<String>>(DismissedBillSuggestions.new);

final _detectionTxnsProvider = StreamProvider<List<TxnView>>((ref) {
  final now = DateTime.now();
  return ref
      .watch(databaseProvider)
      .watchTxns(from: DateTime(now.year, now.month - 13, now.day), to: now.add(const Duration(days: 1)));
});

/// Recurring bills / subscriptions found in the transactions, not yet added.
final billSuggestionsProvider = Provider<List<BillSuggestion>>((ref) {
  ref.watch(homeCurrencyProvider);
  final txns = ref.watch(_detectionTxnsProvider).value;
  if (txns == null) return const [];
  final now = DateTime.now();
  return suggestBills(
    txns,
    today: DateTime(now.year, now.month, now.day),
    existingNames: {for (final b in ref.watch(billsProvider).value ?? const <Bill>[]) normalizeBillName(b.name)},
    dismissed: ref.watch(dismissedBillSuggestionsProvider),
  );
});
