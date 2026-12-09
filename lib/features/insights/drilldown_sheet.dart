import 'package:flutter/material.dart';

import '../../core/format.dart';
import '../../data/db/database.dart';
import '../../ui/widgets.dart';
import '../activity/transaction_sheet.dart';

/// Insights drill-down: every payment behind a category or merchant total.
Future<void> showTxnDrilldown(
  BuildContext context, {
  required String title,
  required String subtitle,
  required List<TxnView> txns,
}) => showModalBottomSheet(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => DraggableScrollableSheet(
    expand: false,
    initialChildSize: 0.8,
    maxChildSize: 0.95,
    builder: (_, scroll) => _Drilldown(title: title, subtitle: subtitle, txns: txns, scroll: scroll),
  ),
);

class _Drilldown extends StatelessWidget {
  const _Drilldown({required this.title, required this.subtitle, required this.txns, required this.scroll});

  final String title;
  final String subtitle;
  final List<TxnView> txns;
  final ScrollController scroll;

  @override
  Widget build(BuildContext context) {
    final sorted = [...txns]..sort((a, b) => b.txn.occurredAt.compareTo(a.txn.occurredAt));
    final total = sorted.fold<int>(0, (s, v) => s + (v.txn.homeMinor ?? 0));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: context.text.titleLarge),
                    Text(
                      '$subtitle · ${sorted.length} transaction${sorted.length == 1 ? '' : 's'}',
                      style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              Text(
                money(total),
                style: context.text.titleLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: sorted.isEmpty
              ? const Center(child: Text('No transactions'))
              : ListView.builder(
                  controller: scroll,
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 32),
                  itemCount: sorted.length,
                  itemBuilder: (context, i) => TransactionTile(
                    view: sorted[i],
                    showDate: true,
                    onTap: () => showTransactionSheet(context, sorted[i].txn.id),
                  ),
                ),
        ),
      ],
    );
  }
}
