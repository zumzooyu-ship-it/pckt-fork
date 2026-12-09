import 'package:drift/drift.dart';

import 'database.dart';
import 'extras.dart';

/// Database operations added after schema v5 (no schema change): converting
/// a transaction to / from a self-transfer, keeping both legs in step, and
/// the lookups the activity filters and CSV import need.
extension DbExtras2 on AppDatabase {
  Future<int?> transfersCategoryId() async {
    final c = await (select(categories)..where((c) => c.seedName.equals('Transfers'))).getSingleOrNull();
    return c?.id;
  }

  Future<Account?> accountById(int id) => (select(accounts)..where((a) => a.id.equals(id))).getSingleOrNull();

  /// Turns [id] into one leg of a self-transfer.
  ///
  /// * [pairWithId]: an existing opposite transaction that is the other leg.
  /// * otherwise, when [otherAccountId] is given and this transaction has no
  ///   partner yet, the matching leg is created on that account (same amount,
  ///   time and note, opposite direction).
  /// * an already-paired transfer just has its partner moved to
  ///   [otherAccountId].
  ///
  /// Both legs end up in the Transfers category, locked, and out of spend /
  /// income totals. Repayment links on the transaction are removed (a
  /// transfer can't be split).
  Future<void> convertToTransfer(int id, {int? otherAccountId, int? pairWithId}) => transaction(() async {
    final t = await txnById(id);
    if (t == null) return;
    final cat = await transfersCategoryId();
    final isOut = t.direction == TxnDirection.debit;
    final other = otherAccountId == null ? null : await accountById(otherAccountId);
    final me = t.accountId == null ? null : await accountById(t.accountId!);

    var partnerId = pairWithId ?? t.transferPairId;
    if (partnerId == null && other != null && other.id != t.accountId) {
      partnerId = await into(transactions).insert(
        TransactionsCompanion.insert(
          amountMinor: t.amountMinor,
          currency: Value(t.currency),
          direction: isOut ? TxnDirection.credit : TxnDirection.debit,
          occurredAt: t.occurredAt,
          merchant: Value(isOut ? 'Transfer from ${me?.name ?? 'my account'}' : 'Transfer to ${me?.name ?? 'my account'}'),
          note: Value(t.note),
          categoryId: Value(cat),
          accountId: Value(other.id),
          mode: PaymentMode.other,
          status: TxnStatus.confirmed,
          isTransfer: const Value(true),
          categoryLocked: const Value(true),
        ),
      );
      await into(rawMessages).insert(
        RawMessagesCompanion.insert(
          source: SourceKind.manual,
          externalId: 'manual-$partnerId',
          sender: 'You',
          body: 'Added manually (transfer)',
          receivedAt: DateTime.now(),
          parseStatus: ParseStatus.parsed,
          transactionId: Value(partnerId),
        ),
      );
    } else if (partnerId != null && other != null) {
      await (update(transactions)..where((x) => x.id.equals(partnerId!))).write(
        TransactionsCompanion(accountId: Value(other.id)),
      );
    }

    // A transfer can't be split with friends.
    final links = await (select(txnLinks)..where((l) => l.paymentId.equals(id) | l.receivedId.equals(id))).get();
    if (links.isNotEmpty) {
      await (delete(txnLinks)..where((l) => l.paymentId.equals(id) | l.receivedId.equals(id))).go();
      for (final l in links) {
        await recomputeLinked(l.paymentId);
        await recomputeLinked(l.receivedId);
      }
    }

    await (update(transactions)..where((x) => x.id.equals(id))).write(
      TransactionsCompanion(
        isTransfer: const Value(true),
        categoryId: cat == null ? const Value.absent() : Value(cat),
        categoryLocked: const Value(true),
        merchant: t.merchant == null && other != null
            ? Value('Transfer ${isOut ? 'to' : 'from'} ${other.name}')
            : const Value.absent(),
      ),
    );
    if (partnerId != null) {
      await pairTransfer(id, partnerId);
      await (update(transactions)..where((x) => x.id.equals(partnerId!))).write(
        TransactionsCompanion(
          categoryId: cat == null ? const Value.absent() : Value(cat),
          categoryLocked: const Value(true),
        ),
      );
    }
  });

  /// Makes a transfer an ordinary expense / income again. The Transfers
  /// category is cleared so it can be re-categorised. With [alsoPair] the
  /// other leg is reverted too; otherwise it stays a (now unpaired) transfer.
  Future<void> revertTransfer(int id, {bool alsoPair = false}) => transaction(() async {
    final t = await txnById(id);
    if (t == null) return;
    final cat = await transfersCategoryId();
    final ids = [id, if (alsoPair && t.transferPairId != null) t.transferPairId!];
    await unpairTransfer(id);
    for (final x in ids) {
      final row = await txnById(x);
      final wasTransfersCat = row != null && row.categoryId != null && row.categoryId == cat;
      await (update(transactions)..where((r) => r.id.equals(x))).write(
        TransactionsCompanion(
          isTransfer: const Value(false),
          categoryId: wasTransfersCat ? const Value(null) : const Value.absent(),
          categoryLocked: wasTransfersCat ? const Value(false) : const Value.absent(),
        ),
      );
    }
  });

  /// After editing one leg of a paired transfer: the other leg follows its
  /// amount, currency, time and note, so the two never disagree.
  Future<void> syncTransferPair(int id) async {
    final t = await txnById(id);
    if (t == null || !t.isTransfer || t.transferPairId == null) return;
    await (update(transactions)..where((x) => x.id.equals(t.transferPairId!))).write(
      TransactionsCompanion(
        amountMinor: Value(t.amountMinor),
        currency: Value(t.currency),
        direction: Value(t.direction == TxnDirection.debit ? TxnDirection.credit : TxnDirection.debit),
        occurredAt: Value(t.occurredAt),
        note: Value(t.note),
      ),
    );
  }

  /// Transactions in [from, to) — used by the Activity date filter so ranges
  /// older than the newest 2000 transactions still work.
  Stream<List<TxnView>> watchTxnRange(DateTime? from, DateTime? to) => watchTxns(from: from, to: to);

  /// Number of matching transactions (same minute, amount, direction and
  /// merchant, ignoring case) currently stored.
  Future<int> countSimilarTxns({
    required DateTime at,
    required int amountMinor,
    required TxnDirection direction,
    String? merchant,
  }) async {
    final start = DateTime(at.year, at.month, at.day, at.hour, at.minute);
    final rows = await (select(transactions)
          ..where(
            (t) =>
                t.amountMinor.equals(amountMinor) &
                t.direction.equalsValue(direction) &
                t.occurredAt.isBiggerOrEqualValue(start) &
                t.occurredAt.isSmallerThanValue(start.add(const Duration(minutes: 1))),
          ))
        .get();
    final m = (merchant ?? '').trim().toLowerCase();
    return rows.where((r) => (r.merchant ?? '').trim().toLowerCase() == m).length;
  }

  /// True when an identical transaction (same minute, amount, direction and
  /// merchant, ignoring case) is already stored — keeps CSV re-imports idempotent.
  Future<bool> hasSimilarTxn({
    required DateTime at,
    required int amountMinor,
    required TxnDirection direction,
    String? merchant,
  }) async =>
      await countSimilarTxns(at: at, amountMinor: amountMinor, direction: direction, merchant: merchant) > 0;
}
