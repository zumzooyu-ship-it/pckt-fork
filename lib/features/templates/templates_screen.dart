import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/theme/icons.dart';
import '../../core/theme/palette.dart';
import '../../data/db/database.dart';
import '../../data/db/extras.dart';
import '../../ingestion/parser/text_utils.dart';
import '../../ingestion/templates/template_engine.dart';
import '../../ingestion/templates/template_io.dart';
import '../settings/data_section.dart' show deliverFile, fileStamp;
import 'regex_rule_screen.dart';
import '../../providers.dart';
import '../../providers_extra.dart';
import '../../ui/widgets.dart';

/// Messages the built-in parser skipped that might still be transactions.
final missedMessagesProvider = StreamProvider<List<RawMessage>>((ref) {
  return ref.watch(databaseProvider).watchRawMessages(SourceKind.sms, {ParseStatus.ignored, ParseStatus.pendingLlm}).map((
    list,
  ) {
    const looksLikeTxn = {
      'No amount',
      'Not a transaction',
      'Could not read amount',
      'Could not tell debit from credit',
      'Balance alert',
      'Statement / bill',
      'Promotional',
    };
    return [
      for (final m in list)
        if ((m.parseStatus == ParseStatus.pendingLlm || looksLikeTxn.contains(m.ignoreReason)) &&
            RegExp(r'\d').hasMatch(m.body) &&
            !RegExp(r'\botp\b', caseSensitive: false).hasMatch(m.body))
          m,
    ].take(25).toList();
  });
});

/// Opens the "Teach Pckt" editor for [message] (or a blank paste screen).
Future<void> openTemplateEditor(BuildContext context, {RawMessage? message, ParserTemplate? existing}) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => (existing != null && (TemplateSpec.decode(existing.specJson)?.isRegex ?? false))
            ? RegexRuleScreen(existing: existing)
            : TemplateEditorScreen(
                sender: existing?.sampleSender ?? message?.sender,
                body: existing?.sampleBody ?? message?.body,
                existing: existing,
                sourceMessage: message,
              ),
      ),
    );

class TemplatesScreen extends ConsumerWidget {
  const TemplatesScreen({super.key});

  Future<void> _menu(BuildContext context, WidgetRef ref, String action, List<ParserTemplate> templates) async {
    final messenger = ScaffoldMessenger.of(context);
    switch (action) {
      case 'regex':
        await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const RegexRuleScreen()));
      case 'export':
        await deliverFile(
          context,
          'pckt-message-rules-${fileStamp()}.json',
          utf8.encode(TemplateIo.exportJson(templates)),
          'application/json',
        );
      case 'file':
        final picked = await FilePicker.pickFile(dialogTitle: 'Choose a rules file (JSON)');
        if (picked == null) return;
        final bytes = await picked.readAsBytes();
        if (!context.mounted) return;
        await _import(context, ref, utf8.decode(bytes, allowMalformed: true), messenger);
      case 'paste':
        final ctrl = TextEditingController();
        final text = await showDialog<String>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('Paste rules'),
            content: TextField(
              controller: ctrl,
              minLines: 5,
              maxLines: 10,
              autocorrect: false,
              decoration: const InputDecoration(hintText: 'Paste the JSON of the rules here'),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(c, ctrl.text), child: const Text('Import')),
            ],
          ),
        );
        ctrl.dispose();
        if (text == null || text.trim().isEmpty || !context.mounted) return;
        await _import(context, ref, text, messenger);
    }
  }

  Future<void> _import(BuildContext context, WidgetRef ref, String text, ScaffoldMessengerState messenger) async {
    try {
      final db = ref.read(databaseProvider);
      final result = TemplateIo.parse(text, home: Currencies.home);
      final existing = await db.watchTemplates().first;
      var added = 0, duplicates = 0;
      for (final c in result.templates) {
        final dup = existing.any((e) => e.specJson == c.specJson.value && e.senderPattern == c.senderPattern.value);
        if (dup) {
          duplicates++;
          continue;
        }
        await db.saveTemplate(c);
        added++;
      }
      // Newly imported rules also read messages that were skipped earlier.
      final read = added > 0 ? await ref.read(ingestionProvider).applyTemplatesToStored() : 0;
      messenger.showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 7),
          content: Text(
            'Imported $added rule${added == 1 ? '' : 's'}'
            '${duplicates > 0 ? ' · $duplicates already there' : ''}'
            '${result.skipped.isNotEmpty ? ' · ${result.skipped.length} skipped (${result.skipped.first})' : ''}'
            '${read > 0 ? ' · $read earlier message${read == 1 ? '' : 's'} added' : ''}',
          ),
        ),
      );
    } on TemplateFormatException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final templates = ref.watch(templatesProvider).value ?? const <ParserTemplate>[];
    final missed = ref.watch(missedMessagesProvider).value ?? const <RawMessage>[];
    final db = ref.read(databaseProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Message templates'),
        actions: [
          PopupMenuButton<String>(
            tooltip: 'Import / export',
            onSelected: (v) => _menu(context, ref, v, templates),
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'file', child: Text('Import rules from file…')),
              const PopupMenuItem(value: 'paste', child: Text('Import rules from pasted text…')),
              PopupMenuItem(value: 'export', enabled: templates.isNotEmpty, child: const Text('Export all rules…')),
              const PopupMenuItem(value: 'regex', child: Text('New regex rule…')),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => openTemplateEditor(context),
        icon: const Icon(PhosphorIconsBold.plus),
        label: const Text('Paste a message'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 12),
            child: Text(
              'Did Pckt miss a bank message or get Debit / Credit (Dr / Cr) wrong? Pick it below (or paste it), '
              'tap the amount, Debit/Credit word and other fields, and Pckt will read every message like it.',
              style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
            ),
          ),
          if (missed.isNotEmpty) ...[
            const SectionHeader('Possibly missed'),
            for (final m in missed.take(8))
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: AppCard(
                  padding: const EdgeInsets.all(14),
                  onTap: () => openTemplateEditor(context, message: m),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(m.sender, style: context.text.labelLarge),
                            const SizedBox(height: 4),
                            Text(
                              m.body,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: context.text.bodySmall?.copyWith(height: 1.4),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      InfoPill(icon: PhosphorIconsBold.magicWand, label: 'Teach', color: context.colors.primary),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 12),
          ],
          SectionHeader('Your templates (${templates.length})'),
          if (templates.isEmpty)
            const EmptyState(
              icon: PhosphorIconsFill.magicWand,
              title: 'No templates yet',
              message: 'Teach Pckt a message format once and it reads all similar messages from then on.',
            ),
          for (final t in templates)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Dismissible(
                key: ValueKey('tpl-${t.id}'),
                direction: DismissDirection.endToStart,
                background: Container(
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.only(right: 20),
                  decoration: BoxDecoration(color: Palette.coral, borderRadius: BorderRadius.circular(20)),
                  child: const Icon(PhosphorIconsBold.trash, color: Colors.white),
                ),
                confirmDismiss: (_) async =>
                    await showDialog<bool>(
                      context: context,
                      builder: (c) => AlertDialog(
                        title: Text('Delete "${t.name}"?'),
                        content: const Text('Transactions already created from it are kept.'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
                        ],
                      ),
                    ) ??
                    false,
                onDismissed: (_) => db.deleteTemplate(t.id),
                child: Builder(
                  builder: (context) {
                    final decoded = TemplateSpec.decode(t.specJson);
                    return AppCard(
                      padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
                      onTap: () => openTemplateEditor(context, existing: t),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(t.name, style: context.text.titleSmall),
                                const SizedBox(height: 4),
                                Text(
                                  t.sampleBody,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  children: [
                                    InfoPill(icon: PhosphorIconsBold.chatText, label: t.senderPattern ?? 'Any sender'),
                                    if (decoded?.directionToken != null)
                                      InfoPill(
                                        icon: PhosphorIconsBold.arrowsLeftRight,
                                        label:
                                            '"${decoded!.directionToken}" = ${decoded.direction == TxnDirection.credit ? 'Credited' : 'Debited'}',
                                        color: decoded.direction == TxnDirection.credit ? Palette.mint : Palette.coral,
                                      ),
                                    if (decoded?.isRegex ?? false)
                                      const InfoPill(icon: PhosphorIconsBold.magicWand, label: 'Regex rule'),
                                    InfoPill(
                                      icon: PhosphorIconsBold.checkCircle,
                                      label: '${t.hits} read',
                                      color: t.hits > 0 ? Palette.mint : null,
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          Switch(value: t.enabled, onChanged: (v) => db.setTemplateEnabled(t.id, v)),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }
}

enum _Field { amount, direction, merchant, account, reference, balance }

extension on _Field {
  String get label => switch (this) {
    _Field.amount => 'Amount',
    _Field.direction => 'Debit / Credit',
    _Field.merchant => 'Shop / person',
    _Field.account => 'Account digits',
    _Field.reference => 'Reference no.',
    _Field.balance => 'Acc Bal',
  };
  Color get color => switch (this) {
    _Field.amount => Palette.mint,
    _Field.direction => const Color(0xFFF472B6),
    _Field.merchant => Palette.violet,
    _Field.account => Palette.amber,
    _Field.reference => Palette.coral,
    _Field.balance => Palette.sky,
  };
  bool get multiWord => this == _Field.merchant;
}

/// The "Teach Pckt" editor: shows one message as tappable words; the user
/// picks which word is the amount, the Debit/Credit indicator (Dr/Cr/debited/credited),
/// the shop, the account, the reference, and the closing balance.
class TemplateEditorScreen extends ConsumerStatefulWidget {
  const TemplateEditorScreen({super.key, this.sender, this.body, this.existing, this.sourceMessage});

  final String? sender;
  final String? body;
  final ParserTemplate? existing;
  final RawMessage? sourceMessage;

  @override
  ConsumerState<TemplateEditorScreen> createState() => _TemplateEditorState();
}

class _TemplateEditorState extends ConsumerState<TemplateEditorScreen> {
  late final _bodyCtrl = TextEditingController(text: widget.body ?? '');
  late final _senderCtrl = TextEditingController(text: widget.sender ?? '');
  late final _nameCtrl = TextEditingController(text: widget.existing?.name ?? '');
  late final _debitWordsCtrl = TextEditingController(text: defaultDebitTokens.join(', '));
  late final _creditWordsCtrl = TextEditingController(text: defaultCreditTokens.join(', '));
  var _direction = TxnDirection.debit;
  var _dynamicDirection = true;
  var _showCustomWords = false;
  var _transfer = false;
  var _limitSender = true;
  var _active = _Field.amount;
  final _sel = <_Field, (int, int)>{};
  var _saving = false;

  String get _body => normalizeSpace(_bodyCtrl.text);
  List<BodyToken> get _tokens => tokenizeBody(_body);

  @override
  void initState() {
    super.initState();
    final ex = widget.existing;
    if (ex != null) {
      final spec = TemplateSpec.decode(ex.specJson);
      if (spec != null) {
        _direction = spec.direction;
        _dynamicDirection = spec.dynamicDirection;
        _transfer = spec.transfer;
        _debitWordsCtrl.text = spec.debitTokens.join(', ');
        _creditWordsCtrl.text = spec.creditTokens.join(', ');
      }
      _limitSender = ex.senderPattern != null;
      _suggest(keepDirection: true);
      _restoreSelections(ex);
    } else if (widget.body != null) {
      _suggest();
    }
  }

  @override
  void dispose() {
    _bodyCtrl.dispose();
    _senderCtrl.dispose();
    _nameCtrl.dispose();
    _debitWordsCtrl.dispose();
    _creditWordsCtrl.dispose();
    super.dispose();
  }

  (int, int)? _tokenRange(Sel? s) {
    if (s == null) return null;
    final t = _tokens;
    final hit = [for (var i = 0; i < t.length; i++) if (t[i].start < s.end && t[i].end > s.start) i];
    return hit.isEmpty ? null : (hit.first, hit.last);
  }

  void _suggest({bool keepDirection = false}) {
    final s = TemplateEngine.suggest(_body);
    _sel.clear();
    for (final (f, sel) in [
      (_Field.amount, s.amount),
      (_Field.direction, s.directionSel),
      (_Field.account, s.account),
      (_Field.reference, s.reference),
      (_Field.balance, s.balance),
    ]) {
      final r = _tokenRange(sel);
      if (r != null) _sel[f] = r;
    }
    if (!keepDirection) _direction = s.direction;
    final ex = widget.existing;
    if (ex != null) _active = _Field.merchant;
  }

  /// Shows what the saved template reads from its own sample, instead of the
  /// automatic guesses.
  void _restoreSelections(ParserTemplate ex) {
    final loc = TemplateEngine.locate(ex.specJson, _body);
    final found = <_Field, Sel?>{
      _Field.amount: loc.amount,
      _Field.direction: loc.direction,
      _Field.merchant: loc.merchant,
      _Field.account: loc.account,
      _Field.reference: loc.reference,
      _Field.balance: loc.balance,
    };
    if (found.values.every((v) => v == null)) return;
    _sel.clear();
    for (final e in found.entries) {
      final r = _tokenRange(e.value);
      if (r != null) _sel[e.key] = r;
    }
  }

  Sel? _selOf(_Field f) {
    final r = _sel[f];
    if (r == null) return null;
    final t = _tokens;
    if (r.$2 >= t.length) return null;
    return Sel(t[r.$1].start, t[r.$2].end);
  }

  void _tap(int i) {
    setState(() {
      for (final e in _sel.entries.toList()) {
        if (e.key != _active && i >= e.value.$1 && i <= e.value.$2) _sel.remove(e.key);
      }
      final cur = _sel[_active];
      if (!_active.multiWord || cur == null) {
        if (cur != null && cur.$1 == i && cur.$2 == i && _active != _Field.amount) {
          _sel.remove(_active);
        } else {
          _sel[_active] = (i, i);
          if (_active == _Field.direction) {
            final word = _tokens[i].text.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
            if (const {'cr', 'credited', 'credit', 'received', 'deposited', 'refund', 'refunded', 'in'}.contains(word)) {
              _direction = TxnDirection.credit;
            } else if (const {'dr', 'debited', 'debit', 'spent', 'paid', 'withdrawn', 'deducted', 'sent', 'out'}.contains(word)) {
              _direction = TxnDirection.debit;
            }
          }
        }
      } else if (i >= cur.$1 && i <= cur.$2) {
        _sel.remove(_active);
      } else {
        _sel[_active] = (i < cur.$1 ? i : cur.$1, i > cur.$2 ? i : cur.$2);
      }
    });
  }

  List<String> _parseWordList(String raw, List<String> fallback) {
    final list = [
      for (final p in raw.split(RegExp(r'[,;\n]+')))
        if (p.trim().isNotEmpty) p.trim().toLowerCase(),
    ];
    return list.isEmpty ? fallback : list;
  }

  TemplateSpec? _spec() {
    final amount = _selOf(_Field.amount);
    if (amount == null) return null;
    return TemplateEngine.build(
      _body,
      direction: _direction,
      amount: amount,
      directionSel: _selOf(_Field.direction),
      dynamicDirection: _dynamicDirection,
      debitTokens: _parseWordList(_debitWordsCtrl.text, defaultDebitTokens),
      creditTokens: _parseWordList(_creditWordsCtrl.text, defaultCreditTokens),
      merchant: _selOf(_Field.merchant),
      account: _selOf(_Field.account),
      reference: _selOf(_Field.reference),
      balance: _selOf(_Field.balance),
      transfer: _transfer,
    );
  }

  Future<void> _paste() async {
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    if (d?.text == null) return;
    setState(() {
      _bodyCtrl.text = d!.text!;
      _suggest();
    });
  }

  Future<void> _save() async {
    final spec = _spec();
    if (spec == null || _saving) return;
    setState(() => _saving = true);
    final db = ref.read(databaseProvider);
    final sender = _senderCtrl.text.trim();
    final header = sender.isEmpty ? null : TemplateEngine.headerOf(sender);
    final name = _nameCtrl.text.trim().isEmpty
        ? '${header ?? 'Custom'} ${_transfer ? 'transfer' : spec.directionField != null && _dynamicDirection ? 'debit/credit' : _direction == TxnDirection.credit ? 'credit' : 'debit'}'
        : _nameCtrl.text.trim();
    final ex = widget.existing;
    final id = await db.saveTemplate(
      ParserTemplatesCompanion(
        id: ex == null ? const Value.absent() : Value(ex.id),
        name: Value(name),
        senderPattern: Value(_limitSender ? header : null),
        specJson: Value(spec.encode()),
        sampleBody: Value(_body),
        sampleSender: Value(sender.isEmpty ? null : sender),
        enabled: const Value(true),
      ),
    );
    final saved = (await db.enabledTemplates()).where((t) => t.id == id).firstOrNull;
    var added = 0;
    if (saved != null) {
      if (widget.sourceMessage != null) {
        final updated = await ref.read(ingestionProvider).applyTemplateToMessage(widget.sourceMessage!, saved);
        if (updated) added++;
      }
      added += await ref.read(ingestionProvider).applyTemplatesToStored(only: saved);
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          added > 0
              ? 'Template saved · $added message${added == 1 ? '' : 's'} updated/added as transactions'
              : 'Template saved · new messages like this will be read automatically',
        ),
      ),
    );
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final body = _body;
    final tokens = _tokens;
    final spec = _spec();
    final reading = spec == null ? null : TemplateEngine.read(spec.encode(), body, currency: Currencies.home);
    final dirSel = _selOf(_Field.direction);
    final tappedDirWord = dirSel?.of(body).trim();
    final effectiveDir = reading?.direction ?? _direction;
    final owner = <int, _Field>{};
    for (final e in _sel.entries) {
      for (var i = e.value.$1; i <= e.value.$2; i++) {
        owner[i] = e.key;
      }
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.existing == null ? 'Teach Pckt' : 'Edit template'),
        actions: [
          TextButton(onPressed: spec == null || _saving ? null : _save, child: const Text('Save')),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
        children: [
          if (widget.body == null) ...[
            TextField(
              controller: _bodyCtrl,
              minLines: 3,
              maxLines: 6,
              onChanged: (_) => setState(_suggest),
              decoration: InputDecoration(
                hintText: 'Paste the bank message here',
                suffixIcon: IconButton(onPressed: _paste, icon: const Icon(PhosphorIconsRegular.clipboardText)),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _senderCtrl,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(
                hintText: 'Sender, e.g. VM-HDFCBK (optional)',
                prefixIcon: Icon(PhosphorIconsRegular.chatText),
              ),
            ),
            const SizedBox(height: 16),
          ],
          if (body.isNotEmpty) ...[
            Text('1. What happened to your money in this message?', style: context.text.titleSmall),
            const SizedBox(height: 8),
            SegmentedButton<TxnDirection>(
              segments: const [
                ButtonSegment(
                  value: TxnDirection.debit,
                  label: Text('Expense · Debited'),
                  icon: Icon(PhosphorIconsBold.arrowUpRight),
                ),
                ButtonSegment(
                  value: TxnDirection.credit,
                  label: Text('Income · Credited'),
                  icon: Icon(PhosphorIconsBold.arrowDownLeft),
                ),
              ],
              selected: {_direction},
              onSelectionChanged: (s) => setState(() => _direction = s.first),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _transfer,
              onChanged: (v) => setState(() => _transfer = v),
              title: const Text('Transfer between my own accounts'),
            ),
            const SizedBox(height: 8),
            Text('2. Tap a label, then tap the words in the message', style: context.text.titleSmall),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final f in _Field.values)
                  ChoiceChip(
                    avatar: CircleAvatar(backgroundColor: f.color, radius: 6),
                    label: Text(f == _Field.amount ? '${f.label} *' : f.label),
                    selected: _active == f,
                    onSelected: (_) => setState(() => _active = f),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            AppCard(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                spacing: 4,
                runSpacing: 6,
                children: [
                  for (var i = 0; i < tokens.length; i++)
                    InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => _tap(i),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
                        decoration: BoxDecoration(
                          color: owner[i]?.color.withValues(alpha: 0.28),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: owner[i]?.color ?? context.colors.outlineVariant.withValues(alpha: 0.5),
                          ),
                        ),
                        child: Text(tokens[i].text, style: context.text.bodyMedium),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Text(
              _active.multiWord
                  ? 'Tap the first and last word of the name.'
                  : _active == _Field.amount
                  ? 'Tap the number that is the amount of this payment (not the balance).'
                  : _active == _Field.direction
                  ? 'Tap the word that tells whether money was debited or credited (e.g. "debited", "credited", "Dr", "Cr", "spent", "received").'
                  : _active == _Field.balance
                  ? 'Optional. Tap the closing account balance the bank states after this transaction ("Avl Bal", "Bal").'
                  : 'Optional. Tap the ${_active.label.toLowerCase()} in the message.',
              style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
            ),
            if (tappedDirWord != null && !_transfer) ...[
              const SizedBox(height: 12),
              AppCard(
                color: _Field.direction.color.withValues(alpha: 0.10),
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: _Field.direction.color.withValues(alpha: 0.25),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            '"$tappedDirWord"',
                            style: context.text.labelLarge?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'What does "$tappedDirWord" mean in this bank message?',
                            style: context.text.labelLarge,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    SegmentedButton<TxnDirection>(
                      segments: const [
                        ButtonSegment(
                          value: TxnDirection.debit,
                          label: Text('Debited · Expense'),
                          icon: Icon(PhosphorIconsBold.arrowUpRight, size: 16),
                        ),
                        ButtonSegment(
                          value: TxnDirection.credit,
                          label: Text('Credited · Income'),
                          icon: Icon(PhosphorIconsBold.arrowDownLeft, size: 16),
                        ),
                      ],
                      selected: {_direction},
                      onSelectionChanged: (s) => setState(() => _direction = s.first),
                    ),
                    const SizedBox(height: 6),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: _dynamicDirection,
                      onChanged: (v) => setState(() => _dynamicDirection = v),
                      title: const Text('Also detect opposite messages from this bank'),
                      subtitle: Text(
                        _direction == TxnDirection.credit
                            ? ' "$tappedDirWord" → Income (Credited), and Dr / debited in the same place → Expense (Debited)'
                            : ' "$tappedDirWord" → Expense (Debited), and Cr / credited in the same place → Income (Credited)',
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                        onPressed: () => setState(() => _showCustomWords = !_showCustomWords),
                        icon: Icon(
                          PhosphorIconsRegular.slidersHorizontal,
                          size: 14,
                        ),
                        label: const Text('Customize Dr / Cr words for this bank'),
                      ),
                    ),
                    if (_showCustomWords) ...[
                      const SizedBox(height: 6),
                      TextField(
                        controller: _debitWordsCtrl,
                        onChanged: (_) => setState(() {}),
                        decoration: const InputDecoration(
                          labelText: 'Words that mean Expense / Debited',
                          helperText: 'Comma-separated, e.g. dr, debited, debit, spent, paid, withdrawn',
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _creditWordsCtrl,
                        onChanged: (_) => setState(() {}),
                        decoration: const InputDecoration(
                          labelText: 'Words that mean Income / Credited',
                          helperText: 'Comma-separated, e.g. cr, credited, credit, received, deposited',
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
            const SizedBox(height: 16),
            Text('3. Check', style: context.text.titleSmall),
            const SizedBox(height: 8),
            AppCard(
              color: (reading == null ? Palette.amber : Palette.mint).withValues(alpha: 0.12),
              padding: const EdgeInsets.all(14),
              child: reading == null
                  ? Text(
                      spec == null
                          ? 'Tap the amount in the message to start.'
                          : "This template can't read its own message. Try different words.",
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${_transfer ? 'Transfer' : effectiveDir == TxnDirection.credit ? 'Received (Income)' : 'Spent (Expense)'} '
                                '${money(reading.amountMinor, forceDecimals: true)}',
                                style: context.text.titleMedium?.copyWith(
                                  color: _transfer
                                      ? null
                                      : effectiveDir == TxnDirection.credit
                                      ? Palette.income
                                      : null,
                                ),
                              ),
                            ),
                            if (reading.matchedDirectionToken != null && !_transfer)
                              InfoPill(
                                icon: effectiveDir == TxnDirection.credit
                                    ? PhosphorIconsBold.arrowDownLeft
                                    : PhosphorIconsBold.arrowUpRight,
                                label:
                                    '"${reading.matchedDirectionToken}" → ${effectiveDir == TxnDirection.credit ? 'Credited' : 'Debited'}',
                                color: effectiveDir == TxnDirection.credit ? Palette.mint : Palette.coral,
                              ),
                          ],
                        ),
                        if (reading.merchant != null)
                          Text(effectiveDir == TxnDirection.credit ? 'From ${reading.merchant}' : 'At ${reading.merchant}'),
                        if (reading.account != null) Text('Account ••${reading.account}'),
                        if (reading.reference != null) Text('Ref ${reading.reference}'),
                        if (reading.balanceMinor != null)
                          Text('Account balance ${money(reading.balanceMinor!, forceDecimals: true)}'),
                      ],
                    ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _nameCtrl,
              decoration: const InputDecoration(
                labelText: 'Template name (optional)',
                prefixIcon: Icon(PhosphorIconsRegular.tag),
              ),
            ),
            if (_senderCtrl.text.trim().isNotEmpty)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _limitSender,
                onChanged: (v) => setState(() => _limitSender = v),
                title: Text('Only for messages from ${TemplateEngine.headerOf(_senderCtrl.text)}'),
                subtitle: const Text('Turn off to also match other senders'),
              ),
            const SizedBox(height: 12),
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
              onPressed: spec == null || reading == null || _saving ? null : _save,
              child: Text(_saving ? 'Saving…' : 'Save template & scan stored messages'),
            ),
          ],
        ],
      ),
    );
  }
}
