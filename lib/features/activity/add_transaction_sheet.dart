import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/theme/icons.dart';
import '../../core/theme/palette.dart';
import '../../data/db/database.dart';
import '../../data/db/extras.dart';
import '../../ingestion/categorizer.dart';
import '../../providers.dart';
import '../../providers_extra.dart';
import '../../ui/amount_field.dart';
import '../../ui/currency_picker.dart';
import '../../ui/form_fields.dart';
import '../../ui/widgets.dart';

Future<void> showAddTransactionSheet(BuildContext context) => showModalBottomSheet(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => const _AddSheet(),
);

const _lastAccountKey = 'add.lastAccountId';

class _AddSheet extends ConsumerStatefulWidget {
  const _AddSheet();

  @override
  ConsumerState<_AddSheet> createState() => _AddSheetState();
}

class _AddSheetState extends ConsumerState<_AddSheet> {
  final _amount = TextEditingController();
  final _merchant = TextEditingController();
  final _converted = TextEditingController();
  final _note = TextEditingController();
  var _currency = Currencies.home;
  var _direction = TxnDirection.debit;
  int? _categoryId;
  var _at = DateTime.now();
  var _transfer = false;
  int? _fromId;
  int? _toId;
  int? _accountId;
  var _categoryPicked = false;
  var _saving = false;

  @override
  void initState() {
    super.initState();
    // Start from the account used last time, if it still exists.
    _accountId = ref.read(prefsProvider).getInt(_lastAccountKey);
    // A Cash account is always there to pick when the money was cash.
    ref.read(databaseProvider).ensureCashAccount();
  }

  @override
  void dispose() {
    _amount.dispose();
    _merchant.dispose();
    _converted.dispose();
    _note.dispose();
    super.dispose();
  }

  bool get _futureTime => _at.isAfter(DateTime.now().add(const Duration(minutes: 2)));

  Future<void> _save() async {
    if (_saving) return;
    final minor = parseAmountInput(_amount.text, currency: _currency);
    if (minor == null || minor <= 0) return;
    final note = _note.text.trim().isEmpty ? null : _note.text.trim();
    setState(() => _saving = true);
    final db = ref.read(databaseProvider);
    try {
      if (_transfer) {
        if (_fromId == null || _toId == null || _fromId == _toId) {
          setState(() => _saving = false);
          return;
        }
        await db.addTransfer(fromId: _fromId!, toId: _toId!, amountMinor: minor, at: _at, note: note);
      } else {
        final converted = _currency == Currencies.home ? null : parseAmountInput(_converted.text, currency: Currencies.home);
        final accounts = ref.read(accountsProvider).value ?? const <Account>[];
        final saveAccountId = accounts.any((a) => a.id == _accountId) ? _accountId : null;
        await db.addManual(
          amountMinor: minor,
          currency: _currency,
          convertedMinor: converted != null && converted > 0 ? converted : null,
          direction: _direction,
          at: _at,
          merchant: _merchant.text.trim().isEmpty ? null : _merchant.text.trim(),
          categoryId: _categoryId,
          accountId: saveAccountId,
          note: note,
        );
        final prefs = ref.read(prefsProvider);
        if (saveAccountId != null) {
          await prefs.setInt(_lastAccountKey, saveAccountId);
        } else {
          await prefs.remove(_lastAccountKey);
        }
      }
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save: $e')));
      }
    }
  }

  List<Widget> _transferFields(BuildContext context, List<Account> accounts) {
    if (accounts.length < 2) {
      return [
        const SizedBox(height: 12),
        AppCard(
          color: Palette.amber.withValues(alpha: 0.12),
          padding: const EdgeInsets.all(14),
          child: const Text(
            'A transfer needs two accounts. Add the other one in Settings → Accounts '
            '(bank accounts also appear on their own once a bank SMS is read).',
          ),
        ),
      ];
    }
    return [
      const SizedBox(height: 12),
      AccountDropdown(
        accounts: accounts,
        value: _fromId,
        label: 'From account',
        allowNone: false,
        onChanged: (v) => setState(() => _fromId = v),
      ),
      const SizedBox(height: 12),
      AccountDropdown(
        accounts: accounts,
        value: _toId,
        label: 'To account',
        allowNone: false,
        onChanged: (v) => setState(() => _toId = v),
      ),
      if (_fromId != null && _fromId == _toId)
        Padding(
          padding: const EdgeInsets.only(top: 6, left: 4),
          child: Text('Pick two different accounts.', style: context.text.bodySmall?.copyWith(color: Palette.coral)),
        ),
    ];
  }

  void _suggestCategory(String merchantText) {
    if (_transfer || _categoryPicked) return;
    final cats = ref.read(categoriesProvider).value ?? const <Category>[];
    final rules = ref.read(merchantRulesProvider).value ?? const <MerchantRule>[];
    final suggested = Categorizer(cats, rules).suggest(merchantText, income: _direction == TxnDirection.credit);
    if (suggested != _categoryId) setState(() => _categoryId = suggested);
  }

  @override
  Widget build(BuildContext context) {
    final accounts = ref.watch(accountsProvider).value ?? const <Account>[];
    final safeAccountId = accounts.any((a) => a.id == _accountId) ? _accountId : null;
    final color = _direction == TxnDirection.credit ? Palette.income : context.colors.onSurface;
    final credit = _direction == TxnDirection.credit;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 0, label: Text('Expense'), icon: Icon(PhosphorIconsBold.arrowUpRight)),
                ButtonSegment(value: 1, label: Text('Income'), icon: Icon(PhosphorIconsBold.arrowDownLeft)),
                ButtonSegment(value: 2, label: Text('Transfer'), icon: Icon(PhosphorIconsBold.arrowsClockwise)),
              ],
              selected: {_transfer ? 2 : (credit ? 1 : 0)},
              onSelectionChanged: (s) => setState(() {
                _transfer = s.first == 2;
                if (!_transfer) _direction = s.first == 1 ? TxnDirection.credit : TxnDirection.debit;
                if (_transfer && _currency != Currencies.home) {
                  _currency = Currencies.home;
                  _amount.clear();
                  _converted.clear();
                }
                _categoryId = null;
                _categoryPicked = false;
                if (!_transfer) {
                  final cats = ref.read(categoriesProvider).value ?? const <Category>[];
                  final rules = ref.read(merchantRulesProvider).value ?? const <MerchantRule>[];
                  _categoryId = Categorizer(cats, rules).suggest(_merchant.text, income: _direction == TxnDirection.credit);
                }
              }),
            ),
            const SizedBox(height: 20),
            AmountField(
              controller: _amount,
              autofocus: true,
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
                        _converted.clear();
                      });
                    },
            ),
            if (_currency != Currencies.home) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _converted,
                keyboardType: TextInputType.numberWithOptions(decimal: currencyDigits(Currencies.home) > 0),
                inputFormatters: [AmountInputFormatter(currency: Currencies.home)],
                decoration: InputDecoration(
                  labelText: 'In ${Currencies.home} (optional)',
                  helperText: 'Without it, this stays out of your totals until you add it.',
                  prefixText: '${currencySymbol(Currencies.home)} ',
                ),
              ),
            ],
            if (_transfer)
              ..._transferFields(context, accounts)
            else ...[
              const SizedBox(height: 12),
              TextField(
                controller: _merchant,
                textCapitalization: TextCapitalization.words,
                onChanged: _suggestCategory,
                decoration: InputDecoration(
                  hintText: credit ? 'From whom?' : 'Where did you spend?',
                  prefixIcon: const Icon(PhosphorIconsRegular.storefront),
                ),
              ),
              const SizedBox(height: 12),
              if (accounts.isEmpty)
                Text(
                  'No accounts yet. Add one in Settings → Accounts to say where this ${credit ? 'came in' : 'was paid from'}.',
                  style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
                )
              else
                AccountDropdown(
                  accounts: accounts,
                  value: safeAccountId,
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
                onSelected: (c) => setState(() {
                  _categoryId = c.id;
                  _categoryPicked = true;
                }),
                onCleared: () => setState(() {
                  _categoryId = null;
                  _categoryPicked = false;
                }),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _note,
              minLines: 1,
              maxLines: 4,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                hintText: 'Notes (optional)',
                prefixIcon: Icon(PhosphorIconsRegular.notePencil),
              ),
            ),
            const SizedBox(height: 20),
            ListenableBuilder(
              listenable: _amount,
              builder: (_, _) => FilledButton(
                onPressed:
                    !_saving &&
                        !_futureTime &&
                        (parseAmountInput(_amount.text, currency: _currency) ?? 0) > 0 &&
                        (!_transfer || (_fromId != null && _toId != null && _fromId != _toId))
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
