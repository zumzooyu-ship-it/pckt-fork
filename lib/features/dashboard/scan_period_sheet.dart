import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/theme/icons.dart';
import '../../core/theme/palette.dart';
import '../../data/db/tables.dart';
import '../../ingestion/ingestion_service.dart';
import '../../ingestion/parser/parsed_txn.dart';
import '../../providers.dart';
import '../../ui/widgets.dart';

/// Top-right Scan button on Home: choose a period, preview all detected SMS
/// transactions, and import ONLY after the user taps Confirm.
Future<void> showScanPeriodSheet(BuildContext context, WidgetRef ref) async {
  final choice = await showModalBottomSheet<_Choice>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (_) => const _ScanPeriodSheet(),
  );
  if (choice == null || !context.mounted) return;
  DateTime? to;
  var from = choice.from;
  if (choice.custom) {
    final now = DateTime.now();
    final r = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2015),
      lastDate: now,
      initialDateRange: DateTimeRange(start: DateTime(now.year, now.month - 1, now.day), end: now),
      helpText: 'Scan messages between',
    );
    if (r == null || !context.mounted) return;
    from = r.start;
    to = r.end;
  }
  await runPreviewAndConfirmScan(
    context,
    ref,
    title: choice.title,
    from: from ?? DateTime.now().subtract(const Duration(days: 1)),
    to: to,
    latest: choice.latest,
  );
}

/// Runs a dry-run SMS scan for [from]..[to], shows a selectable preview sheet,
/// and imports only the items confirmed by the user.
Future<void> runPreviewAndConfirmScan(
  BuildContext context,
  WidgetRef ref, {
  required String title,
  required DateTime from,
  DateTime? to,
  bool latest = false,
}) async {
  final ctrl = ref.read(smsSyncProvider.notifier);
  final messenger = ScaffoldMessenger.of(context);
  messenger.showSnackBar(const SnackBar(content: Text('Scanning messages for preview…'), duration: Duration(seconds: 2)));
  final items = await ctrl.previewScanPeriod(from: from, to: to, latest: latest);
  messenger.hideCurrentSnackBar();
  if (!context.mounted) return;
  if (items == null) {
    final err = ref.read(smsSyncProvider).error;
    messenger.showSnackBar(SnackBar(content: Text(err ?? 'SMS is not connected')));
    return;
  }
  if (items.isEmpty) {
    messenger.showSnackBar(SnackBar(content: Text('$title: No new transactions found')));
    return;
  }
  final confirmed = await showModalBottomSheet<List<RawInput>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      maxChildSize: 0.95,
      builder: (_, scroll) => _ScanPreviewSheet(title: title, items: items, scroll: scroll),
    ),
  );
  if (confirmed == null || confirmed.isEmpty || !context.mounted) return;
  final report = await ctrl.importPreviewed(confirmed);
  if (!context.mounted) return;
  messenger.showSnackBar(
    SnackBar(
      content: Text(
        report == null
            ? 'Import failed'
            : '$title: Imported ${report.added} transaction${report.added == 1 ? '' : 's'}'
                  '${report.merged > 0 ? ' · ${report.merged} merged' : ''}',
      ),
    ),
  );
}

class _ScanPreviewSheet extends StatefulWidget {
  const _ScanPreviewSheet({required this.title, required this.items, required this.scroll});
  final String title;
  final List<ScanPreviewItem> items;
  final ScrollController scroll;

  @override
  State<_ScanPreviewSheet> createState() => _ScanPreviewSheetState();
}

class _ScanPreviewSheetState extends State<_ScanPreviewSheet> {
  late final Set<int> _selected = {for (var i = 0; i < widget.items.length; i++) i};
  var _filter = 0; // 0 = All, 1 = New only, 2 = Merges only

  @override
  Widget build(BuildContext context) {
    final visibleIdx = [
      for (var i = 0; i < widget.items.length; i++)
        if (_filter == 0 || (_filter == 1 && !widget.items[i].willMerge) || (_filter == 2 && widget.items[i].willMerge)) i,
    ];
    final mergeCount = widget.items.where((x) => x.willMerge).length;
    final newCount = widget.items.length - mergeCount;
    final allVisibleSelected = visibleIdx.isNotEmpty && visibleIdx.every(_selected.contains);
    var debitMinor = 0;
    var creditMinor = 0;
    for (final i in _selected) {
      final t = widget.items[i].txn;
      if (t.direction == TxnDirection.debit) {
        debitMinor += t.amountMinor;
      } else {
        creditMinor += t.amountMinor;
      }
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Preview · ${widget.items.length} found',
                      style: context.text.titleLarge,
                    ),
                  ),
                  TextButton(
                    onPressed: () => setState(() {
                      if (allVisibleSelected) {
                        _selected.removeAll(visibleIdx);
                      } else {
                        _selected.addAll(visibleIdx);
                      }
                    }),
                    child: Text(allVisibleSelected ? 'Unselect shown' : 'Select shown'),
                  ),
                ],
              ),
              Text(
                '${widget.title} · Selected: ${_selected.length} of ${widget.items.length}'
                '${debitMinor > 0 ? ' · Out ${money(debitMinor)}' : ''}'
                '${creditMinor > 0 ? ' · In ${money(creditMinor)}' : ''}',
                style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
              ),
              if (mergeCount > 0) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  children: [
                    ChoiceChip(
                      label: Text('All (${widget.items.length})'),
                      selected: _filter == 0,
                      onSelected: (_) => setState(() => _filter = 0),
                    ),
                    ChoiceChip(
                      label: Text('New ($newCount)'),
                      selected: _filter == 1,
                      onSelected: (_) => setState(() => _filter = 1),
                    ),
                    ChoiceChip(
                      label: Text('Merges ($mergeCount)'),
                      selected: _filter == 2,
                      onSelected: (_) => setState(() => _filter = 2),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView.separated(
            controller: widget.scroll,
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
            itemCount: visibleIdx.length,
            separatorBuilder: (_, _) => const SizedBox(height: 6),
            itemBuilder: (_, idx) {
              final i = visibleIdx[idx];
              final item = widget.items[i];
              final t = item.txn;
              final credit = t.direction == TxnDirection.credit;
              final checked = _selected.contains(i);
              return AppCard(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                onTap: () => setState(() => checked ? _selected.remove(i) : _selected.add(i)),
                child: Row(
                  children: [
                    Checkbox(
                      value: checked,
                      onChanged: (v) => setState(() => v == true ? _selected.add(i) : _selected.remove(i)),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            t.merchant ?? t.institution ?? item.input.sender,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.text.titleSmall,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${dateTimeLabel(t.occurredAt)}'
                            '${t.accountHint != null ? ' · ••${t.accountHint}' : ''}'
                            '${item.willMerge ? ' · Already in Pckt (merges)' : ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.text.labelSmall?.copyWith(color: context.colors.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${credit ? '+' : '−'}${money(t.amountMinor, currency: t.currency)}',
                      style: context.text.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: credit ? Palette.income : context.colors.onSurface,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: FilledButton.icon(
                    onPressed: _selected.isEmpty
                        ? null
                        : () => Navigator.pop(context, [for (final i in _selected) widget.items[i].input]),
                    icon: const Icon(PhosphorIconsBold.check, size: 18),
                    label: Text('Confirm & Import (${_selected.length})'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _Choice {
  const _Choice(this.title, {this.from, this.latest = false, this.custom = false});
  final String title;
  final DateTime? from;
  final bool latest;
  final bool custom;
}

class _ScanPeriodSheet extends StatelessWidget {
  const _ScanPeriodSheet();

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    DateTime monthsAgo(int m) => DateTime(now.year, now.month - m, now.day);
    final days7 = DateTime(now.year, now.month, now.day).subtract(const Duration(days: 7));
    final options = <(IconData, String, String, _Choice)>[
      (PhosphorIconsRegular.lightning, 'Latest only', 'Today and yesterday', const _Choice('Latest', latest: true)),
      (PhosphorIconsRegular.calendarBlank, 'Last 7 days', 'Since ${dayLabel(days7)}', _Choice('Last 7 days', from: days7)),
      (PhosphorIconsRegular.calendarBlank, 'Last month', 'Since ${dayLabel(monthsAgo(1))}', _Choice('Last month', from: monthsAgo(1))),
      (PhosphorIconsRegular.calendarBlank, 'Last 3 months', 'Since ${dayLabel(monthsAgo(3))}', _Choice('Last 3 months', from: monthsAgo(3))),
      (PhosphorIconsRegular.calendarBlank, 'Last 6 months', 'Since ${dayLabel(monthsAgo(6))}', _Choice('Last 6 months', from: monthsAgo(6))),
      (PhosphorIconsRegular.calendarBlank, 'Last year', 'Since ${dayLabel(monthsAgo(12))}', _Choice('Last year', from: monthsAgo(12))),
      (Icons.date_range, 'Custom period…', 'Pick a start and end date', const _Choice('Custom period', custom: true)),
    ];
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Text('Scan messages', style: context.text.titleLarge),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              'Pick a period to preview detected SMS transactions first — nothing is imported until you confirm.',
              style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
            ),
          ),
          for (final o in options)
            ListTile(
              leading: Icon(o.$1),
              title: Text(o.$2),
              subtitle: Text(o.$3),
              onTap: () => Navigator.pop(context, o.$4),
            ),
        ],
      ),
    );
  }
}
