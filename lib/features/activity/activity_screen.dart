import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/format.dart';
import '../../core/theme/icons.dart';
import '../../core/theme/palette.dart';
import '../../data/db/database.dart';
import '../../providers.dart';
import '../../providers_extra.dart';
import '../bills/mark_paid_sheet.dart';
import '../../ui/widgets.dart';
import '../insights/drilldown_sheet.dart';
import '../settings/accounts_screen.dart' show allAccountsProvider;
import '../settings/manage_widgets.dart' show accountLabel;
import '../stats.dart';
import 'transaction_sheet.dart';

/// [foreign] = other currencies; its chip shows only when there are any.
enum ActivityFilter { all, spent, received, review, transfers, foreign }

enum _ActivitySort { newest, oldest, highest, lowest }

enum _ActivityGroup { date, merchant, note }

/// Everything the Filters sheet can narrow the list by.
class ActivityFilters {
  const ActivityFilters({
    this.accountIds = const {},
    this.noAccount = false,
    this.categoryIds = const {},
    this.range,
    this.rangeLabel,
  });

  final Set<int> accountIds;

  /// Also (or only, when [accountIds] is empty) transactions with no account.
  final bool noAccount;
  final Set<int> categoryIds;
  final DateTimeRange? range;
  final String? rangeLabel;

  bool get isEmpty => accountIds.isEmpty && !noAccount && categoryIds.isEmpty && range == null;

  int get count => (accountIds.isNotEmpty || noAccount ? 1 : 0) + (categoryIds.isNotEmpty ? 1 : 0) + (range == null ? 0 : 1);

  ActivityFilters copyWith({
    Set<int>? accountIds,
    bool? noAccount,
    Set<int>? categoryIds,
    Object? range = _keep,
    Object? rangeLabel = _keep,
  }) => ActivityFilters(
    accountIds: accountIds ?? this.accountIds,
    noAccount: noAccount ?? this.noAccount,
    categoryIds: categoryIds ?? this.categoryIds,
    range: identical(range, _keep) ? this.range : range as DateTimeRange?,
    rangeLabel: identical(rangeLabel, _keep) ? this.rangeLabel : rangeLabel as String?,
  );

  static const _keep = Object();

  bool matches(Transaction t) {
    if (accountIds.isNotEmpty || noAccount) {
      final ok = t.accountId == null ? noAccount : accountIds.contains(t.accountId);
      if (!ok) return false;
    }
    if (categoryIds.isNotEmpty && !categoryIds.contains(t.categoryId)) return false;
    return true;
  }
}

/// Transactions in a date range, straight from the database (so ranges older
/// than the newest 2000 transactions still work).
final _rangeTxnsProvider = StreamProvider.family<List<TxnView>, (DateTime, DateTime)>((ref, r) {
  ref.watch(homeCurrencyProvider);
  return ref.watch(databaseProvider).watchTxns(from: r.$1, to: r.$2);
});

class ActivityScreen extends ConsumerStatefulWidget {
  const ActivityScreen({
    super.key,
    this.initialFilter,
    this.initialAccountId,
    this.initialCategoryId,
    this.initialQuery,
  });

  final String? initialFilter;
  final int? initialAccountId;
  final int? initialCategoryId;
  final String? initialQuery;

  @override
  ConsumerState<ActivityScreen> createState() => _ActivityScreenState();
}

class _ActivityScreenState extends ConsumerState<ActivityScreen> {
  late ActivityFilter _filter = ActivityFilter.values.asNameMap()[widget.initialFilter] ?? ActivityFilter.all;
  late ActivityFilters _filters = ActivityFilters(
    accountIds: widget.initialAccountId == null ? const {} : {widget.initialAccountId!},
    categoryIds: widget.initialCategoryId == null ? const {} : {widget.initialCategoryId!},
  );
  late final _searchCtrl = TextEditingController(text: widget.initialQuery ?? '');
  late String _query = (widget.initialQuery ?? '').trim();
  String? _activeTag;
  _ActivitySort _sort = _ActivitySort.newest;
  _ActivityGroup _group = _ActivityGroup.date;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(ActivityScreen old) {
    super.didUpdateWidget(old);
    if (widget.initialFilter != old.initialFilter && widget.initialFilter != null) {
      _filter = ActivityFilter.values.asNameMap()[widget.initialFilter] ?? _filter;
    }
    if (widget.initialAccountId != old.initialAccountId && widget.initialAccountId != null) {
      _filters = _filters.copyWith(accountIds: {widget.initialAccountId!});
    }
    if (widget.initialCategoryId != old.initialCategoryId && widget.initialCategoryId != null) {
      _filters = _filters.copyWith(categoryIds: {widget.initialCategoryId!});
    }
    if (widget.initialQuery != old.initialQuery && widget.initialQuery != null) {
      _searchCtrl.text = widget.initialQuery!;
      _query = widget.initialQuery!.trim();
    }
  }

  bool _matches(TxnView v) {
    final t = v.txn;
    final ok = switch (_filter) {
      ActivityFilter.all => true,
      ActivityFilter.spent => t.direction == TxnDirection.debit && !t.isTransfer,
      ActivityFilter.received => t.direction == TxnDirection.credit && !t.isTransfer,
      ActivityFilter.review => t.status == TxnStatus.needsReview,
      ActivityFilter.transfers => t.isTransfer,
      ActivityFilter.foreign => t.isForeign,
    };
    if (!ok || !_filters.matches(t)) return false;
    if (_activeTag != null && !extractTags(t.note).contains(_activeTag)) return false;
    if (_query.isEmpty) return true;
    final q = _query.toLowerCase();
    return [
      t.merchant,
      t.counterparty,
      t.note,
      v.category?.name,
      v.account?.name,
      v.account?.last4,
      t.reference,
      (t.amountMinor ~/ minorPerUnit(t.currency)).toString(),
      plainAmount(t.amountMinor, t.currency),
      money(t.amountMinor, currency: t.currency, forceDecimals: true),
    ].any((s) => s?.toLowerCase().contains(q) ?? false);
  }

  int _effectiveAmount(Transaction t) => t.homeMinor ?? t.amountMinor;

  List<TxnView> _sorted(List<TxnView> list) => [...list]
    ..sort((a, b) => switch (_sort) {
      _ActivitySort.newest => b.txn.occurredAt.compareTo(a.txn.occurredAt),
      _ActivitySort.oldest => a.txn.occurredAt.compareTo(b.txn.occurredAt),
      _ActivitySort.highest => _effectiveAmount(b.txn).compareTo(_effectiveAmount(a.txn)),
      _ActivitySort.lowest => _effectiveAmount(a.txn).compareTo(_effectiveAmount(b.txn)),
    });

  Future<void> _openFilters() async {
    final result = await showModalBottomSheet<ActivityFilters>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _FilterSheet(initial: _filters),
    );
    if (result != null) setState(() => _filters = result);
  }

  @override
  Widget build(BuildContext context) {
    final range = _filters.range;
    final txns = range == null
        ? ref.watch(allTxnsProvider)
        : ref.watch(
            _rangeTxnsProvider((
              DateTime(range.start.year, range.start.month, range.start.day),
              DateTime(range.end.year, range.end.month, range.end.day).add(const Duration(days: 1)),
            )),
          );
    final anyForeign = _filter == ActivityFilter.foreign || (txns.value?.any((v) => v.txn.isForeign) ?? false);
    final allTags = <String>{
      for (final v in txns.value ?? const <TxnView>[]) ...extractTags(v.txn.note),
    }.toList()..sort();
    final categories = ref.watch(categoriesProvider).value ?? const <Category>[];
    final accounts = ref.watch(allAccountsProvider).value ?? const <Account>[];
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 4),
              child: Row(
                children: [
                  Expanded(child: Text('Activity', style: context.text.headlineSmall)),
                  PopupMenuButton<Object>(
                    tooltip: 'Sort & group',
                    icon: const Icon(PhosphorIconsBold.arrowsDownUp, size: 20),
                    onSelected: (v) => setState(() {
                      if (v is _ActivitySort) _sort = v;
                      if (v is _ActivityGroup) _group = v;
                    }),
                    itemBuilder: (_) => [
                      const PopupMenuItem(enabled: false, child: Text('SORT BY')),
                      for (final s in _ActivitySort.values)
                        CheckedPopupMenuItem(
                          value: s,
                          checked: _sort == s,
                          child: Text(switch (s) {
                            _ActivitySort.newest => 'Newest first',
                            _ActivitySort.oldest => 'Oldest first',
                            _ActivitySort.highest => 'Highest amount',
                            _ActivitySort.lowest => 'Lowest amount',
                          }),
                        ),
                      const PopupMenuDivider(),
                      const PopupMenuItem(enabled: false, child: Text('GROUP BY')),
                      for (final g in _ActivityGroup.values)
                        CheckedPopupMenuItem(
                          value: g,
                          checked: _group == g,
                          child: Text(switch (g) {
                            _ActivityGroup.date => 'Date (timeline)',
                            _ActivityGroup.merchant => 'Merchant / header',
                            _ActivityGroup.note => 'Note / description',
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(width: 4),
                  Badge(
                    isLabelVisible: !_filters.isEmpty,
                    label: Text('${_filters.count}'),
                    child: IconButton.filledTonal(
                      tooltip: 'Filters',
                      onPressed: _openFilters,
                      icon: const Icon(PhosphorIconsRegular.slidersHorizontal, size: 20),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: TextField(
                controller: _searchCtrl,
                onChanged: (v) => setState(() => _query = v.trim()),
                decoration: InputDecoration(
                  hintText: 'Search merchant, category, note, amount',
                  prefixIcon: const Icon(PhosphorIconsRegular.magnifyingGlass),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear search',
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() => _query = '');
                          },
                          icon: const Icon(Icons.close, size: 18),
                        ),
                ),
              ),
            ),
            SizedBox(
              height: 52,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                children: [
                  for (final f in ActivityFilter.values)
                    if (f != ActivityFilter.foreign || anyForeign)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(switch (f) {
                            ActivityFilter.all => 'All',
                            ActivityFilter.spent => 'Spent',
                            ActivityFilter.received => 'Received',
                            ActivityFilter.review => 'Needs review',
                            ActivityFilter.transfers => 'Transfers',
                            ActivityFilter.foreign => 'Other currencies',
                          }),
                          selected: _filter == f,
                          onSelected: (_) => setState(() => _filter = f),
                        ),
                      ),
                ],
              ),
            ),
            if (!_filters.isEmpty || _activeTag != null || _group != _ActivityGroup.date || _sort != _ActivitySort.newest)
              SizedBox(
                height: 44,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  children: [
                    if (_filters.accountIds.isNotEmpty || _filters.noAccount)
                      _ActiveChip(
                        label: [
                          for (final a in accounts)
                            if (_filters.accountIds.contains(a.id)) accountLabel(a),
                          if (_filters.noAccount) 'No account',
                        ].join(', '),
                        icon: PhosphorIconsBold.bank,
                        onClear: () => setState(() => _filters = _filters.copyWith(accountIds: {}, noAccount: false)),
                      ),
                    if (_filters.categoryIds.isNotEmpty)
                      _ActiveChip(
                        label: [
                          for (final c in categories)
                            if (_filters.categoryIds.contains(c.id)) c.name,
                        ].join(', '),
                        icon: PhosphorIconsBold.receipt,
                        onClear: () => setState(() => _filters = _filters.copyWith(categoryIds: {})),
                      ),
                    if (_filters.range != null)
                      _ActiveChip(
                        label: _filters.rangeLabel ?? _rangeText(_filters.range!),
                        icon: PhosphorIconsBold.calendarBlank,
                        onClear: () => setState(() => _filters = _filters.copyWith(range: null, rangeLabel: null)),
                      ),
                    if (_activeTag != null)
                      _ActiveChip(
                        label: _activeTag!,
                        icon: PhosphorIconsBold.hash,
                        onClear: () => setState(() => _activeTag = null),
                      ),
                    if (_sort != _ActivitySort.newest)
                      _ActiveChip(
                        label: switch (_sort) {
                          _ActivitySort.oldest => 'Oldest first',
                          _ActivitySort.highest => 'Highest first',
                          _ActivitySort.lowest => 'Lowest first',
                          _ActivitySort.newest => '',
                        },
                        icon: PhosphorIconsBold.arrowsDownUp,
                        onClear: () => setState(() => _sort = _ActivitySort.newest),
                      ),
                    if (_group != _ActivityGroup.date)
                      _ActiveChip(
                        label: _group == _ActivityGroup.merchant ? 'By merchant' : 'By note',
                        icon: PhosphorIconsBold.listBullets,
                        onClear: () => setState(() => _group = _ActivityGroup.date),
                      ),
                    TextButton(
                      onPressed: () => setState(() {
                        _filters = const ActivityFilters();
                        _activeTag = null;
                        _sort = _ActivitySort.newest;
                        _group = _ActivityGroup.date;
                      }),
                      child: const Text('Clear all'),
                    ),
                  ],
                ),
              ),
            if (allTags.isNotEmpty)
              SizedBox(
                height: 40,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                  children: [
                    for (final tag in allTags)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: FilterChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(tag),
                          selected: _activeTag == tag,
                          onSelected: (on) => setState(() => _activeTag = on ? tag : null),
                        ),
                      ),
                  ],
                ),
              ),
            Expanded(
              child: txns.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => Center(child: Text('$e')),
                data: (all) {
                  final list = _sorted(all.where(_matches).toList());
                  if (list.isEmpty) {
                    final filtered = _filter != ActivityFilter.all || !_filters.isEmpty || _query.isNotEmpty || _activeTag != null;
                    return ListView(
                      children: [
                        EmptyState(
                          icon: _filter == ActivityFilter.review
                              ? PhosphorIconsFill.checkCircle
                              : PhosphorIconsFill.receipt,
                          title: _filter == ActivityFilter.review ? 'All clear' : 'No transactions',
                          message: _filter == ActivityFilter.review
                              ? 'Nothing needs your attention right now.'
                              : filtered
                              ? 'Try a different filter or search.'
                              : 'Transactions from your bank SMS show up automatically. You can also add one with +.',
                        ),
                      ],
                    );
                  }
                  final showSummary = _filters.isEmpty && _query.isEmpty && _filter == ActivityFilter.all && _activeTag == null;
                  if (_group != _ActivityGroup.date) {
                    return _SummaryGroupsList(
                      list: list,
                      summary: showSummary ? null : list,
                      by: _group == _ActivityGroup.merchant ? TxnGroupBy.merchant : TxnGroupBy.note,
                    );
                  }
                  return _GroupedList(
                    list: list,
                    flat: _sort != _ActivitySort.newest,
                    summary: showSummary ? null : list,
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _rangeText(DateTimeRange r) {
  final f = DateFormat('d MMM yyyy');
  return '${f.format(r.start)} – ${f.format(r.end)}';
}

class _ActiveChip extends StatelessWidget {
  const _ActiveChip({required this.label, required this.icon, required this.onClear});
  final String label;
  final IconData icon;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(right: 8),
    child: InputChip(
      avatar: Icon(icon, size: 14),
      label: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 180),
        child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      onDeleted: onClear,
    ),
  );
}

class _GroupedList extends ConsumerWidget {
  const _GroupedList({required this.list, this.summary, this.flat = false});
  final List<TxnView> list;
  final bool flat;

  /// When set, a totals row for these (filtered) transactions leads the list.
  final List<TxnView>? summary;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final billsById = {for (final b in ref.watch(billsProvider).value ?? const <Bill>[]) b.id: b};
    final billLabelByTxn = <int, String>{
      for (final p in ref.watch(allBillPaymentsProvider).value ?? const <BillPayment>[])
        if (p.transactionId != null && billsById.containsKey(p.billId))
          p.transactionId!: '${billsById[p.billId]!.isSubscription ? 'Sub' : 'Bill'} · ${billsById[p.billId]!.name}',
    };
    // Per-day spend, computed once when grouped by date.
    final spentByDay = <DateTime, int>{};
    if (!flat) {
      for (final x in list) {
        if (x.txn.isTransfer || x.txn.direction != TxnDirection.debit) continue;
        final d = DateTime(x.txn.occurredAt.year, x.txn.occurredAt.month, x.txn.occurredAt.day);
        spentByDay[d] = (spentByDay[d] ?? 0) + (x.txn.homeMinor ?? 0);
      }
    }
    // Flatten into headers + rows so the list stays lazily built.
    final items = <Object>[];
    if (summary != null) items.add(_Totals(summary!));
    if (flat) {
      items.addAll(list);
    } else {
      DateTime? day;
      for (final v in list) {
        final d = DateTime(v.txn.occurredAt.year, v.txn.occurredAt.month, v.txn.occurredAt.day);
        if (d != day) {
          day = d;
          items.add((d, spentByDay[d] ?? 0));
        }
        items.add(v);
      }
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 100),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final item = items[i];
        if (item is _Totals) return _TotalsBar(totals: item);
        if (item is (DateTime, int)) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(12, 18, 12, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    dayLabel(item.$1),
                    style: context.text.labelLarge?.copyWith(color: context.colors.onSurfaceVariant),
                  ),
                ),
                if (item.$2 > 0)
                  Text(
                    '−${money(item.$2)}',
                    style: context.text.labelLarge?.copyWith(color: context.colors.onSurfaceVariant),
                  ),
              ],
            ),
          );
        }
        final v = item as TxnView;
        return TransactionTile(
          view: v,
          showDate: flat,
          billLabel: billLabelByTxn[v.txn.id],
          onTap: () => showTransactionSheet(context, v.txn.id),
        );
      },
    );
  }
}

class _SummaryGroupsList extends StatelessWidget {
  const _SummaryGroupsList({required this.list, this.summary, required this.by});
  final List<TxnView> list;
  final List<TxnView>? summary;
  final TxnGroupBy by;

  @override
  Widget build(BuildContext context) {
    final groups = groupTxnsBy(list, by: by);
    final totals = summary == null ? null : _Totals(summary!);
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 100),
      itemCount: groups.length + (totals == null ? 0 : 1),
      itemBuilder: (context, i) {
        if (totals != null && i == 0) return _TotalsBar(totals: totals);
        final g = groups[i - (totals == null ? 0 : 1)];
        return Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
          child: AppCard(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            onTap: () => showTxnDrilldown(
              context,
              title: g.label,
              subtitle: by == TxnGroupBy.merchant ? 'By merchant / header' : 'By note',
              txns: g.txns,
            ),
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: CategoryBadge(category: g.category, size: 38),
              title: Text(g.label, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text('${g.txns.length} transaction${g.txns.length == 1 ? '' : 's'}'),
              trailing: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (g.spent > 0)
                    Text('−${money(g.spent)}', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                  if (g.received > 0)
                    Text(
                      '+${money(g.received)}',
                      style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700, color: Palette.income),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Totals {
  _Totals(List<TxnView> list) {
    for (final v in list) {
      final t = v.txn;
      count++;
      if (t.isTransfer) continue;
      final a = t.homeMinor;
      if (a == null) {
        unconverted++;
        continue;
      }
      if (t.direction == TxnDirection.debit) {
        spent += a;
      } else {
        received += a;
      }
    }
  }
  int count = 0, spent = 0, received = 0, unconverted = 0;
}

class _TotalsBar extends StatelessWidget {
  const _TotalsBar({required this.totals});
  final _Totals totals;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
    child: AppCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${totals.count} transaction${totals.count == 1 ? '' : 's'}',
                  style: context.text.labelLarge?.copyWith(color: context.colors.onSurfaceVariant),
                ),
              ),
              Text(
                '−${money(totals.spent)}',
                style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(width: 14),
              Text(
                '+${money(totals.received)}',
                style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700, color: Palette.income),
              ),
            ],
          ),
          if (totals.unconverted > 0)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '${totals.unconverted} foreign-currency transaction${totals.unconverted == 1 ? '' : 's'} excluded until converted',
                style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
              ),
            ),
        ],
      ),
    ),
  );
}

// ------------------------------------------------------------ filters sheet

class _FilterSheet extends ConsumerStatefulWidget {
  const _FilterSheet({required this.initial});
  final ActivityFilters initial;

  @override
  ConsumerState<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends ConsumerState<_FilterSheet> {
  late var _f = widget.initial;

  DateTimeRange _month(int back) {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month - back);
    return DateTimeRange(start: start, end: DateTime(start.year, start.month + 1, 0));
  }

  List<(String, DateTimeRange)> get _presets {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return [
      ('Today', DateTimeRange(start: today, end: today)),
      ('Last 7 days', DateTimeRange(start: today.subtract(const Duration(days: 6)), end: today)),
      ('Last 30 days', DateTimeRange(start: today.subtract(const Duration(days: 29)), end: today)),
      ('This month', _month(0)),
      ('Last month', _month(1)),
      ('Last 3 months', DateTimeRange(start: DateTime(now.year, now.month - 2), end: today)),
      ('This year', DateTimeRange(start: DateTime(now.year), end: today)),
    ];
  }

  Future<void> _custom() async {
    final now = DateTime.now();
    final r = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2015),
      lastDate: now,
      initialDateRange: _f.range,
    );
    if (r != null) setState(() => _f = _f.copyWith(range: r, rangeLabel: null));
  }

  @override
  Widget build(BuildContext context) {
    final accounts = ref.watch(allAccountsProvider).value ?? const <Account>[];
    final cats = ref.watch(categoriesProvider).value ?? const <Category>[];
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.8,
      maxChildSize: 0.95,
      builder: (_, scroll) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 8, 0),
            child: Row(
              children: [
                Expanded(child: Text('Filters', style: context.text.titleLarge)),
                TextButton(
                  onPressed: () => setState(() => _f = const ActivityFilters()),
                  child: const Text('Reset'),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              controller: scroll,
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              children: [
                const SectionHeader('Account'),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final a in accounts)
                      FilterChip(
                        label: Text(accountLabel(a)),
                        selected: _f.accountIds.contains(a.id),
                        onSelected: (on) => setState(() {
                          final s = {..._f.accountIds};
                          on ? s.add(a.id) : s.remove(a.id);
                          _f = _f.copyWith(accountIds: s);
                        }),
                      ),
                    FilterChip(
                      label: const Text('No account'),
                      selected: _f.noAccount,
                      onSelected: (on) => setState(() => _f = _f.copyWith(noAccount: on)),
                    ),
                  ],
                ),
                const SectionHeader('Time period'),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final (label, r) in _presets)
                      ChoiceChip(
                        label: Text(label),
                        selected: _f.rangeLabel == label,
                        onSelected: (on) => setState(
                          () => _f = on ? _f.copyWith(range: r, rangeLabel: label) : _f.copyWith(range: null, rangeLabel: null),
                        ),
                      ),
                    ChoiceChip(
                      avatar: const Icon(PhosphorIconsRegular.calendarBlank, size: 16),
                      label: Text(_f.range != null && _f.rangeLabel == null ? _rangeText(_f.range!) : 'Custom range…'),
                      selected: _f.range != null && _f.rangeLabel == null,
                      onSelected: (_) => _custom(),
                    ),
                  ],
                ),
                const SectionHeader('Category'),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final c in cats)
                      FilterChip(
                        label: Text(c.name),
                        selected: _f.categoryIds.contains(c.id),
                        onSelected: (on) => setState(() {
                          final s = {..._f.categoryIds};
                          on ? s.add(c.id) : s.remove(c.id);
                          _f = _f.copyWith(categoryIds: s);
                        }),
                      ),
                  ],
                ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: FilledButton(
                onPressed: () => Navigator.pop(context, _f),
                child: Text(_f.isEmpty ? 'Show everything' : 'Apply filters'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
