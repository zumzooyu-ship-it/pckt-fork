import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/theme/icons.dart';
import '../../core/theme/palette.dart';
import '../../data/db/database.dart';
import '../../data/db/extras.dart';
import '../../data/db/extras2.dart';
import '../../providers.dart';
import '../../ui/amount_field.dart';
import '../../ui/currency_picker.dart';
import '../../ui/form_fields.dart';
import '../../ui/widgets.dart';
import '../settings/accounts_screen.dart' show allAccountsProvider;
import 'category_picker.dart' show askLearnCategoryRule;

Future<void> showEditTransactionSheet(BuildContext context, TxnView view, {bool asTransfer = false}) =>
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _EditSheet(view: view, asTransfer: asTransfer),
    );

class _EditSheet extends ConsumerStatefulWidget {
  const _EditSheet({required this.view, this.asTransfer = false});
  final TxnView view;
  final bool asTransfer;

  @override
  ConsumerState<_EditSheet> createState() => _EditSheetState();
}

class _EditSheetState extends ConsumerState<_EditSheet> {
  Transaction get _t => widget.view.txn;
  late var _currency = _t.currency;
  late final _amount = TextEditingController(text: amountInputText(_t.amountMinor, currency: _t.currency));
  late final _merchant = TextEditingController(text: _t.merchant ?? '');
  late final _note = TextEditingController(text: _t.note ?? '');

  /// 0 = expense, 1 = income, 2 = transfer.
  late var _mode = _t.isTransfer || widget.asTransfer ? 2 : (_t.direction == TxnDirection.credit ? 1 : 0);
  late var _direction = _t.direction;
  late var _at = _t.occurredAt;
  late int? _accountId = _t.accountId;
  late int? _categoryId = _initialCategory();
  int? _otherId;
  int? _pairWithId;
  Transaction? _partner;
  List<Transaction> _candidates = const [];
  var _saving = false;

  int? _initialCategory() {
    final c = widget.view.category;
    if (_t.isTransfer) return null;
    return c?.id;
  }

  @override
  void initState() {
    super.initState();
    _loadPartner();
  }

  Future<void> _loadPartner() async {
    final db = ref.read(databaseProvider);
    Transaction? partner;
    if (_t.transferPairId != null) partner = await db.txnById(_t.transferPairId!);
    final cands = partner == null ? await db.transferPairCandidates(_t) : const <Transaction>[];
    if (!mounted) return;
    setState(() {
      _partner = partner;
      _candidates = cands.where((c) => c.accountId != null && c.accountId != _t.accountId).take(4).toList();
      _otherId = partner?.accountId;
    });
  }

  @override
  void dispose() {
    _amount.dispose();
    _merchant.dispose();
    _note.dispose();
    super.dispose();
  }

  bool get _transfer => _mode == 2;

  TxnDirection get _effectiveDirection => switch (_mode) {
    0 => TxnDirection.debit,
    1 => TxnDirection.credit,
    _ => _direction,
  };

  bool get _futureTime => _at.isAfter(DateTime.now().add(const Duration(minutes: 2)));

  bool get _transferReady =>
      !_transfer || (_accountId != null && (_otherId != null || _partner != null) && _accountId != _otherId);

  Future<void> _save() async {
    final minor = parseAmountInput(_amount.text, currency: _currency);
    if (minor == null || minor <= 0 || _saving) return;
    // A conversion recorded for the old amount or currency no longer holds.
    final keepConversion = _currency == _t.currency && minor == _t.amountMinor;
    final db = ref.read(databaseProvider);
    final newMerchant = _transfer || _merchant.text.trim().isEmpty ? (_transfer ? _t.merchant : null) : _merchant.text.trim();
    final oldMerchant = _t.merchant;
    final note = _note.text.trim().isEmpty ? null : _note.text.trim();
    final direction = _effectiveDirection;
    setState(() => _saving = true);

    var renameAll = false;
    if (!_transfer && oldMerchant != null && newMerchant != null && newMerchant != oldMerchant) {
      final others = await db.countTxnsWithMerchant(oldMerchant) - 1;
      if (others > 0 && mounted) {
        final all = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: Text('Rename "$oldMerchant"?'),
            content: Text(
              '$others other transaction${others == 1 ? '' : 's'} use${others == 1 ? 's' : ''} this name. '
              'Renaming all keeps their learned category too.',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Just this one')),
              FilledButton(onPressed: () => Navigator.pop(c, true), child: Text('All ${others + 1}')),
            ],
          ),
        );
        if (all == null) {
          if (mounted) setState(() => _saving = false);
          return;
        }
        renameAll = all;
      }
    }

    // Leaving "Transfer": what should happen to the matching leg?
    var revertPair = false;
    if (_t.isTransfer && !_transfer && _partner != null && mounted) {
      final choice = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('No longer a transfer'),
          content: Text(
            'There is a matching entry "${txnTitle(_partner!)}" in your other account. '
            'Should it stop being a transfer too?',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep it as transfer')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Convert it too')),
          ],
        ),
      );
      if (choice == null) {
        if (mounted) setState(() => _saving = false);
        return;
      }
      revertPair = choice;
    }

    final categoryChanged = !_transfer && _categoryId != widget.view.category?.id && _categoryId != null;
    bool learnRule = false;
    if (categoryChanged && newMerchant != null && newMerchant.isNotEmpty && mounted) {
      final cats = ref.read(categoriesProvider).value ?? const <Category>[];
      final targetCat = cats.where((c) => c.id == _categoryId).firstOrNull;
      final choice = await askLearnCategoryRule(
        context,
        merchant: newMerchant,
        categoryName: targetCat?.name ?? 'this category',
      );
      if (choice == null) {
        if (mounted) setState(() => _saving = false);
        return;
      }
      learnRule = choice;
    }

    try {
      await db.transaction(() async {
        if (renameAll) await db.renameMerchant(oldMerchant!, newMerchant!);
        await db.updateTxn(
          _t.id,
          amountMinor: minor,
          currency: Value(_currency),
          convertedMinor: keepConversion ? const Value.absent() : const Value(null),
          convertedCurrency: keepConversion ? const Value.absent() : const Value(null),
          direction: direction,
          occurredAt: _at,
          merchant: newMerchant,
          accountId: _accountId,
          note: note,
          // A credit can't keep an expense category (and vice versa).
          categoryId: _transfer || categoryChanged
              ? const Value.absent()
              : _categoryId == null
              ? const Value(null)
              : const Value.absent(),
        );
        if (_transfer) {
          await db.convertToTransfer(_t.id, otherAccountId: _otherId, pairWithId: _pairWithId);
          await db.syncTransferPair(_t.id);
        } else {
          if (_t.isTransfer) await db.revertTransfer(_t.id, alsoPair: revertPair);
          if (categoryChanged) {
            await db.setCategory(_t.id, _categoryId, learnPattern: learnRule ? newMerchant?.toLowerCase() : null);
          }
        }
      });
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save: $e')));
      }
    }
  }

  void _setMode(int m) => setState(() {
    final wasCredit = _effectiveDirection == TxnDirection.credit;
    _mode = m;
    if (m == 2) {
      _direction = wasCredit ? TxnDirection.credit : TxnDirection.debit;
    } else {
      // Category lists differ for expense and income.
      if (_categoryId != null) {
        final cats = ref.read(categoriesProvider).value ?? const <Category>[];
        final c = cats.where((x) => x.id == _categoryId).firstOrNull;
        if (c != null && c.name != 'Transfers' && c.isIncome != (m == 1)) _categoryId = null;
        if (c != null && c.name == 'Transfers') _categoryId = null;
      }
    }
  });

  Widget _transferSection(BuildContext context, List<Account> accounts) {
    final isOut = _direction == TxnDirection.debit;
    final fromId = isOut ? _accountId : _otherId;
    final toId = isOut ? _otherId : _accountId;
    void setFrom(int? v) => setState(() => isOut ? _accountId = v : _otherId = v);
    void setTo(int? v) => setState(() => isOut ? _otherId = v : _accountId = v);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 12),
        AccountDropdown(
          accounts: accounts,
          value: fromId,
          label: 'From account',
          allowNone: false,
          onChanged: setFrom,
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: () => setState(() {
              _direction = isOut ? TxnDirection.credit : TxnDirection.debit;
            }),
            icon: const Icon(PhosphorIconsBold.arrowsDownUp, size: 16),
            label: const Text('Swap'),
          ),
        ),
        AccountDropdown(
          accounts: accounts,
          value: toId,
          label: 'To account',
          allowNone: false,
          onChanged: setTo,
        ),
        if (_accountId != null && _accountId == _otherId)
          Padding(
            padding: const EdgeInsets.only(top: 6, left: 4),
            child: Text('Pick two different accounts.', style: context.text.bodySmall?.copyWith(color: Palette.coral)),
          ),
        const SizedBox(height: 8),
        if (_partner != null)
          Text(
            'The matching entry in the other account (${txnTitle(_partner!)}) follows your changes to the amount, time and note.',
            style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
          )
        else if (_candidates.isNotEmpty) ...[
          Text('Is this the other side?', style: context.text.titleSmall),
          const SizedBox(height: 4),
          RadioGroup<int?>(
            groupValue: _pairWithId,
            onChanged: (v) => setState(() {
              _pairWithId = v;
              final c = _candidates.where((x) => x.id == v).firstOrNull;
              if (c != null) _otherId = c.accountId;
            }),
            child: Column(
              children: [
                for (final c in _candidates)
                  RadioListTile<int?>(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: c.id,
                    title: Text('${txnTitle(c)} · ${money(c.amountMinor, currency: c.currency)}'),
                    subtitle: Text(dateTimeLabel(c.occurredAt)),
                  ),
                const RadioListTile<int?>(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: null,
                  title: Text('No, add the other side for me'),
                ),
              ],
            ),
          ),
        ] else
          Text(
            'The matching entry is created in the other account automatically.',
            style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final all = ref.watch(allAccountsProvider).value ?? const <Account>[];
    final keep = {_t.accountId, _partner?.accountId};
    final accounts = all.where((a) => !a.archived || keep.contains(a.id)).toList();
    final credit = _effectiveDirection == TxnDirection.credit;
    final color = credit && !_transfer ? Palette.income : context.colors.onSurface;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(_t.isTransfer ? 'Edit transfer' : 'Edit transaction', style: context.text.titleLarge),
            const SizedBox(height: 14),
            SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 0, label: Text('Expense'), icon: Icon(PhosphorIconsBold.arrowUpRight)),
                ButtonSegment(value: 1, label: Text('Income'), icon: Icon(PhosphorIconsBold.arrowDownLeft)),
                ButtonSegment(value: 2, label: Text('Transfer'), icon: Icon(PhosphorIconsBold.arrowsClockwise)),
              ],
              selected: {_mode},
              onSelectionChanged: (s) => _setMode(s.first),
            ),
            const SizedBox(height: 8),
            AmountField(
              controller: _amount,
              color: color,
              currency: _currency,
              onCurrencyTap: _transfer
                  ? null
                  : () async {
                      final c = await showCurrencyPicker(context, selected: _currency);
                      if (c == null || c == _currency) return;
                      setState(() {
                        _currency = c;
                        _amount.clear();
                      });
                    },
            ),
            if (_transfer)
              _transferSection(context, accounts)
            else ...[
              const SizedBox(height: 12),
              TextField(
                controller: _merchant,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Merchant', prefixIcon: Icon(PhosphorIconsRegular.storefront)),
              ),
              const SizedBox(height: 12),
              AccountDropdown(
                accounts: accounts,
                value: _accountId,
                label: credit ? 'Received in' : 'Paid from',
                onChanged: (v) => setState(() => _accountId = v),
              ),
            ],
            const SizedBox(height: 12),
            DateTimeRow(value: _at, onChanged: (d) => setState(() => _at = d)),
            if (!_transfer) ...[
              const SizedBox(height: 12),
              CategoryField(
                selectedId: _categoryId,
                income: credit,
                onSelected: (c) => setState(() => _categoryId = c.id),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _note,
              minLines: 1,
              maxLines: 4,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Notes', prefixIcon: Icon(PhosphorIconsRegular.notePencil)),
            ),
            const SizedBox(height: 8),
            Text(
              'The original SMS/email stays attached as evidence.',
              style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            ListenableBuilder(
              listenable: _amount,
              builder: (_, _) => FilledButton(
                onPressed:
                    !_saving && !_futureTime && _transferReady && (parseAmountInput(_amount.text, currency: _currency) ?? 0) > 0
                    ? _save
                    : null,
                child: Text(_saving ? 'Saving…' : 'Save'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
