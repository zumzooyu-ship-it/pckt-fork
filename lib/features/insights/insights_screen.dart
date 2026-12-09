import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/icons.dart';

import '../../core/format.dart';
import '../../core/theme/palette.dart';
import '../../data/db/database.dart';
import '../../providers.dart';
import '../../ui/widgets.dart';
import '../budgets/budget_math.dart';
import '../budgets/budget_providers.dart';
import '../recurring/recurring_detector.dart';
import '../recurring/recurring_screen.dart';
import '../dashboard/category_donut.dart';
import '../stats.dart';
import 'drilldown_sheet.dart';
import 'spending_breakdown_screen.dart';

class InsightsScreen extends ConsumerWidget {
  const InsightsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final month = ref.watch(selectedMonthProvider);
    final trend = ref.watch(trendTxnsProvider).value ?? const <TxnView>[];
    final ctrl = ref.read(selectedMonthProvider.notifier);

    final months = [for (var i = 5; i >= 0; i--) DateTime(month.year, month.month - i)];
    final byMonth = {
      for (final m in months)
        m: MonthStats(
          trend.where((v) => v.txn.occurredAt.year == m.year && v.txn.occurredAt.month == m.month).toList(),
          m,
        ),
    };
    final cur = byMonth[month]!;
    final prev = byMonth[months[4]]!;
    final change = prev.spent == 0 ? null : (cur.spent - prev.spent) / prev.spent;
    final monthTxns = trend
        .where((v) => v.txn.occurredAt.year == month.year && v.txn.occurredAt.month == month.month)
        .toList();
    final merchants = topMerchants(monthTxns, take: 10);
    final biggest = monthTxns
        .where((v) => v.txn.direction == TxnDirection.debit && !v.txn.isTransfer && v.txn.homeMinor != null)
        .fold<TxnView?>(null, (b, v) => b == null || v.txn.homeMinor! > b.txn.homeMinor! ? v : b);

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
          children: [
            Row(
              children: [
                const SizedBox(width: 4),
                Expanded(child: Text('Insights', style: context.text.headlineSmall)),
                IconButton(onPressed: () => ctrl.shift(-1), icon: const Icon(PhosphorIconsBold.caretLeft, size: 20)),
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () async {
                    final picked = await showMonthYearPickerSheet(context, month);
                    if (picked != null) ctrl.setMonth(picked);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    child: Text('${monthShort(month)} ${month.year}', style: context.text.titleMedium),
                  ),
                ),
                IconButton(
                  onPressed: month == monthStart(DateTime.now()) ? null : () => ctrl.shift(1),
                  icon: const Icon(PhosphorIconsBold.caretRight, size: 20),
                ),
              ],
            ),
            const SizedBox(height: 8),
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 1.55,
              children: [
                _StatTile(
                  icon: PhosphorIconsFill.trendDown,
                  label: 'vs last month',
                  value: change == null ? '—' : '${change >= 0 ? '+' : '−'}${(change.abs() * 100).round()}%',
                  tint: change == null
                      ? null
                      : change > 0
                      ? Palette.coral
                      : Palette.mint,
                ),
                _StatTile(
                  icon: PhosphorIconsFill.piggyBank,
                  label: 'Net saved',
                  value: moneyCompact(cur.net),
                  tint: cur.net >= 0 ? Palette.mint : Palette.coral,
                ),
                _StatTile(
                  icon: PhosphorIconsFill.crown,
                  label: 'Top category',
                  value: cur.categories.firstOrNull?.category?.name ?? '—',
                ),
                _StatTile(
                  icon: PhosphorIconsFill.receipt,
                  label: 'Biggest spend',
                  value: biggest == null ? '—' : moneyCompact(biggest.txn.homeMinor!),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _LinkTile(
                    icon: PhosphorIconsFill.target,
                    title: 'Budgets',
                    subtitle: _budgetSummary(ref.watch(budgetProgressProvider).value),
                    onTap: () => context.push('/budgets'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _LinkTile(
                    icon: PhosphorIconsFill.repeat,
                    title: 'Recurring',
                    subtitle: switch (ref.watch(recurringProvider).value) {
                      null => '…',
                      final l when l.isEmpty => 'None found',
                      final l => '${moneyCompact(monthlyTotalMinor(l))}/mo',
                    },
                    onTap: () => context.push('/recurring'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            const SectionHeader('Last 6 months'),
            AppCard(
              padding: const EdgeInsets.fromLTRB(12, 18, 16, 12),
              child: Column(
                children: [
                  Row(
                    children: [
                      const SizedBox(width: 8),
                      _LegendDot(color: Palette.violet, label: 'Spent'),
                      const SizedBox(width: 16),
                      _LegendDot(color: Palette.mint, label: 'Income'),
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              '${monthShort(month)}: +${moneyCompact(cur.income)}  −${moneyCompact(cur.spent)}',
                              style: context.text.labelMedium?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    height: 200,
                    child: _TrendChart(months: months, stats: byMonth),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            AppCard(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(
                      children: [
                        const Expanded(child: SizedBox.shrink()),
                        SizedBox(width: 92, child: Text('Income', textAlign: TextAlign.end, style: context.text.labelMedium?.copyWith(color: Palette.mint))),
                        SizedBox(width: 92, child: Text('Spent', textAlign: TextAlign.end, style: context.text.labelMedium?.copyWith(color: Palette.violet))),
                      ],
                    ),
                  ),
                  for (final m in months.reversed)
                    _MonthTotalRow(month: m, stats: byMonth[m]!, selected: m == month),
                ],
              ),
            ),
            const SizedBox(height: 20),
            SectionHeader(
              'Where it went · ${monthShort(month)}',
              action: 'Full view · periods',
              onAction: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SpendingBreakdownScreen())),
            ),
            if (cur.categories.isEmpty)
              AppCard(
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SpendingBreakdownScreen())),
                child: Row(
                  children: [
                    const Icon(PhosphorIconsFill.chartPie, color: Palette.violet),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'No spending in ${monthLabel(month)}. Tap to view other periods (Last month, 3 months, 6 months, 1 year, All time).',
                        style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
                      ),
                    ),
                    const Icon(PhosphorIconsBold.caretRight, size: 16),
                  ],
                ),
              )
            else
              CategoryDonutCard(
                onOpen: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SpendingBreakdownScreen())),
                stats: cur,
                fullLegend: true,
                onTapCategory: (c) => showTxnDrilldown(
                  context,
                  title: c.category?.name ?? 'Uncategorised',
                  subtitle: monthLabel(month),
                  txns: [
                    for (final v in monthTxns)
                      if (!v.txn.isTransfer &&
                          v.txn.direction == TxnDirection.debit &&
                          v.txn.homeMinor != null &&
                          v.txn.categoryId == c.category?.id)
                        v,
                  ],
                ),
              ),
            if (merchants.isNotEmpty) ...[
              const SizedBox(height: 20),
              SectionHeader('Top merchants · ${monthShort(month)}'),
              AppCard(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Column(
                  children: [
                    for (final m in merchants)
                      ListTile(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                        leading: CategoryBadge(category: m.category, size: 40),
                        title: Text(m.name, style: context.text.titleSmall),
                        subtitle: Text('${m.count} payment${m.count == 1 ? '' : 's'}'),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              money(m.amount),
                              style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(width: 6),
                            Icon(PhosphorIconsBold.caretRight, size: 14, color: context.colors.onSurfaceVariant),
                          ],
                        ),
                        onTap: () => showTxnDrilldown(
                          context,
                          title: m.name,
                          subtitle: monthLabel(month),
                          txns: [
                            for (final v in monthTxns)
                              if (!v.txn.isTransfer &&
                                  v.txn.direction == TxnDirection.debit &&
                                  v.txn.homeMinor != null &&
                                  v.txn.merchant?.trim().toLowerCase() == m.name.trim().toLowerCase())
                                v,
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
            if (cur.paymentModes.isNotEmpty) ...[
              const SizedBox(height: 20),
              SectionHeader('By payment mode · ${monthShort(month)}'),
              AppCard(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Column(
                  children: [
                    for (final pm in cur.paymentModes)
                      ListTile(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                        leading: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: Palette.violet.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(modeIcon(pm.mode), size: 20, color: Palette.violet),
                        ),
                        title: Text(modeLabel(pm.mode), style: context.text.titleSmall),
                        subtitle: Text('${pm.count} payment${pm.count == 1 ? '' : 's'}'),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              money(pm.amount),
                              style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(width: 6),
                            Icon(PhosphorIconsBold.caretRight, size: 14, color: context.colors.onSurfaceVariant),
                          ],
                        ),
                        onTap: () => showTxnDrilldown(
                          context,
                          title: modeLabel(pm.mode),
                          subtitle: monthLabel(month),
                          txns: [
                            for (final v in monthTxns)
                              if (!v.txn.isTransfer &&
                                  v.txn.direction == TxnDirection.debit &&
                                  v.txn.homeMinor != null &&
                                  v.txn.mode == pm.mode)
                                v,
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

String _budgetSummary(List<BudgetProgress>? progress) {
  if (progress == null) return '…';
  if (progress.isEmpty) return 'Set a limit';
  final over = progress.where((p) => p.level == BudgetLevel.over).length;
  if (over > 0) return '$over over limit';
  final overall = progress.where((p) => p.isOverall).firstOrNull;
  if (overall != null) return '${(overall.ratio * 100).round()}% used';
  return '${progress.length} active';
}

class _MonthTotalRow extends StatelessWidget {
  const _MonthTotalRow({required this.month, required this.stats, required this.selected});
  final DateTime month;
  final MonthStats stats;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final style = context.text.bodyMedium?.copyWith(
      fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Expanded(child: Text('${monthShort(month)} ${month.year}', style: style)),
          SizedBox(
            width: 92,
            child: Text(money(stats.income), textAlign: TextAlign.end, style: style?.copyWith(color: Palette.mint)),
          ),
          SizedBox(
            width: 92,
            child: Text(money(stats.spent), textAlign: TextAlign.end, style: style),
          ),
        ],
      ),
    );
  }
}

class _LinkTile extends StatelessWidget {
  const _LinkTile({required this.icon, required this.title, required this.subtitle, required this.onTap});
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => AppCard(
    padding: const EdgeInsets.all(14),
    onTap: onTap,
    child: Row(
      children: [
        Icon(icon, size: 22, color: Palette.violet),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
              ),
            ],
          ),
        ),
        Icon(PhosphorIconsBold.caretRight, size: 14, color: context.colors.onSurfaceVariant),
      ],
    ),
  );
}

class _StatTile extends StatelessWidget {
  const _StatTile({required this.icon, required this.label, required this.value, this.tint});
  final IconData icon;
  final String label;
  final String value;
  final Color? tint;

  @override
  Widget build(BuildContext context) => AppCard(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 22, color: tint ?? Palette.violet),
        const Spacer(),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.text.titleLarge?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
        ),
        Text(label, style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant)),
      ],
    ),
  );
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Container(
        width: 10,
        height: 10,
        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3)),
      ),
      const SizedBox(width: 6),
      Text(label, style: context.text.labelMedium),
    ],
  );
}

class _TrendChart extends StatelessWidget {
  const _TrendChart({required this.months, required this.stats});
  final List<DateTime> months;
  final Map<DateTime, MonthStats> stats;

  @override
  Widget build(BuildContext context) {
    final maxV = stats.values.fold<int>(1, (m, s) => [m, s.spent, s.income].reduce((a, b) => a > b ? a : b));
    final grid = context.colors.outlineVariant;
    return BarChart(
      BarChartData(
        maxY: maxV * 1.1,
        alignment: BarChartAlignment.spaceAround,
        borderData: FlBorderData(show: false),
        gridData: FlGridData(
          drawVerticalLine: false,
          horizontalInterval: maxV / 3,
          getDrawingHorizontalLine: (_) => FlLine(color: grid, strokeWidth: 1, dashArray: [4, 4]),
        ),
        titlesData: FlTitlesData(
          topTitles: const AxisTitles(),
          rightTitles: const AxisTitles(),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 52,
              interval: maxV / 3,
              getTitlesWidget: (v, meta) => v == meta.max
                  ? const SizedBox.shrink()
                  : Text(
                      moneyCompact(v.round()),
                      style: context.text.labelSmall?.copyWith(color: context.colors.onSurfaceVariant),
                    ),
            ),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              getTitlesWidget: (v, _) => Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  monthShort(months[v.toInt()]),
                  style: context.text.labelSmall?.copyWith(color: context.colors.onSurfaceVariant),
                ),
              ),
            ),
          ),
        ),
        barTouchData: BarTouchData(
          touchTooltipData: BarTouchTooltipData(
            getTooltipColor: (_) => context.colors.surfaceContainerHigh,
            tooltipBorderRadius: BorderRadius.circular(8),
            getTooltipItem: (g, _, rod, i) => BarTooltipItem(
              '${i == 0 ? 'Spent' : 'Income'}\n${money(rod.toY.round())}',
              context.text.labelMedium!.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ),
        barGroups: [
          for (final (i, m) in months.indexed)
            BarChartGroupData(
              x: i,
              barsSpace: 3,
              barRods: [
                BarChartRodData(
                  toY: stats[m]!.spent.toDouble(),
                  width: 10,
                  color: Palette.violet,
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                ),
                BarChartRodData(
                  toY: stats[m]!.income.toDouble(),
                  width: 10,
                  color: Palette.mint,
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
