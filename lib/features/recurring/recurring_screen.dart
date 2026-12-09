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
import '../bills/bill_detail_screen.dart';
import '../bills/bill_detection.dart' show sameBillName;
import '../insights/drilldown_sheet.dart';
import 'recurring_detector.dart';

/// Recurring payments detected over the last 18 months.
final recurringProvider = StreamProvider<List<RecurringPayment>>((ref) {
  ref.watch(homeCurrencyProvider);
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  return ref
      .watch(databaseProvider)
      .watchTxns(from: DateTime(today.year, today.month - 18, today.day), to: today.add(const Duration(days: 1)))
      .map((txns) => detectRecurring(txns, today: today));
});

String cadenceLabel(String cadence) => switch (cadence) {
  'weekly' => 'Weekly',
  'monthly' => 'Monthly',
  'quarterly' => 'Every 3 months',
  _ => cadence,
};

class RecurringScreen extends ConsumerWidget {
  const RecurringScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final found = ref.watch(recurringProvider);
    final bills = ref.watch(billsProvider).value ?? const <Bill>[];
    return Scaffold(
      appBar: AppBar(title: const Text('Recurring')),
      body: found.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('$e')),
        data: (list) {
          if (list.isEmpty) {
            return const EmptyState(
              icon: PhosphorIconsFill.repeat,
              title: 'No subscriptions spotted yet',
              message:
                  'Payments to the same merchant for a similar amount every week, month or quarter show up here '
                  'after three occurrences.',
            );
          }
          final monthly = monthlyTotalMinor(list);
          final today = DateTime.now();
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
            children: [
              _TotalCard(monthlyMinor: monthly, count: list.length),
              const SizedBox(height: 16),
              for (final r in list)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _RecurringTile(payment: r, today: today, bills: bills),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _TotalCard extends StatelessWidget {
  const _TotalCard({required this.monthlyMinor, required this.count});
  final int monthlyMinor;
  final int count;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(28),
      gradient: const LinearGradient(
        colors: Palette.heroGradient,
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ),
    ),
    padding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Recurring, per month',
          style: context.text.bodyMedium?.copyWith(color: Colors.white.withValues(alpha: 0.75)),
        ),
        const SizedBox(height: 6),
        Text(
          money(monthlyMinor),
          style: context.text.displaySmall?.copyWith(
            color: Colors.white,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '$count payment${count == 1 ? '' : 's'} · ${money(monthlyMinor * 12)} a year',
          style: context.text.bodySmall?.copyWith(color: Colors.white.withValues(alpha: 0.75)),
        ),
      ],
    ),
  );
}

class _RecurringTile extends ConsumerWidget {
  const _RecurringTile({required this.payment, required this.today, required this.bills});
  final RecurringPayment payment;
  final DateTime today;
  final List<Bill> bills;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final r = payment;
    final overdue = r.isOverdue(today);
    final tracked = bills.where((b) => sameBillName(b.name, r.name)).firstOrNull;

    return AppCard(
      padding: const EdgeInsets.all(16),
      onTap: r.payments.isEmpty
          ? null
          : () => showTxnDrilldown(
                context,
                title: r.name,
                subtitle: '${cadenceLabel(r.cadence)} · ${r.count} payments',
                txns: r.payments,
              ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CategoryBadge(category: r.category),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(r.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.text.titleMedium),
                    Text(
                      '${cadenceLabel(r.cadence)} · ${r.count} payments',
                      style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    money(r.typicalMinor),
                    style: context.text.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (r.cadence != 'monthly')
                    Text(
                      '≈ ${money(r.monthlyCostMinor.round())}/mo',
                      style: context.text.labelSmall?.copyWith(color: context.colors.onSurfaceVariant),
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    InfoPill(icon: PhosphorIconsBold.checkCircle, label: 'Last paid ${dayLabel(r.last)}'),
                    InfoPill(
                      icon: PhosphorIconsBold.calendarBlank,
                      label: overdue ? 'Expected ${dayLabel(r.next)}' : 'Next ${_nextLabel(r.next)}',
                      color: overdue ? Palette.amber : Palette.violet,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (tracked != null)
                TextButton.icon(
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                  onPressed: () => Navigator.of(
                    context,
                  ).push(MaterialPageRoute<void>(builder: (_) => BillDetailScreen(billId: tracked.id))),
                  icon: const Icon(PhosphorIconsBold.check, size: 15),
                  label: const Text('In bills'),
                )
              else
                FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                  onPressed: () async {
                    final db = ref.read(databaseProvider);
                    final lastTxn = r.payments.lastOrNull?.txn;
                    final billId = await db.addDetectedBill(
                      name: r.name,
                      frequency: r.cadence,
                      amountMinor: r.typicalMinor,
                      currency: Currencies.home,
                      isSubscription: true,
                      nextDue: r.next,
                      categoryId: r.category?.id ?? lastTxn?.categoryId,
                      accountId: lastTxn?.accountId,
                      payments: [for (final p in r.payments) p.txn],
                    );
                    if (ref.read(billRemindersEnabledProvider)) {
                      await ref.read(billNotificationsProvider).requestPermission();
                    }
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('Added "${r.name}" to Bills & subscriptions with ${r.payments.length} past payments'),
                          action: SnackBarAction(
                            label: 'View',
                            onPressed: () => Navigator.of(
                              context,
                            ).push(MaterialPageRoute<void>(builder: (_) => BillDetailScreen(billId: billId))),
                          ),
                        ),
                      );
                    }
                  },
                  icon: const Icon(PhosphorIconsBold.plus, size: 15),
                  label: const Text('Track in bills'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  String _nextLabel(DateTime next) {
    final d = DateTime(next.year, next.month, next.day).difference(DateTime(today.year, today.month, today.day)).inDays;
    if (d == 0) return 'today';
    if (d == 1) return 'tomorrow';
    if (d < 7) return 'in $d days';
    return monthDay(next);
  }
}

String monthDay(DateTime d) => '${d.day} ${monthShort(d)}';
