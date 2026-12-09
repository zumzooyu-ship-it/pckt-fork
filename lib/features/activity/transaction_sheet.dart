import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/icons.dart';

import '../../core/format.dart';
import '../../core/theme/palette.dart';
import '../../data/db/database.dart';
import '../../providers.dart';
import '../../ui/widgets.dart';
import '../../ui/form_fields.dart';
import 'conversion_sheet.dart';
import '../settings/manage_widgets.dart' show accountLabel;
import 'edit_transaction_sheet.dart';
import '../../providers_extra.dart';
import '../bills/bill_detail_screen.dart';
import '../bills/bill_schedule.dart' show dateOnly, daysUntil;
import '../bills/mark_paid_sheet.dart';
import '../templates/templates_screen.dart' show openTemplateEditor;
import 'category_picker.dart' show askLearnCategoryRule;
import 'link_sheet.dart';
import '../../data/db/extras2.dart';
import '../../data/db/extras.dart';

Future<void> showTransactionSheet(BuildContext context, int id) => showModalBottomSheet(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => DraggableScrollableSheet(
    expand: false,
    initialChildSize: 0.75,
    maxChildSize: 0.95,
    builder: (_, scroll) => TransactionSheet(id: id, scroll: scroll),
  ),
);

class TransactionSheet extends ConsumerWidget {
  const TransactionSheet({super.key, required this.id, required this.scroll});

  final int id;
  final ScrollController scroll;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(txnProvider(id)).value;
    if (view == null) return const SizedBox(height: 200);
    final t = view.txn;
    final db = ref.read(databaseProvider);
    final credit = t.direction == TxnDirection.credit;
    final sources = ref.watch(txnSourcesProvider(id)).value ?? const [];

    return ListView(
      controller: scroll,
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
      children: [
        Center(
          child: CategoryBadge(category: view.category, isTransfer: t.isTransfer, size: 64),
        ),
        const SizedBox(height: 14),
        Center(
          child: Text(
            '${credit ? '+' : '−'}${money(t.amountMinor, currency: t.currency, forceDecimals: true)}',
            style: context.text.displaySmall?.copyWith(
              color: credit && !t.isTransfer ? Palette.income : null,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        if (t.convertedMinor != null && t.convertedCurrency != null)
          Center(
            child: Text(
              '≈ ${money(t.convertedMinor!, currency: t.convertedCurrency, forceDecimals: true)}',
              style: context.text.titleSmall?.copyWith(color: context.colors.onSurfaceVariant),
            ),
          ),
        if (t.linkedMinor > 0 && !t.isTransfer)
          Center(
            child: Text(
              credit
                  ? '${money(t.linkedMinor, currency: t.currency)} of this is a repayment'
                  : 'Your share ${money(t.amountMinor - t.linkedMinor, currency: t.currency)}',
              style: context.text.titleSmall?.copyWith(color: Palette.mint, fontWeight: FontWeight.w700),
            ),
          ),
        const SizedBox(height: 4),
        Center(
          child: Text(txnTitle(t), style: context.text.titleMedium, textAlign: TextAlign.center),
        ),
        const SizedBox(height: 4),
        Center(
          child: Text(
            dateTimeLabel(t.occurredAt),
            style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
          ),
        ),
        const SizedBox(height: 14),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            // "Cash" only when the Cash account itself was used; a bank account
            // is never also shown as cash. "Bank" adds nothing next to the account.
            if (t.mode != PaymentMode.other && (t.mode != PaymentMode.cash || view.account?.kind == AccountKind.cash))
              InfoPill(icon: modeIcon(t.mode), label: modeLabel(t.mode)),
            if (view.account != null)
              InfoPill(icon: PhosphorIconsBold.bank, label: accountLabel(view.account!), color: Color(view.account!.color))
            else if (t.accountHint != null)
              InfoPill(icon: PhosphorIconsBold.bank, label: '••${t.accountHint}'),
            if (t.reference != null) InfoPill(icon: PhosphorIconsBold.hash, label: t.reference!),
            if (t.counterparty != null && t.counterparty != t.merchant)
              InfoPill(icon: PhosphorIconsBold.at, label: t.counterparty!),
            Builder(
              builder: (_) {
                final bp = (ref.watch(allBillPaymentsProvider).value ?? const <BillPayment>[])
                    .where((p) => p.transactionId == t.id)
                    .firstOrNull;
                if (bp == null) return const SizedBox.shrink();
                final bill = (ref.watch(billsProvider).value ?? const <Bill>[])
                    .where((b) => b.id == bp.billId)
                    .firstOrNull;
                if (bill == null) return const SizedBox.shrink();
                return InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => BillDetailScreen(billId: bill.id)),
                  ),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: Palette.violet.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Palette.violet.withValues(alpha: 0.45), width: 1),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          bill.isSubscription ? PhosphorIconsBold.repeat : PhosphorIconsFill.bellRinging,
                          size: 14,
                          color: Palette.violet,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'Linked ${bill.isSubscription ? 'Subscription' : 'Bill'} · ${bill.name}',
                          style: context.text.labelMedium?.copyWith(color: Palette.violet, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(width: 4),
                        const Icon(PhosphorIconsBold.caretRight, size: 12, color: Palette.violet),
                      ],
                    ),
                  ),
                );
              },
            ),
          ],
        ),
        const SizedBox(height: 16),
        CategoryField(
          selectedId: t.isTransfer ? null : t.categoryId,
          income: credit,
          isTransfer: t.isTransfer,
          placeholder: 'Uncategorised',
          onSelected: (c) async {
            if (t.isTransfer) return;
            final m = t.merchant?.trim();
            if (m != null && m.isNotEmpty) {
              final learn = await askLearnCategoryRule(context, merchant: m, categoryName: c.name);
              if (learn == null) return;
              await db.setCategory(id, c.id, learnPattern: learn ? m.toLowerCase() : null);
            } else {
              await db.setCategory(id, c.id);
            }
          },
        ),
        if (t.merchant != null && !t.isTransfer)
          Padding(
            padding: const EdgeInsets.only(top: 6, left: 4),
            child: Text(
              'You can change just this transaction or save a rule for ${t.merchant}.',
              style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
            ),
          ),
        const SizedBox(height: 12),
        _NoteTile(txn: t),
        const SizedBox(height: 8),
        // One way in: "Edit details" (it also switches Expense / Income / Transfer).
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => showEditTransactionSheet(context, view),
                icon: const Icon(PhosphorIconsRegular.pencilSimple, size: 18),
                label: const Text('Edit details'),
              ),
            ),
            if (t.isTransfer) ...[
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _notATransfer(context, ref, t),
                  icon: const Icon(PhosphorIconsRegular.arrowUUpLeft, size: 18),
                  label: const Text('Not a transfer'),
                ),
              ),
            ] else if (!credit) ...[
              Builder(
                builder: (_) {
                  final bills = ref.watch(billsProvider).value ?? const <Bill>[];
                  final linked = (ref.watch(allBillPaymentsProvider).value ?? const <BillPayment>[])
                      .any((p) => p.transactionId == t.id);
                  final activeBills = bills.where((b) => b.active).toList();
                  if (linked || activeBills.isEmpty) return const SizedBox.shrink();
                  return Padding(
                    padding: const EdgeInsets.only(left: 10),
                    child: OutlinedButton.icon(
                      onPressed: () => _linkToBillSheet(context, ref, t, activeBills),
                      icon: const Icon(PhosphorIconsRegular.bellRinging, size: 18),
                      label: const Text('Link bill'),
                    ),
                  );
                },
              ),
            ],
          ],
        ),
        if (t.isForeign && t.homeMinor == null) ...[
          const SizedBox(height: 18),
          AppCard(
            color: Palette.amber.withValues(alpha: 0.12),
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                const Icon(PhosphorIconsFill.globeHemisphereWest, color: Palette.amber),
                const SizedBox(width: 12),
                Expanded(
                  child: Text("Paid in ${t.currency}, so it isn't in your ${Currencies.home} totals or budgets yet."),
                ),
                TextButton(
                  onPressed: () => showConversionSheet(context, t),
                  child: Text('Add ${currencySymbol(Currencies.home)}'),
                ),
              ],
            ),
          ),
        ] else if (t.isForeign)
          Center(
            child: TextButton.icon(
              onPressed: () => showConversionSheet(context, t),
              icon: const Icon(PhosphorIconsRegular.arrowsLeftRight, size: 18),
              label: Text('Change the ${Currencies.home} amount'),
            ),
          ),
        if (t.duplicateOfId != null) ...[
          const SizedBox(height: 18),
          _DuplicatePanel(id: id, otherId: t.duplicateOfId!),
        ] else if (t.status == TxnStatus.needsReview) ...[
          const SizedBox(height: 18),
          AppCard(
            color: Palette.amber.withValues(alpha: 0.12),
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                const Icon(PhosphorIconsFill.warningCircle, color: Palette.amber),
                const SizedBox(width: 12),
                const Expanded(child: Text('Parsed with low confidence. Does this look right?')),
                TextButton(onPressed: () => db.confirm(id), child: const Text('Looks right')),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        if (t.isTransfer) TransferPanel(txn: t) else LinksPanel(txn: t),
        const SizedBox(height: 12),
        SectionHeader('Sources (${sources.length})'),
        for (final s in sources) _SourceCard(message: s),
        const SizedBox(height: 20),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: Palette.coral,
            minimumSize: const Size.fromHeight(50),
            side: BorderSide(color: Palette.coral.withValues(alpha: 0.4)),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          ),
          onPressed: () async {
            final ok = await showDialog<bool>(
              context: context,
              builder: (c) => AlertDialog(
                title: const Text('Delete transaction?'),
                content: const Text('The source message stays hidden so it won\'t be re-imported.'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                  TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
                ],
              ),
            );
            if (ok == true && context.mounted) {
              Navigator.pop(context);
              await db.deleteTxn(id);
            }
          },
          icon: const Icon(PhosphorIconsRegular.trash),
          label: const Text('Delete'),
        ),
      ],
    );
  }
}

class _DuplicatePanel extends ConsumerWidget {
  const _DuplicatePanel({required this.id, required this.otherId});
  final int id;
  final int otherId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final other = ref.watch(txnProvider(otherId)).value;
    final db = ref.read(databaseProvider);
    return AppCard(
      color: Palette.amber.withValues(alpha: 0.12),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(PhosphorIconsFill.copy, color: Palette.amber, size: 20),
              const SizedBox(width: 10),
              Text('Possible duplicate', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
            ],
          ),
          const SizedBox(height: 8),
          if (other == null)
            const Text('The matching transaction no longer exists.')
          else
            TransactionTile(view: other, showDate: true),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(onPressed: () => db.confirm(id), child: const Text('Keep both')),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(44)),
                  onPressed: other == null
                      ? null
                      : () async {
                          Navigator.pop(context);
                          await db.mergeInto(id, otherId);
                        },
                  child: const Text('Merge'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SourceCard extends StatelessWidget {
  const _SourceCard({required this.message});
  final RawMessage message;

  @override
  Widget build(BuildContext context) {
    final icon = switch (message.source) {
      SourceKind.sms => PhosphorIconsFill.chatText,
      SourceKind.email => PhosphorIconsFill.envelopeSimple,
      SourceKind.manual => PhosphorIconsFill.pencilSimple,
      SourceKind.shortcut => PhosphorIconsFill.lightning,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: context.colors.surfaceContainerHigh, borderRadius: BorderRadius.circular(16)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 16, color: context.colors.onSurfaceVariant),
                const SizedBox(width: 8),
                Expanded(child: Text(message.sender, style: context.text.labelLarge)),
                if (message.parseStatus == ParseStatus.merged)
                  const InfoPill(icon: PhosphorIconsBold.gitMerge, label: 'merged', color: Palette.mint),
              ],
            ),
            const SizedBox(height: 8),
            SelectableText(message.body, style: context.text.bodySmall?.copyWith(height: 1.45)),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    dateTimeLabel(message.receivedAt),
                    style: context.text.labelSmall?.copyWith(color: context.colors.onSurfaceVariant),
                  ),
                ),
                if (message.source == SourceKind.sms || message.source == SourceKind.email)
                  TextButton.icon(
                    style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                    onPressed: () => openTemplateEditor(context, message: message),
                    icon: const Icon(PhosphorIconsRegular.magicWand, size: 15),
                    label: const Text('Teach Pckt'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// "This isn't a transfer": back to an ordinary expense / income, asking what
/// to do with the matching entry in the other account.
Future<void> _notATransfer(BuildContext context, WidgetRef ref, Transaction t) async {
  final db = ref.read(databaseProvider);
  var alsoPair = false;
  if (t.transferPairId != null) {
    final choice = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('No longer a transfer'),
        content: const Text('There is a matching entry in your other account. Should it stop being a transfer too?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Only this one')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Both')),
        ],
      ),
    );
    if (choice == null) return;
    alsoPair = choice;
  }
  await db.revertTransfer(t.id, alsoPair: alsoPair);
}

/// Notes on a transaction: shown as a card (tap to change) or an "Add a note" button.
class _NoteTile extends ConsumerWidget {
  const _NoteTile({required this.txn});
  final Transaction txn;

  static const _presetTags = ['#work', '#reimbursable', '#trip', '#tax'];

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    final ctrl = TextEditingController(text: txn.note ?? '');
    final existingTags = <String>{
      for (final v in ref.read(allTxnsProvider).value ?? const <TxnView>[]) ...extractTags(v.txn.note),
      ..._presetTags,
    }.take(10).toList();
    final saved = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Notes'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: ctrl,
                autofocus: true,
                minLines: 2,
                maxLines: 6,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(hintText: 'Anything worth remembering (use #tags to group)'),
              ),
              const SizedBox(height: 12),
              Text('Quick tags', style: c.text.labelMedium?.copyWith(color: c.colors.onSurfaceVariant)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final tag in existingTags)
                    ActionChip(
                      visualDensity: VisualDensity.compact,
                      label: Text(tag),
                      onPressed: () {
                        final cur = ctrl.text;
                        if (extractTags(cur).contains(tag)) return;
                        final sep = cur.isEmpty || cur.endsWith(' ') || cur.endsWith('\n') ? '' : ' ';
                        ctrl.text = '$cur$sep$tag ';
                        ctrl.selection = TextSelection.collapsed(offset: ctrl.text.length);
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          if ((txn.note ?? '').isNotEmpty) TextButton(onPressed: () => Navigator.pop(c, ''), child: const Text('Clear')),
          FilledButton(onPressed: () => Navigator.pop(c, ctrl.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    ctrl.dispose();
    if (saved == null) return;
    final db = ref.read(databaseProvider);
    await db.setNote(txn.id, saved.isEmpty ? null : saved);
    await db.syncTransferPair(txn.id);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final has = txn.note != null && txn.note!.isNotEmpty;
    final tags = extractTags(txn.note);
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => _edit(context, ref),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: context.colors.surfaceContainerHigh, borderRadius: BorderRadius.circular(16)),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(PhosphorIconsRegular.notePencil, size: 18, color: context.colors.onSurfaceVariant),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    has ? txn.note! : 'Add a note or #tag',
                    style: context.text.bodyMedium?.copyWith(color: has ? null : context.colors.onSurfaceVariant),
                  ),
                  if (tags.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        for (final tag in tags)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: Palette.violet.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              tag,
                              style: context.text.labelSmall?.copyWith(color: Palette.violet, fontWeight: FontWeight.w600),
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            Icon(PhosphorIconsRegular.pencilSimple, size: 16, color: context.colors.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}

Future<void> _linkToBillSheet(BuildContext context, WidgetRef ref, Transaction t, List<Bill> bills) async {
  final picked = await showModalBottomSheet<Bill>(
    context: context,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Text('Link payment to a bill', style: c.text.titleMedium),
          ),
          for (final b in bills)
            ListTile(
              leading: Icon(b.isSubscription ? PhosphorIconsBold.repeat : PhosphorIconsFill.bellRinging),
              title: Text(b.name),
              subtitle: Text('Due ${dayLabel(b.nextDue)}${b.amountMinor > 0 ? ' · ${money(b.amountMinor, currency: b.currency)}' : ''}'),
              onTap: () => Navigator.pop(c, b),
            ),
        ],
      ),
    ),
  );
  if (picked == null || !context.mounted) return;
  final advance = daysUntil(picked.nextDue, t.occurredAt).abs() <= 14;
  await ref.read(databaseProvider).markBillPaid(
    picked,
    transactionId: t.id,
    advance: advance,
    cycleDue: advance ? picked.nextDue : dateOnly(t.occurredAt),
  );
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Linked to ${picked.name}')));
  }
}
