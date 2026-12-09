import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/icons.dart';

import '../../core/format.dart';
import '../../core/theme/palette.dart';
import '../../data/db/database.dart';
import '../../providers.dart';
import '../../providers_extra.dart';
import '../bills/mark_paid_sheet.dart';
import '../../ui/widgets.dart';
import '../activity/transaction_sheet.dart';
import '../accounts/balances_card.dart';
import '../bills/bills_home_card.dart';
import '../budgets/budget_widgets.dart';
import '../stats.dart';
import 'hero_card.dart';
import 'scan_period_sheet.dart';
import '../../ingestion/email/email_sync.dart';

class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final month = ref.watch(selectedMonthProvider);
    final txns = ref.watch(monthTxnsProvider);
    final sync = ref.watch(smsSyncProvider);
    final review = ref.watch(reviewCountProvider).value ?? 0;

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: RefreshIndicator(
          // Pull down = latest messages only. The top-right button picks a period.
          onRefresh: () async {
            await Future.wait([
              ref.read(smsSyncProvider.notifier).refreshLatest(),
              ref.read(emailSyncProvider.notifier).syncIfDue(minInterval: const Duration(minutes: 1)),
            ]);
          },
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: _Header(month: month, syncing: sync.running),
              ),
              ...txns.when(
                loading: () => [const SliverFillRemaining(child: Center(child: CircularProgressIndicator()))],
                error: (e, _) => [SliverFillRemaining(child: Center(child: Text('$e')))],
                data: (list) {
                  final stats = MonthStats(list, month);
                  final now = DateTime.now();
                  final isCurrent = month.year == now.year && month.month == now.month;
                  final prevMonth = DateTime(month.year, month.month - 1);
                  final trendList = ref.watch(trendTxnsProvider).value;
                  int? prevSpent;
                  if (trendList != null) {
                    var sum = 0;
                    for (final v in trendList) {
                      final t = v.txn;
                      if (t.isTransfer || t.direction != TxnDirection.debit) continue;
                      if (t.occurredAt.year != prevMonth.year || t.occurredAt.month != prevMonth.month) continue;
                      if (isCurrent && t.occurredAt.day > now.day) continue;
                      sum += t.homeMinor ?? 0;
                    }
                    prevSpent = sum;
                  }
                  final billsById = {for (final b in ref.watch(billsProvider).value ?? const <Bill>[]) b.id: b};
                  final billByTxn = <int, Bill>{
                    for (final p in ref.watch(allBillPaymentsProvider).value ?? const <BillPayment>[])
                      if (p.transactionId != null && billsById.containsKey(p.billId)) p.transactionId!: billsById[p.billId]!,
                  };
                  return [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      sliver: SliverList.list(
                        children: [
                          HeroCard(
                            stats: stats,
                            month: month,
                            previousSpent: prevSpent,
                            onIncomeTap: () => context.go('/activity?filter=received'),
                            onSpendsTap: () => context.go('/activity?filter=spent'),
                          ),
                          const SizedBox(height: 12),
                          BudgetCard(hasSpending: stats.spent > 0),
                          if (review > 0) ...[const SizedBox(height: 12), _ReviewBanner(count: review)],
                          if (stats.unconverted > 0) ...[
                            const SizedBox(height: 12),
                            _ForeignBanner(count: stats.unconverted),
                          ],
                          if (!sync.enabled && list.isEmpty) ...[const SizedBox(height: 12), const _ConnectSmsCard()],
                          const SizedBox(height: 20),
                          const BalancesCard(),
                          const BillsShortcutCard(),
                          SectionHeader(
                            'Recent transactions',
                            action: list.isEmpty ? null : 'See all',
                            onAction: () => context.go('/activity'),
                          ),
                        ],
                      ),
                    ),
                    if (list.isEmpty)
                      const SliverToBoxAdapter(
                        child: EmptyState(
                          icon: PhosphorIconsFill.receipt,
                          title: 'Nothing here yet',
                          message:
                              'New bank SMS alerts appear automatically. Tap the top-right Scan button to scan a past period, or + to add manually.',
                        ),
                      )
                    else
                      SliverPadding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        sliver: SliverList.builder(
                          itemCount: list.length.clamp(0, 12),
                          itemBuilder: (_, i) {
                            final bill = billByTxn[list[i].txn.id];
                            return TransactionTile(
                              view: list[i],
                              showDate: true,
                              billLabel: bill == null ? null : '${bill.isSubscription ? 'Sub' : 'Bill'} · ${bill.name}',
                              onTap: () => showTransactionSheet(context, list[i].txn.id),
                            );
                          },
                        ),
                      ),
                    const SliverToBoxAdapter(child: SizedBox(height: 100)),
                  ];
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({required this.month, required this.syncing});

  final DateTime month;
  final bool syncing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctrl = ref.read(selectedMonthProvider.notifier);
    final isCurrent = month == monthStart(DateTime.now());
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 12, 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_greeting(), style: context.text.bodyMedium?.copyWith(color: context.colors.onSurfaceVariant)),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Flexible(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () async {
                          final picked = await showMonthYearPickerSheet(context, month);
                          if (picked != null) ctrl.setMonth(picked);
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 2),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(monthLabel(month), style: context.text.headlineSmall, overflow: TextOverflow.ellipsis),
                              ),
                              const SizedBox(width: 4),
                              Icon(PhosphorIconsBold.caretDown, size: 16, color: context.colors.onSurfaceVariant),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (!isCurrent) ...[
                      const SizedBox(width: 8),
                      ActionChip(
                        visualDensity: VisualDensity.compact,
                        label: const Text('Current'),
                        onPressed: () => ref.invalidate(selectedMonthProvider),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Previous month',
            onPressed: () => ctrl.shift(-1),
            icon: const Icon(PhosphorIconsBold.caretLeft, size: 20),
          ),
          IconButton(
            tooltip: 'Next month',
            onPressed: isCurrent ? null : () => ctrl.shift(1),
            icon: const Icon(PhosphorIconsBold.caretRight, size: 20),
          ),
          _SyncButton(syncing: syncing),
        ],
      ),
    );
  }

  String _greeting() {
    final h = DateTime.now().hour;
    return h < 12
        ? 'Good morning'
        : h < 17
        ? 'Good afternoon'
        : 'Good evening';
  }
}

class _SyncButton extends ConsumerStatefulWidget {
  const _SyncButton({required this.syncing});
  final bool syncing;

  @override
  ConsumerState<_SyncButton> createState() => _SyncButtonState();
}

class _SyncButtonState extends ConsumerState<_SyncButton> with SingleTickerProviderStateMixin {
  late final _spin = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));

  @override
  void didUpdateWidget(_SyncButton old) {
    super.didUpdateWidget(old);
    widget.syncing ? _spin.repeat() : _spin.reset();
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IconButton.filledTonal(
    tooltip: 'Scan messages',
    onPressed: widget.syncing ? null : () => showScanPeriodSheet(context, ref),
    icon: RotationTransition(turns: _spin, child: const Icon(PhosphorIconsBold.arrowsClockwise, size: 20)),
  );
}

class _ReviewBanner extends StatelessWidget {
  const _ReviewBanner({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) => AppCard(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    color: Palette.amber.withValues(alpha: context.isDark ? 0.12 : 0.16),
    onTap: () => context.go('/activity?filter=review'),
    child: Row(
      children: [
        const Icon(PhosphorIconsFill.warningCircle, color: Palette.amber),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            '$count transaction${count == 1 ? '' : 's'} need${count == 1 ? 's' : ''} a quick look',
            style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        const Icon(PhosphorIconsBold.caretRight, size: 18),
      ],
    ),
  );
}

/// Foreign-currency payments this month that aren't in the totals yet.
class _ForeignBanner extends StatelessWidget {
  const _ForeignBanner({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) => AppCard(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    onTap: () => context.go('/activity?filter=foreign'),
    child: Row(
      children: [
        Icon(PhosphorIconsFill.globeHemisphereWest, color: context.colors.onSurfaceVariant),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            '$count payment${count == 1 ? '' : 's'} in other currencies not in these totals',
            style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        const Icon(PhosphorIconsBold.caretRight, size: 18),
      ],
    ),
  );
}

class _ConnectSmsCard extends ConsumerWidget {
  const _ConnectSmsCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) => AppCard(
    onTap: () => context.go('/settings'),
    child: Row(
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Palette.mint.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(14),
          ),
          child: const Icon(PhosphorIconsFill.chatText, color: Palette.mint),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Connect SMS', style: context.text.titleMedium),
              Text(
                'Track card, bank & UPI spends automatically',
                style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
              ),
            ],
          ),
        ),
        const Icon(PhosphorIconsBold.caretRight, size: 18),
      ],
    ),
  );
}
