import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/theme/icons.dart';
import '../../core/theme/palette.dart';
import '../../data/db/database.dart';
import '../../data/db/extras.dart';
import '../../providers.dart';
import '../../providers_extra.dart';
import '../../ui/amount_field.dart';
import '../../ui/currency_picker.dart';
import '../../ui/form_fields.dart';
import '../../ui/widgets.dart';
import 'bill_detail_screen.dart';
import 'bill_detection.dart';
import 'bill_schedule.dart';
import 'mark_paid_sheet.dart';

/// Bills & subscriptions the user added by hand, with reminders.
class BillsScreen extends ConsumerWidget {
  const BillsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(homeCurrencyProvider);
    final bills = ref.watch(billsProvider).value ?? const <Bill>[];
    final suggestions = ref.watch(billSuggestionsProvider);
    final today = dateOnly(DateTime.now());
    final active = bills.where((b) => b.active).toList();
    final paused = bills.where((b) => !b.active).toList();
    final overdue = active.where((b) => daysUntil(b.nextDue, today) < 0).toList();
    final soon = active.where((b) => daysUntil(b.nextDue, today) >= 0 && daysUntil(b.nextDue, today) <= 7).toList();
    final later = active.where((b) => daysUntil(b.nextDue, today) > 7).toList();
    var next30 = 0;
    for (final b in active.where((b) => b.currency == Currencies.home && b.amountMinor > 0)) {
      var d = dateOnly(b.nextDue);
      if (daysUntil(d, today) < 0) continue;
      var guard = 0;
      while (daysUntil(d, today) <= 30 && guard++ < 10) {
        next30 += b.amountMinor;
        if (b.frequency == 'once') break;
        d = advanceDue(d, b.frequency);
      }
    }
    final overdueTotal = overdue
        .where((b) => b.currency == Currencies.home)
        .fold<int>(0, (s, b) => s + b.amountMinor);
    final monthly = active
        .where((b) => b.currency == Currencies.home)
        .fold<double>(0, (s, b) => s + b.amountMinor * timesPerMonth(b.frequency));

    Widget group(String title, List<Bill> list) => list.isEmpty
        ? const SizedBox.shrink()
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SectionHeader(title),
              for (final b in list)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _BillTile(bill: b, today: today),
                ),
              const SizedBox(height: 8),
            ],
          );

    return Scaffold(
      appBar: AppBar(title: const Text('Bills & subscriptions')),
      // The empty state has its own button; the FAB only appears once there are bills.
      floatingActionButton: bills.isEmpty && suggestions.isEmpty
          ? null
          : FloatingActionButton.extended(
              onPressed: () => showBillEditor(context),
              icon: const Icon(PhosphorIconsBold.plus),
              label: const Text('Add bill / subscription'),
            ),
      body: bills.isEmpty && suggestions.isEmpty
          ? EmptyState(
              icon: PhosphorIconsFill.bellRinging,
              title: 'No bills yet',
              message:
                  'Add rent, electricity, a Netflix plan, an insurance premium… and Pckt reminds you before they '
                  'are due — weekly, monthly or yearly.',
              action: FilledButton.icon(
                onPressed: () => showBillEditor(context),
                icon: const Icon(PhosphorIconsBold.plus),
                label: const Text('Add bill / subscription'),
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
              children: [
                AppCard(
                  padding: const EdgeInsets.all(18),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Next 30 days', style: context.text.labelMedium),
                            const SizedBox(height: 4),
                            Text(money(next30), style: context.text.headlineSmall),
                            if (overdueTotal > 0)
                              Text(
                                '${money(overdueTotal)} overdue',
                                style: context.text.labelSmall?.copyWith(color: Palette.coral, fontWeight: FontWeight.w600),
                              ),
                          ],
                        ),
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text('≈ per month', style: context.text.labelMedium),
                          const SizedBox(height: 4),
                          Text(money(monthly.round()), style: context.text.titleMedium),
                        ],
                      ),
                    ],
                  ),
                ),
                if (suggestions.isNotEmpty) ...[
                  const SectionHeader('Found in your messages'),
                  for (final s in suggestions) Padding(padding: const EdgeInsets.only(bottom: 8), child: BillSuggestionTile(suggestion: s)),
                ],
                const SizedBox(height: 8),
                group('Overdue', overdue),
                group('This week', soon),
                group('Later', later),
                group('Paused', paused),
              ],
            ),
    );
  }
}

class _BillTile extends ConsumerWidget {
  const _BillTile({required this.bill, required this.today});
  final Bill bill;
  final DateTime today;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final b = bill;
    final db = ref.read(databaseProvider);
    final days = daysUntil(b.nextDue, today);
    final color = !b.active
        ? context.colors.onSurfaceVariant
        : days < 0
        ? Palette.coral
        : days <= 3
        ? Palette.amber
        : Palette.mint;

    return AppCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => BillDetailScreen(billId: b.id))),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: color.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(14)),
            child: Icon(b.isSubscription ? PhosphorIconsFill.repeat : PhosphorIconsFill.receipt, color: color),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(b.name, style: context.text.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 2),
                Text(
                  b.active ? '${dueLabel(b.nextDue, today)} · ${dayLabel(b.nextDue)}' : 'Paused',
                  style: context.text.bodySmall?.copyWith(color: days < 0 && b.active ? Palette.coral : context.colors.onSurfaceVariant),
                ),
                Text(
                  [frequencyLabel(b.frequency), if (b.remindDaysBefore > 0) 'remind ${b.remindDaysBefore}d before'].join(' · '),
                  style: context.text.labelSmall?.copyWith(color: context.colors.onSurfaceVariant),
                ),
              ],
            ),
          ),
          if (b.amountMinor > 0)
            Text(money(b.amountMinor, currency: b.currency), style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          PopupMenuButton<String>(
            onSelected: (v) async {
              switch (v) {
                case 'paid':
                  await showMarkPaidSheet(context, b);
                case 'history':
                  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => BillDetailScreen(billId: b.id)));
                case 'edit':
                  await showBillEditor(context, bill: b);
                case 'skip':
                  await db.skipBill(b);
                case 'toggle':
                  await db.setBillActive(b.id, !b.active);
                case 'delete':
                  if (await confirmDeleteBill(context, b)) await db.deleteBill(b.id);
              }
            },
            itemBuilder: (_) => [
              if (b.active) const PopupMenuItem(value: 'paid', child: Text('Mark as paid')),
              const PopupMenuItem(value: 'history', child: Text('Payment history')),
              const PopupMenuItem(value: 'edit', child: Text('Edit')),
              if (b.active && b.frequency != 'once') const PopupMenuItem(value: 'skip', child: Text('Skip this cycle')),
              PopupMenuItem(value: 'toggle', child: Text(b.active ? 'Pause reminders' : 'Resume')),
              const PopupMenuItem(value: 'delete', child: Text('Delete')),
            ],
          ),
        ],
      ),
    );
  }
}

/// "Delete this bill and its payment history?"
Future<bool> confirmDeleteBill(BuildContext context, Bill b) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Delete ${b.name}?'),
        content: const Text('Its reminders and payment history are removed. Your transactions are not touched.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    ) ==
    true;

/// A bill the app spotted in the transactions: one tap adds it (with the
/// payments already made as its history), or dismiss it.
class BillSuggestionTile extends ConsumerWidget {
  const BillSuggestionTile({super.key, required this.suggestion, this.compact = false});
  final BillSuggestion suggestion;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = suggestion;
    return AppCard(
      color: Palette.violet.withValues(alpha: 0.10),
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      child: Row(
        children: [
          Icon(s.isSubscription ? PhosphorIconsFill.repeat : PhosphorIconsFill.sparkle, color: Palette.violet),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(s.name, style: context.text.titleSmall, maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(
                  '${frequencyLabel(s.frequency)} · about ${money(s.typicalMinor)} · ${s.payments.length} payments seen',
                  style: context.text.labelSmall?.copyWith(color: context.colors.onSurfaceVariant),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: () async {
              await ref.read(databaseProvider).addDetectedBill(
                name: s.name,
                frequency: s.frequency,
                amountMinor: s.typicalMinor,
                currency: s.currency ?? Currencies.home,
                isSubscription: s.isSubscription,
                nextDue: s.nextDue,
                categoryId: s.categoryId,
                accountId: s.accountId,
                payments: s.payments,
              );
              if (ref.read(billRemindersEnabledProvider)) {
                await ref.read(billNotificationsProvider).requestPermission();
              }
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${s.name} added · next due ${dayLabel(s.nextDue)}')));
              }
            },
            child: const Text('Add'),
          ),
          IconButton(
            tooltip: 'Not a bill',
            visualDensity: VisualDensity.compact,
            onPressed: () => ref.read(dismissedBillSuggestionsProvider.notifier).dismiss(s.key),
            icon: const Icon(Icons.close, size: 16),
          ),
        ],
      ),
    );
  }
}

Future<void> showBillEditor(BuildContext context, {Bill? bill, String? name, int? amountMinor, bool subscription = false}) =>
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _BillEditor(bill: bill, presetName: name, presetAmount: amountMinor, presetSubscription: subscription),
    );

class _BillEditor extends ConsumerStatefulWidget {
  const _BillEditor({this.bill, this.presetName, this.presetAmount, this.presetSubscription = false});
  final Bill? bill;
  final String? presetName;
  final int? presetAmount;
  final bool presetSubscription;

  @override
  ConsumerState<_BillEditor> createState() => _BillEditorState();
}

class _BillEditorState extends ConsumerState<_BillEditor> {
  late final _name = TextEditingController(text: widget.bill?.name ?? widget.presetName ?? '');
  late var _currency = widget.bill?.currency ?? Currencies.home;
  late final _amount = TextEditingController(
    text: (widget.bill?.amountMinor ?? widget.presetAmount ?? 0) > 0
        ? amountInputText(widget.bill?.amountMinor ?? widget.presetAmount!, currency: _currency)
        : '',
  );
  late var _subscription = widget.bill?.isSubscription ?? widget.presetSubscription;
  late var _frequency = widget.bill?.frequency ?? 'monthly';
  late var _due = widget.bill?.nextDue ?? DateTime.now().add(const Duration(days: 7));
  late var _remind = widget.bill?.remindDaysBefore ?? 1;
  late int? _categoryId = widget.bill?.categoryId;
  late int? _accountId = widget.bill?.accountId;
  late var _active = widget.bill?.active ?? true;
  late final _note = TextEditingController(text: widget.bill?.note ?? '');
  late DateTime? _started = widget.bill?.startedOn;

  @override
  void dispose() {
    _name.dispose();
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    final minor = parseAmountInput(_amount.text, currency: _currency) ?? 0;
    final ctrl = ref.read(databaseProvider);
    await ctrl.saveBill(
      BillsCompanion(
        id: widget.bill == null ? const Value.absent() : Value(widget.bill!.id),
        name: Value(name),
        amountMinor: Value(minor),
        currency: Value(_currency),
        frequency: Value(_frequency),
        nextDue: Value(dateOnly(_due)),
        remindDaysBefore: Value(_remind),
        isSubscription: Value(_subscription),
        categoryId: Value(_categoryId),
        accountId: Value(_accountId),
        note: Value(_note.text.trim().isEmpty ? null : _note.text.trim()),
        startedOn: Value(_started == null ? null : dateOnly(_started!)),
        active: Value(_active),
      ),
    );
    // Reminders need the notification permission (Android 13+).
    if (_active && ref.read(billRemindersEnabledProvider)) {
      await ref.read(billNotificationsProvider).requestPermission();
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final billHour = ref.watch(billReminderHourProvider);
    final reminderTimeText = TimeOfDay(hour: billHour, minute: 0).format(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(widget.bill == null ? 'Add bill / subscription' : 'Edit ${widget.bill!.name}', style: context.text.titleLarge),
            ),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('Bill'), icon: Icon(PhosphorIconsBold.receipt)),
                ButtonSegment(value: true, label: Text('Subscription'), icon: Icon(PhosphorIconsBold.repeat)),
              ],
              selected: {_subscription},
              onSelectionChanged: (s) => setState(() => _subscription = s.first),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _name,
              autofocus: widget.bill == null && widget.presetName == null,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(
                hintText: _subscription ? 'Netflix, Spotify, gym…' : 'Rent, electricity, credit card…',
                prefixIcon: const Icon(PhosphorIconsRegular.tag),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _amount,
              keyboardType: TextInputType.numberWithOptions(decimal: currencyDigits(_currency) > 0),
              inputFormatters: [AmountInputFormatter(currency: _currency)],
              decoration: InputDecoration(
                labelText: 'Amount (optional · just for reference)',
                helperText: 'The real amount you pay each time can differ.',
                prefixIcon: Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: TextButton(
                    onPressed: () async {
                      final c = await showCurrencyPicker(context, selected: _currency);
                      if (c == null || c == _currency) return;
                      setState(() {
                        _currency = c;
                        _amount.clear();
                      });
                    },
                    child: Text(
                      currencySymbol(_currency),
                      style: context.text.titleMedium?.copyWith(color: context.colors.primary),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text('Repeats', style: context.text.titleSmall),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final f in billFrequencies)
                  ChoiceChip(
                    label: Text(frequencyLabel(f)),
                    selected: _frequency == f,
                    onSelected: (_) => setState(() => _frequency = f),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              leading: const Icon(PhosphorIconsRegular.calendarBlank),
              title: Text(_frequency == 'once' ? 'Due on ${dayLabel(_due)}' : 'Next due ${dayLabel(_due)}'),
              onTap: () async {
                final firstDue = DateTime.now().subtract(const Duration(days: 365 * 2));
                final lastDue = DateTime.now().add(const Duration(days: 365 * 10));
                final initDue = _due.isBefore(firstDue) ? firstDue : (_due.isAfter(lastDue) ? lastDue : _due);
                final d = await showDatePicker(
                  context: context,
                  initialDate: initDue,
                  firstDate: firstDue,
                  lastDate: lastDue,
                );
                if (d != null) setState(() => _due = d);
              },
            ),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              leading: const Icon(PhosphorIconsRegular.clockCounterClockwise),
              title: Text(_started == null ? 'Started on (optional)' : 'Started ${dayLabel(_started!)}'),
              subtitle: const Text('Your payment history is tracked from this date'),
              trailing: _started == null ? null : IconButton(onPressed: () => setState(() => _started = null), icon: const Icon(Icons.close, size: 16)),
              onTap: () async {
                final now = DateTime.now();
                final firstStart = DateTime(2015);
                final raw = _started ?? now;
                final initStart = raw.isBefore(firstStart) ? firstStart : (raw.isAfter(now) ? now : raw);
                final d = await showDatePicker(
                  context: context,
                  initialDate: initStart,
                  firstDate: firstStart,
                  lastDate: now,
                );
                if (d != null) setState(() => _started = d);
              },
            ),
            Text('Remind me', style: context.text.titleSmall),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final d in const [0, 1, 2, 3, 7])
                  ChoiceChip(
                    label: Text(d == 0 ? 'On the day' : d == 1 ? '1 day before' : '$d days before'),
                    selected: _remind == d,
                    onSelected: (_) => setState(() => _remind = d),
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(top: 6, left: 2),
              child: Text(
                'You also get a reminder on the due date, around $reminderTimeText.',
                style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
              ),
            ),
            if (widget.bill != null) ...[
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                title: const Text('Active reminders'),
                subtitle: const Text('Paused bills keep history without notifications'),
                value: _active,
                onChanged: (v) => setState(() => _active = v),
              ),
            ],
            if ((ref.watch(accountsProvider).value ?? const <Account>[]).isNotEmpty) ...[
              const SizedBox(height: 12),
              AccountDropdown(
                accounts: ref.watch(accountsProvider).value ?? const <Account>[],
                value: _accountId,
                label: 'Paid from account (optional)',
                onChanged: (v) => setState(() => _accountId = v),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _note,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Notes (optional)',
                prefixIcon: Icon(PhosphorIconsRegular.notePencil),
              ),
            ),
            const SizedBox(height: 12),
            CategoryField(
              selectedId: _categoryId,
              income: false,
              placeholder: 'Category (optional)',
              onSelected: (c) => setState(() => _categoryId = c.id),
              onCleared: () => setState(() => _categoryId = null),
            ),
            const SizedBox(height: 20),
            ListenableBuilder(
              listenable: _name,
              builder: (_, _) => FilledButton(
                onPressed: _name.text.trim().isEmpty ? null : _save,
                child: Text(widget.bill == null ? 'Save & remind me' : 'Save changes'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
