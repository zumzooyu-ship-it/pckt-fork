import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/theme/icons.dart';
import '../../data/db/database.dart';
import '../../data/db/extras.dart';
import '../../providers.dart';
import '../../ui/widgets.dart';
import 'bill_detection.dart';

/// Payments already linked to some bill, so one transaction isn't used twice.
final allBillPaymentsProvider = StreamProvider<List<BillPayment>>((ref) => ref.watch(databaseProvider).watchAllBillPayments());

final billPaymentsProvider = StreamProvider.family<List<BillPayment>, int>(
  (ref, billId) => ref.watch(databaseProvider).watchBillPayments(billId),
);

final _candidatesProvider = StreamProvider.autoDispose<List<TxnView>>((ref) {
  return ref.watch(databaseProvider).watchTxns(limit: 10000);
});

/// "Mark as paid": pick the bank transaction that paid this bill and link it.
/// Its amount does not have to match the bill's (the bill amount is only a
/// reference). [advance] moves the due date on; back-filling an old month
/// passes `false` together with the [cycleDue] it settles.
Future<bool> showMarkPaidSheet(
  BuildContext context,
  Bill bill, {
  DateTime? cycleDue,
  bool advance = true,
}) async {
  final done = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      maxChildSize: 0.95,
      builder: (_, scroll) => _MarkPaidSheet(bill: bill, cycleDue: cycleDue ?? bill.nextDue, advance: advance, scroll: scroll),
    ),
  );
  return done == true;
}

class _MarkPaidSheet extends ConsumerStatefulWidget {
  const _MarkPaidSheet({required this.bill, required this.cycleDue, required this.advance, required this.scroll});
  final Bill bill;
  final DateTime cycleDue;
  final bool advance;
  final ScrollController scroll;

  @override
  ConsumerState<_MarkPaidSheet> createState() => _MarkPaidSheetState();
}

class _MarkPaidSheetState extends ConsumerState<_MarkPaidSheet> {
  final _search = TextEditingController();
  late DateTime _manualPaidDate = widget.advance ? DateTime.now() : widget.cycleDue;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _link(TxnView v) async {
    await ref.read(databaseProvider).markBillPaid(
      widget.bill,
      transactionId: v.txn.id,
      cycleDue: widget.cycleDue,
      advance: widget.advance,
    );
    if (!mounted) return;
    Navigator.pop(context, true);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('${widget.bill.name} paid · ${money(v.txn.amountMinor, currency: v.txn.currency)} linked')),
    );
  }

  Future<void> _plain({required bool expense}) async {
    await ref.read(databaseProvider).markBillPaid(
      widget.bill,
      recordExpense: expense,
      cycleDue: widget.cycleDue,
      advance: widget.advance,
      paidOn: _manualPaidDate,
    );
    if (!mounted) return;
    Navigator.pop(context, true);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${widget.bill.name} marked as paid')));
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(homeCurrencyProvider);
    final b = widget.bill;
    final linked = {
      for (final p in ref.watch(allBillPaymentsProvider).value ?? const <BillPayment>[])
        if (p.transactionId != null) p.transactionId!,
    };
    final all = ref.watch(_candidatesProvider).value ?? const <TxnView>[];
    final key = normalizeBillName(b.name);
    final q = _search.text.trim().toLowerCase();

    bool nameMatch(TxnView v) {
      final k = normalizeBillName('${v.txn.merchant ?? ''} ${v.txn.counterparty ?? ''}');
      return key.isNotEmpty && k.isNotEmpty && (k.contains(key) || key.contains(k));
    }

    bool currencyFits(TxnView v) => v.txn.currency == b.currency || v.txn.convertedCurrency == b.currency;

    final list = [
      for (final v in all)
        if (v.txn.direction == TxnDirection.debit && !v.txn.isTransfer && !linked.contains(v.txn.id))
          if (q.isEmpty ||
              [v.txn.merchant, v.txn.counterparty, v.txn.note, v.account?.name, v.category?.name, plainAmount(v.txn.amountMinor, v.txn.currency), money(v.txn.amountMinor, currency: v.txn.currency, forceDecimals: true)]
                  .whereType<String>()
                  .any((s) => s.toLowerCase().contains(q)))
            v,
    ]..sort((a, c) {
        final ac = currencyFits(a) ? 0 : 1, cc = currencyFits(c) ? 0 : 1;
        if (ac != cc) return ac.compareTo(cc);
        final an = nameMatch(a) ? 0 : 1, cn = nameMatch(c) ? 0 : 1;
        if (an != cn) return an.compareTo(cn);
        final ad = a.txn.occurredAt.difference(widget.cycleDue).inDays.abs();
        final cd = c.txn.occurredAt.difference(widget.cycleDue).inDays.abs();
        return ad.compareTo(cd);
      });

    return ListView(
      controller: widget.scroll,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        Text('Mark “${b.name}” as paid', style: context.text.titleLarge),
        const SizedBox(height: 4),
        Text(
          'Pick the payment you made. It can be any amount'
          '${b.amountMinor > 0 ? ' — ${money(b.amountMinor, currency: b.currency)} on the bill is only a reference' : ''}. '
          'For ${dayLabel(widget.cycleDue)}.',
          style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _search,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(
            hintText: 'Search by name, amount or account',
            prefixIcon: Icon(PhosphorIconsRegular.magnifyingGlass),
          ),
        ),
        const SizedBox(height: 8),
        if (list.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(
              'No unlinked payments found.',
              textAlign: TextAlign.center,
              style: context.text.bodyMedium?.copyWith(color: context.colors.onSurfaceVariant),
            ),
          )
        else
          for (final v in (q.isEmpty ? list.take(150) : list.take(300)))
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (nameMatch(v))
                  Padding(
                    padding: const EdgeInsets.only(left: 12, top: 4),
                    child: Text('Looks like this bill', style: context.text.labelSmall?.copyWith(color: context.colors.primary)),
                  ),
                TransactionTile(view: v, showDate: true, onTap: () => _link(v)),
              ],
            ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _plain(expense: false),
                icon: const Icon(Icons.check),
                label: const Text('Mark paid without linking'),
              ),
            ),
            const SizedBox(width: 8),
            ActionChip(
              avatar: const Icon(PhosphorIconsRegular.calendarBlank, size: 16),
              label: Text(dayLabel(_manualPaidDate)),
              onPressed: () async {
                final now = DateTime.now();
                final first = DateTime(2015);
                final init = _manualPaidDate.isBefore(first) ? first : (_manualPaidDate.isAfter(now) ? now : _manualPaidDate);
                final picked = await showDatePicker(
                  context: context,
                  initialDate: init,
                  firstDate: first,
                  lastDate: now,
                );
                if (picked != null) setState(() => _manualPaidDate = picked);
              },
            ),
          ],
        ),
        if (b.amountMinor > 0)
          TextButton(
            onPressed: () => _plain(expense: true),
            child: Text('Paid another way · add ${money(b.amountMinor, currency: b.currency)} as an expense'),
          ),
      ],
    );
  }
}
