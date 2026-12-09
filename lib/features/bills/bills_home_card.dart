import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/format.dart';
import '../../core/theme/icons.dart';
import '../../core/theme/palette.dart';
import '../../data/db/database.dart';
import '../../providers_extra.dart';
import '../../ui/widgets.dart';
import 'bill_detail_screen.dart';
import 'bill_detection.dart';
import 'bill_schedule.dart';
import 'bills_screen.dart';
import 'mark_paid_sheet.dart';

/// Home: the bills and subscriptions that are running, nothing else. The only
/// create button here shows when there are none at all; otherwise adding is
/// the small + next to the title (or inside All bills).
class BillsShortcutCard extends ConsumerWidget {
  const BillsShortcutCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final today = DateTime.now();
    final all = ref.watch(billsProvider).value ?? const <Bill>[];
    final running = all.where((b) => b.active).toList()..sort((a, b) => a.nextDue.compareTo(b.nextDue));
    final suggestions = ref.watch(billSuggestionsProvider);
    final shown = running.take(4).toList();

    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 0, 0),
            child: Row(
              children: [
                Expanded(child: Text('Bills & subscriptions', style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
                if (all.isNotEmpty) ...[
                  IconButton(
                    tooltip: 'Add bill / subscription',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => showBillEditor(context),
                    icon: const Icon(PhosphorIconsBold.plus, size: 20),
                  ),
                  TextButton(onPressed: () => context.push('/bills'), child: const Text('All bills')),
                ],
              ],
            ),
          ),
          if (all.isEmpty)
            AppCard(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(PhosphorIconsFill.bellRinging, color: Palette.amber),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Add rent, EMIs or subscriptions and get reminded before they are due.',
                          style: context.text.bodyMedium,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.tonalIcon(
                      onPressed: () => showBillEditor(context),
                      icon: const Icon(PhosphorIconsBold.plus, size: 16),
                      label: const Text('Add bill / subscription'),
                    ),
                  ),
                ],
              ),
            )
          else if (shown.isNotEmpty)
            AppCard(
              padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
              child: Column(
                children: [
                  for (final b in shown)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      leading: Icon(
                        b.isSubscription ? PhosphorIconsFill.repeat : PhosphorIconsFill.bellRinging,
                        color: daysUntil(b.nextDue, today) < 0 ? Palette.coral : Palette.amber,
                      ),
                      title: Text(b.name),
                      subtitle: Text('${dueLabel(b.nextDue, today)} · ${dayLabel(b.nextDue)}'),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (b.amountMinor > 0) Text(money(b.amountMinor, currency: b.currency)),
                          IconButton(
                            tooltip: 'Mark as paid',
                            onPressed: () => showMarkPaidSheet(context, b),
                            icon: const Icon(PhosphorIconsRegular.checkCircle, size: 22),
                          ),
                        ],
                      ),
                      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => BillDetailScreen(billId: b.id))),
                    ),
                ],
              ),
            )
          else
            AppCard(
              padding: const EdgeInsets.all(14),
              child: Text('No active bills. Resume one in All bills.', style: context.text.bodyMedium?.copyWith(color: context.colors.onSurfaceVariant)),
            ),
          for (final s in suggestions.take(2))
            Padding(padding: const EdgeInsets.only(top: 8), child: BillSuggestionTile(suggestion: s, compact: true)),
        ],
      ),
    );
  }
}
