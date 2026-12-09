import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/theme/icons.dart';
import '../../core/theme/palette.dart';
import '../../data/db/database.dart';
import '../../data/db/extras.dart';
import '../../providers.dart';
import '../../providers_extra.dart';
import '../../ui/widgets.dart';
import '../activity/transaction_sheet.dart';
import '../settings/manage_widgets.dart' show accountLabel;
import 'bill_schedule.dart';
import 'bills_screen.dart' show showBillEditor, confirmDeleteBill;
import 'mark_paid_sheet.dart';

/// One bill / subscription: its schedule and the full month-by-month payment
/// history since it started, with the transaction linked to each payment.
class BillDetailScreen extends ConsumerWidget {
  const BillDetailScreen({super.key, required this.billId});
  final int billId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bill = (ref.watch(billsProvider).value ?? const <Bill>[]).where((b) => b.id == billId).firstOrNull;
    final payments = ref.watch(billPaymentsProvider(billId)).value ?? const <BillPayment>[];
    if (bill == null) {
      return Scaffold(appBar: AppBar(), body: const Center(child: Text('This bill was deleted.')));
    }
    final db = ref.read(databaseProvider);
    final today = DateTime.now();
    final months = _buildMonths(bill, payments, today);
    final total = payments.where((p) => p.amountMinor > 0).fold<int>(0, (s, p) => s + p.amountMinor);
    final withAmount = payments.where((p) => p.amountMinor > 0).length;
    final start = dateOnly(bill.startedOn ?? (payments.isEmpty ? bill.createdAt : _earliest(bill, payments)));
    final days = daysUntil(bill.nextDue, today);

    return Scaffold(
      appBar: AppBar(
        title: Text(bill.name),
        actions: [
          IconButton(
            tooltip: 'Edit',
            onPressed: () => showBillEditor(context, bill: bill),
            icon: const Icon(PhosphorIconsRegular.pencilSimple),
          ),
          PopupMenuButton<String>(
            onSelected: (v) async {
              switch (v) {
                case 'skip':
                  await db.skipBill(bill);
                case 'toggle':
                  await db.setBillActive(bill.id, !bill.active);
                case 'delete':
                  if (await confirmDeleteBill(context, bill) && context.mounted) {
                    await db.deleteBill(bill.id);
                    if (context.mounted) Navigator.pop(context);
                  }
              }
            },
            itemBuilder: (_) => [
              if (bill.active && bill.frequency != 'once') const PopupMenuItem(value: 'skip', child: Text('Skip this cycle')),
              PopupMenuItem(value: 'toggle', child: Text(bill.active ? 'Pause reminders' : 'Resume')),
              const PopupMenuItem(value: 'delete', child: Text('Delete')),
            ],
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
        children: [
          AppCard(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(bill.isSubscription ? PhosphorIconsFill.repeat : PhosphorIconsFill.receipt, color: Palette.violet),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        [bill.isSubscription ? 'Subscription' : 'Bill', frequencyLabel(bill.frequency)].join(' · '),
                        style: context.text.titleSmall,
                      ),
                    ),
                    if (bill.amountMinor > 0)
                      Text(money(bill.amountMinor, currency: bill.currency), style: context.text.titleMedium),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  bill.active ? '${dueLabel(bill.nextDue, today)} · ${dayLabel(bill.nextDue)}' : 'Paused',
                  style: context.text.bodyMedium?.copyWith(color: bill.active && days < 0 ? Palette.coral : null),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(child: _Stat(label: 'Paid so far', value: total > 0 ? money(total, currency: bill.currency) : '—')),
                    Expanded(child: _Stat(label: 'Payments', value: '${payments.length}')),
                    Expanded(
                      child: _Stat(
                        label: 'Average',
                        value: withAmount == 0 ? '—' : money((total / withAmount).round(), currency: bill.currency),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Since ${dayLabel(start)}',
                  style: context.text.labelSmall?.copyWith(color: context.colors.onSurfaceVariant),
                ),
                if (bill.active) ...[
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: () => showMarkPaidSheet(context, bill),
                      icon: const Icon(PhosphorIconsBold.check),
                      label: const Text('Mark as paid · link payment'),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SectionHeader('Payment history'),
          if (months.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Text(
                'No payments yet. When you pay, tap “Mark as paid” and pick the transaction.',
                textAlign: TextAlign.center,
                style: context.text.bodyMedium?.copyWith(color: context.colors.onSurfaceVariant),
              ),
            ),
          for (final m in months)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _MonthCard(bill: bill, month: m, today: today),
            ),
        ],
      ),
    );
  }
}

DateTime _earliest(Bill b, List<BillPayment> payments) {
  var e = b.createdAt;
  for (final p in payments) {
    if (p.cycleDue.isBefore(e)) e = p.cycleDue;
  }
  return e;
}

class _Month {
  _Month(this.month);
  final DateTime month;
  final dues = <DateTime>[];
  final payments = <BillPayment>[];
}

/// Months with a due date or a payment, newest first.
List<_Month> _buildMonths(Bill b, List<BillPayment> payments, DateTime today) {
  final map = <int, _Month>{};
  _Month at(DateTime d) => map.putIfAbsent(d.year * 12 + d.month, () => _Month(DateTime(d.year, d.month)));
  for (final p in payments) {
    at(p.cycleDue).payments.add(p);
  }
  if (b.frequency != 'once') {
    final start = dateOnly(b.startedOn ?? _earliest(b, payments));
    var d = b.nextDue;
    var guard = 0;
    // Upcoming / overdue cycle first, then every earlier one back to the start.
    if (b.active) at(d).dues.add(dateOnly(d));
    d = retreatDue(d, b.frequency);
    while (!d.isBefore(start) && guard++ < 600) {
      at(d).dues.add(dateOnly(d));
      d = retreatDue(d, b.frequency);
    }
  } else if (b.active && !payments.any((p) => dateOnly(p.cycleDue) == dateOnly(b.nextDue))) {
    at(b.nextDue).dues.add(dateOnly(b.nextDue));
  }
  final list = map.values.toList()..sort((a, c) => c.month.compareTo(a.month));
  for (final m in list) {
    m.payments.sort((a, c) => a.paidAt.compareTo(c.paidAt));
    m.dues.sort();
  }
  return list;
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: context.text.labelSmall?.copyWith(color: context.colors.onSurfaceVariant)),
      const SizedBox(height: 2),
      Text(value, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
    ],
  );
}

class _MonthCard extends ConsumerWidget {
  const _MonthCard({required this.bill, required this.month, required this.today});
  final Bill bill;
  final _Month month;
  final DateTime today;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final expected = month.dues.length;
    final paid = month.payments.length;
    final paidCounts = <DateTime, int>{};
    for (final p in month.payments) {
      final key = dateOnly(p.cycleDue);
      paidCounts[key] = (paidCounts[key] ?? 0) + 1;
    }
    DateTime? openDue;
    if (paid < expected) {
      final used = <DateTime, int>{};
      for (final d in month.dues) {
        final key = dateOnly(d);
        final avail = (paidCounts[key] ?? 0) - (used[key] ?? 0);
        if (avail > 0) {
          used[key] = (used[key] ?? 0) + 1;
        } else {
          openDue ??= d;
        }
      }
      openDue ??= month.dues[paid];
    }
    final isCurrentCycle = openDue != null && dateOnly(openDue) == dateOnly(bill.nextDue);
    final overdue = openDue != null && daysUntil(openDue, today) < 0;
    final (label, color) = paid > 0 && (expected == 0 || paid >= expected)
        ? ('Paid', Palette.mint)
        : paid > 0
        ? ('$paid of $expected paid', Palette.amber)
        : overdue
        ? ('Not paid', Palette.coral)
        : ('Upcoming', context.colors.onSurfaceVariant);
    return AppCard(
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(monthLabel(month.month), style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                decoration: BoxDecoration(color: color.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(20)),
                child: Text(label, style: context.text.labelSmall?.copyWith(color: color, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
          if (month.dues.isNotEmpty)
            Text(
              'Due ${month.dues.map((d) => dayLabel(d)).join(', ')}',
              style: context.text.labelSmall?.copyWith(color: context.colors.onSurfaceVariant),
            ),
          for (final p in month.payments) _PaymentRow(bill: bill, payment: p),
          if (openDue != null && (overdue || (isCurrentCycle && bill.active)))
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => showMarkPaidSheet(context, bill, cycleDue: openDue, advance: isCurrentCycle),
                icon: const Icon(Icons.link, size: 18),
                label: Text(overdue ? 'Link the payment' : 'Mark as paid'),
              ),
            )
          else
            const SizedBox(height: 4),
        ],
      ),
    );
  }
}

class _PaymentRow extends ConsumerWidget {
  const _PaymentRow({required this.bill, required this.payment});
  final Bill bill;
  final BillPayment payment;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = payment.transactionId == null ? null : ref.watch(txnProvider(payment.transactionId!)).value;
    final unconvertedOther = view != null && payment.amountMinor == 0 && view.txn.currency != bill.currency;
    final amount = payment.amountMinor > 0
        ? money(payment.amountMinor, currency: bill.currency, forceDecimals: true)
        : unconvertedOther
        ? money(view.txn.amountMinor, currency: view.txn.currency, forceDecimals: true)
        : '—';
    final detail = [
      if (view?.txn.merchant != null) view!.txn.merchant!,
      if (view?.account != null) accountLabel(view!.account!),
      if (unconvertedOther) 'Needs ${bill.currency} conversion',
      if (view == null) 'Marked paid, no transaction linked',
    ].join(' · ');
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: view == null ? null : () => showTransactionSheet(context, view.txn.id),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            const Icon(PhosphorIconsFill.checkCircle, color: Palette.mint, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(dateTimeLabel(payment.paidAt), style: context.text.bodyMedium),
                  Text(
                    detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.text.labelSmall?.copyWith(color: context.colors.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            Text(amount, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
            IconButton(
              tooltip: 'Unlink this payment',
              visualDensity: VisualDensity.compact,
              onPressed: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (c) => AlertDialog(
                    title: const Text('Remove this payment?'),
                    content: const Text('The transaction itself stays; it is just no longer linked to this bill.'),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                      TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
                    ],
                  ),
                );
                if (ok == true) await ref.read(databaseProvider).removeBillPayment(payment);
              },
              icon: const Icon(Icons.link_off, size: 18),
            ),
          ],
        ),
      ),
    );
  }
}
