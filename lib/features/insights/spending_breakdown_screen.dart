import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/format.dart';
import '../../core/theme/icons.dart';
import '../../core/theme/palette.dart';
import '../../data/db/database.dart';
import '../../providers.dart';
import '../../providers_extra.dart';
import '../../ui/widgets.dart';
import '../activity/transaction_sheet.dart';
import '../bills/bill_detail_screen.dart';
import '../bills/bill_schedule.dart';
import '../bills/mark_paid_sheet.dart';
import '../dashboard/category_donut.dart';
import '../stats.dart';
import 'drilldown_sheet.dart';

typedef _Range = (DateTime, DateTime);

final _rangeTxnsProvider = StreamProvider.autoDispose.family<List<TxnView>, _Range>(
  (ref, r) {
    ref.watch(homeCurrencyProvider);
    return ref.watch(databaseProvider).watchTxns(from: r.$1, to: r.$2);
  },
);

enum _Period { thisMonth, lastMonth, m3, m6, y1, all, custom }

enum _BreakdownMode { spent, income, all }

String _periodLabel(_Period p) => switch (p) {
  _Period.thisMonth => 'This month',
  _Period.lastMonth => 'Last month',
  _Period.m3 => '3 months',
  _Period.m6 => '6 months',
  _Period.y1 => '1 year',
  _Period.all => 'All time',
  _Period.custom => 'Custom',
};

/// Full-screen version of the Insights breakdown: pick a period (this / last
/// month, 3 / 6 months, 1 year, all time or custom), switch between Expenses,
/// Income or All categories, then drill into any category to inspect or search
/// merchants, headers, notes and every transaction behind it.
class SpendingBreakdownScreen extends ConsumerStatefulWidget {
  const SpendingBreakdownScreen({super.key});

  @override
  ConsumerState<SpendingBreakdownScreen> createState() => _SpendingBreakdownScreenState();
}

class _SpendingBreakdownScreenState extends ConsumerState<SpendingBreakdownScreen> {
  var _period = _Period.thisMonth;
  var _mode = _BreakdownMode.spent;
  DateTimeRange? _custom;

  /// [from, to) in local time.
  _Range get _range {
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    final m = DateTime(now.year, now.month);
    return switch (_period) {
      _Period.thisMonth => (m, DateTime(now.year, now.month + 1)),
      _Period.lastMonth => (DateTime(now.year, now.month - 1), m),
      _Period.m3 => (DateTime(now.year, now.month - 2), tomorrow),
      _Period.m6 => (DateTime(now.year, now.month - 5), tomorrow),
      _Period.y1 => (DateTime(now.year, now.month - 11), tomorrow),
      _Period.all => (DateTime(2000), tomorrow),
      _Period.custom => (
        _custom?.start ?? m,
        _custom == null ? tomorrow : DateTime(_custom!.end.year, _custom!.end.month, _custom!.end.day + 1),
      ),
    };
  }

  String get _rangeText {
    final r = _range;
    final end = r.$2.subtract(const Duration(days: 1));
    return switch (_period) {
      _Period.thisMonth || _Period.lastMonth => monthLabel(r.$1),
      _Period.all => 'Everything',
      _ => '${dayLabel(r.$1)} – ${dayLabel(end.isAfter(DateTime.now()) ? DateTime.now() : end)}',
    };
  }

  Future<void> _select(_Period p) async {
    if (p == _Period.custom) {
      final now = DateTime.now();
      final r = await showDateRangePicker(
        context: context,
        firstDate: DateTime(2015),
        lastDate: now,
        initialDateRange: _custom ?? DateTimeRange(start: DateTime(now.year, now.month - 1, now.day), end: now),
      );
      if (r == null) return;
      setState(() {
        _custom = r;
        _period = p;
      });
    } else {
      setState(() => _period = p);
    }
  }

  List<CategoryTotal> _combinedCategories(MonthStats stats) {
    final byCat = <int?, CategoryTotal>{};
    for (final c in [...stats.categories, ...stats.incomeCategories]) {
      final prev = byCat[c.category?.id];
      byCat[c.category?.id] = CategoryTotal(c.category, (prev?.amount ?? 0) + c.amount);
    }
    return byCat.values.toList()..sort((a, b) => b.amount.compareTo(a.amount));
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(homeCurrencyProvider);
    final range = _range;
    final txns = ref.watch(_rangeTxnsProvider(range));
    return Scaffold(
      appBar: AppBar(title: const Text('Categories & breakdown')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
        children: [
          SegmentedButton<_BreakdownMode>(
            segments: const [
              ButtonSegment(value: _BreakdownMode.spent, label: Text('Spent')),
              ButtonSegment(value: _BreakdownMode.income, label: Text('Income')),
              ButtonSegment(value: _BreakdownMode.all, label: Text('All')),
            ],
            selected: {_mode},
            onSelectionChanged: (s) => setState(() => _mode = s.first),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final p in _Period.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(p == _Period.custom && _custom != null && _period == p ? 'Custom ✎' : _periodLabel(p)),
                      selected: _period == p,
                      onSelected: (_) => _select(p),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text(_rangeText, style: context.text.labelMedium?.copyWith(color: context.colors.onSurfaceVariant)),
          const SizedBox(height: 12),
          txns.when(
            loading: () => const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator())),
            error: (e, _) => Text('$e'),
            data: (list) {
              final stats = MonthStats(list, range.$1);
              final cats = switch (_mode) {
                _BreakdownMode.spent => stats.categories,
                _BreakdownMode.income => stats.incomeCategories,
                _BreakdownMode.all => _combinedCategories(stats),
              };
              final totalMinor = switch (_mode) {
                _BreakdownMode.spent => stats.spent,
                _BreakdownMode.income => stats.income,
                _BreakdownMode.all => stats.spent + stats.income,
              };
              final centerLabel = switch (_mode) {
                _BreakdownMode.spent => 'Total spent',
                _BreakdownMode.income => 'Total income',
                _BreakdownMode.all => 'Total volume',
              };
              if (cats.isEmpty) {
                return EmptyState(
                  icon: PhosphorIconsFill.chartPie,
                  title: _mode == _BreakdownMode.income ? 'No income here' : 'No spending here',
                  message: 'No matching transactions in this period.',
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: _Figure(label: 'Spent', value: money(stats.spent), color: Palette.coral)),
                      Expanded(child: _Figure(label: 'Received', value: money(stats.income), color: Palette.mint)),
                      Expanded(child: _Figure(label: 'Net', value: money(stats.net), color: stats.net >= 0 ? Palette.mint : Palette.coral)),
                    ],
                  ),
                  const SizedBox(height: 14),
                  CategoryDonutCard(
                    stats: stats,
                    categories: cats,
                    totalMinor: totalMinor,
                    centerLabel: centerLabel,
                    fullLegend: true,
                    onTapCategory: (c) => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => CategoryDetailScreen(
                          category: c.category,
                          range: range,
                          rangeText: _rangeText,
                          includeDebit: _mode != _BreakdownMode.income,
                          includeIncome: _mode != _BreakdownMode.spent,
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 8, left: 4),
                    child: Text(
                      'Tap any category to search & group by merchant, header or note.',
                      style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _Figure extends StatelessWidget {
  const _Figure({required this.label, required this.value, required this.color});
  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: context.text.labelMedium?.copyWith(color: context.colors.onSurfaceVariant)),
      const SizedBox(height: 2),
      Text(value, style: context.text.titleMedium?.copyWith(color: color, fontWeight: FontWeight.w800)),
    ],
  );
}

class CategoryDetailScreen extends ConsumerStatefulWidget {
  const CategoryDetailScreen({
    super.key,
    required this.category,
    required this.range,
    required this.rangeText,
    this.includeDebit = true,
    this.includeIncome = true,
  });

  final Category? category;
  final (DateTime, DateTime) range;
  final String rangeText;
  final bool includeDebit;
  final bool includeIncome;

  @override
  ConsumerState<CategoryDetailScreen> createState() => _CategoryDetailScreenState();
}

class _CategoryDetailScreenState extends ConsumerState<CategoryDetailScreen> {
  final _searchCtrl = TextEditingController();
  String _query = '';
  TxnGroupBy _groupBy = TxnGroupBy.merchant;
  bool _showAllGroups = false;
  late bool _showDebit = widget.includeDebit;
  late bool _showIncome = widget.includeIncome;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  bool _matchesQuery(TxnView v, String q) {
    if (q.isEmpty) return true;
    final t = v.txn;
    return [
      t.merchant,
      t.counterparty,
      t.note,
      v.account?.name,
      v.account?.last4,
      t.reference,
      plainAmount(t.amountMinor, t.currency),
      money(t.amountMinor, currency: t.currency, forceDecimals: true),
    ].any((s) => s?.toLowerCase().contains(q) ?? false);
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(homeCurrencyProvider);
    final all = ref.watch(_rangeTxnsProvider(widget.range)).value ?? const <TxnView>[];
    final inCategoryAll = [
      for (final v in all)
        if (!v.txn.isTransfer && v.txn.homeMinor != null && v.txn.categoryId == widget.category?.id) v,
    ];
    final hasDebits = inCategoryAll.any((v) => v.txn.direction == TxnDirection.debit);
    final hasCredits = inCategoryAll.any((v) => v.txn.direction == TxnDirection.credit);
    final q = _query.toLowerCase();
    final filtered = [
      for (final v in inCategoryAll)
        if (((v.txn.direction == TxnDirection.debit && _showDebit) ||
                (v.txn.direction == TxnDirection.credit && _showIncome)) &&
            _matchesQuery(v, q))
          v,
    ]..sort((a, b) => b.txn.occurredAt.compareTo(a.txn.occurredAt));

    var debitSum = 0, creditSum = 0;
    for (final v in filtered) {
      final a = v.txn.homeMinor!;
      v.txn.direction == TxnDirection.debit ? debitSum += a : creditSum += a;
    }
    final statsAll = MonthStats(all, widget.range.$1);
    final denom = !_showIncome ? statsAll.spent : (!_showDebit ? statsAll.income : 0);
    final shareTarget = !_showIncome ? debitSum : creditSum;
    final groups = groupTxnsBy(filtered, by: _groupBy);
    final visibleGroups = _showAllGroups ? groups : groups.take(8).toList();
    final bills = [
      for (final b in ref.watch(billsProvider).value ?? const <Bill>[])
        if (b.categoryId == widget.category?.id && widget.category != null) b,
    ];
    final payments = ref.watch(allBillPaymentsProvider).value ?? const <BillPayment>[];
    final name = widget.category?.name ?? 'Uncategorised';

    return Scaffold(
      appBar: AppBar(
        title: Text(name),
        actions: [
          if (widget.category != null)
            IconButton(
              tooltip: 'Open in Activity',
              icon: const Icon(PhosphorIconsRegular.listBullets),
              onPressed: () {
                final qParam = _query.isNotEmpty ? '&q=${Uri.encodeQueryComponent(_query)}' : '';
                final router = GoRouter.of(context);
                Navigator.of(context).popUntil((r) => r.isFirst);
                router.go('/activity?category=${widget.category!.id}$qParam');
              },
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
        children: [
          AppCard(
            child: Row(
              children: [
                CategoryBadge(category: widget.category, size: 48),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _showDebit && _showIncome && debitSum > 0 && creditSum > 0
                            ? '−${money(debitSum)} · +${money(creditSum)}'
                            : creditSum > 0 && debitSum == 0
                            ? '+${money(creditSum)}'
                            : money(debitSum),
                        style: context.text.headlineSmall,
                      ),
                      Text(
                        '${widget.rangeText} · ${filtered.length} transaction${filtered.length == 1 ? '' : 's'}'
                        '${denom > 0 ? ' · ${(shareTarget * 100 / denom).round()}% of ${_showIncome ? 'income' : 'spending'}' : ''}',
                        style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _searchCtrl,
            onChanged: (v) => setState(() => _query = v.trim()),
            decoration: InputDecoration(
              hintText: 'Search merchants, headers, notes or amounts in $name',
              prefixIcon: const Icon(PhosphorIconsRegular.magnifyingGlass),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear',
                      onPressed: () {
                        _searchCtrl.clear();
                        setState(() => _query = '');
                      },
                      icon: const Icon(Icons.close, size: 18),
                    ),
            ),
          ),
          if (hasDebits && hasCredits) ...[
            const SizedBox(height: 10),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'all', label: Text('All')),
                ButtonSegment(value: 'debit', label: Text('Spent')),
                ButtonSegment(value: 'credit', label: Text('Income')),
              ],
              selected: {_showDebit && _showIncome ? 'all' : (_showIncome ? 'credit' : 'debit')},
              onSelectionChanged: (s) => setState(() {
                _showDebit = s.first != 'credit';
                _showIncome = s.first != 'debit';
              }),
            ),
          ],
          if (groups.isNotEmpty) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: SectionHeader('Breakdown (${groups.length})')),
                SegmentedButton<TxnGroupBy>(
                  style: SegmentedButton.styleFrom(visualDensity: VisualDensity.compact),
                  segments: const [
                    ButtonSegment(value: TxnGroupBy.merchant, label: Text('Merchants')),
                    ButtonSegment(value: TxnGroupBy.note, label: Text('Notes')),
                  ],
                  selected: {_groupBy},
                  onSelectionChanged: (s) => setState(() {
                    _groupBy = s.first;
                    _showAllGroups = false;
                  }),
                ),
              ],
            ),
            const SizedBox(height: 4),
            AppCard(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Column(
                children: [
                  for (final g in visibleGroups)
                    ListTile(
                      dense: true,
                      title: Text(g.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text('${g.txns.length} transaction${g.txns.length == 1 ? '' : 's'}'),
                      trailing: Text(
                        g.spent > 0 && g.received > 0
                            ? '−${money(g.spent)} / +${money(g.received)}'
                            : g.received > 0
                            ? '+${money(g.received)}'
                            : money(g.spent),
                        style: context.text.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: g.received > 0 && g.spent == 0 ? Palette.income : null,
                        ),
                      ),
                      onTap: () => showTxnDrilldown(
                        context,
                        title: g.label,
                        subtitle: '$name · ${widget.rangeText}',
                        txns: g.txns,
                      ),
                    ),
                  if (groups.length > 8)
                    TextButton(
                      onPressed: () => setState(() => _showAllGroups = !_showAllGroups),
                      child: Text(_showAllGroups ? 'Show fewer' : 'Show all ${groups.length}'),
                    ),
                ],
              ),
            ),
          ],
          if (bills.isNotEmpty) ...[
            const SectionHeader('Bills & subscriptions'),
            for (final b in bills)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: AppCard(
                  padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => BillDetailScreen(billId: b.id))),
                  child: Builder(
                    builder: (_) {
                      final paid = payments
                          .where((p) => p.billId == b.id && !p.paidAt.isBefore(widget.range.$1) && p.paidAt.isBefore(widget.range.$2))
                          .fold<int>(0, (s, p) => s + p.amountMinor);
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(b.isSubscription ? PhosphorIconsFill.repeat : PhosphorIconsFill.bellRinging, color: Palette.violet),
                        title: Text(b.name),
                        subtitle: Text('${frequencyLabel(b.frequency)} · ${b.active ? dueLabel(b.nextDue, DateTime.now()) : 'Paused'}'),
                        trailing: Text(paid > 0 ? '${money(paid, currency: b.currency)} paid' : '—'),
                      );
                    },
                  ),
                ),
              ),
          ],
          SectionHeader('Transactions (${filtered.length})'),
          if (filtered.isEmpty)
            const EmptyState(
              icon: PhosphorIconsRegular.magnifyingGlass,
              title: 'No matching transactions',
              message: 'Try clearing the search or filter.',
            )
          else
            for (final v in filtered)
              TransactionTile(view: v, showDate: true, onTap: () => showTransactionSheet(context, v.txn.id)),
        ],
      ),
    );
  }
}
