import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/theme/palette.dart';
import '../../data/db/database.dart';
import '../../data/db/extras.dart';
import '../../ingestion/templates/template_engine.dart';
import '../../ingestion/templates/template_io.dart';
import '../../providers.dart';
import '../../ui/widgets.dart';

/// Editor for a hand-written message rule (a regular expression), the format
/// used by rules imported from other apps. Shows live what it reads from a
/// sample message.
class RegexRuleScreen extends ConsumerStatefulWidget {
  const RegexRuleScreen({super.key, this.existing});
  final ParserTemplate? existing;

  @override
  ConsumerState<RegexRuleScreen> createState() => _RegexRuleScreenState();
}

class _RegexRuleScreenState extends ConsumerState<RegexRuleScreen> {
  late final TemplateSpec? _spec = widget.existing == null ? null : TemplateSpec.decode(widget.existing!.specJson);
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _sender = TextEditingController(text: widget.existing?.senderPattern ?? '');
  late final _pattern = TextEditingController(
    text: _spec?.regex ?? r'(?:Rs\.?|INR)\s*(?<amount>[\d,]+(?:\.\d+)?).*?(?:at|to)\s+(?<merchant>[A-Za-z0-9 &]+?)(?:\.|$)',
  );
  late final _sample = TextEditingController(text: widget.existing?.sampleBody ?? '');
  late var _direction = _spec?.direction ?? TxnDirection.debit;
  late var _transfer = _spec?.transfer ?? false;
  var _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _sender.dispose();
    _pattern.dispose();
    _sample.dispose();
    super.dispose();
  }

  TemplateSpec get _built => TemplateSpec(
    direction: _direction,
    amount: const TemplateField(before: '', after: ''),
    transfer: _transfer,
    regex: _pattern.text.trim(),
    groups: _spec?.groups,
  );

  String? get _error => _pattern.text.trim().isEmpty ? 'Enter a pattern' : TemplateIo.validateRegex(_pattern.text.trim(), _spec?.groups);

  Future<void> _save() async {
    if (_error != null || _saving) return;
    setState(() => _saving = true);
    final db = ref.read(databaseProvider);
    final sender = _sender.text.trim();
    final id = await db.saveTemplate(
      ParserTemplatesCompanion(
        id: widget.existing == null ? const Value.absent() : Value(widget.existing!.id),
        name: Value(_name.text.trim().isEmpty ? 'Custom rule' : _name.text.trim()),
        senderPattern: Value(sender.isEmpty ? null : TemplateEngine.headerOf(sender)),
        specJson: Value(_built.encode()),
        sampleBody: Value(_sample.text.trim()),
        sampleSender: Value(sender.isEmpty ? null : sender),
        enabled: const Value(true),
      ),
    );
    final saved = (await db.enabledTemplates()).where((t) => t.id == id).firstOrNull;
    final added = saved == null ? 0 : await ref.read(ingestionProvider).applyTemplatesToStored(only: saved);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          added > 0
              ? 'Rule saved · $added earlier message${added == 1 ? '' : 's'} added as transactions'
              : 'Rule saved · matching messages will be read automatically',
        ),
      ),
    );
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    TemplateReading? reading;
    if (error == null && _sample.text.trim().isNotEmpty) {
      reading = TemplateEngine.read(_built.encode(), _sample.text, currency: Currencies.home);
    }
    final effectiveDir = reading?.direction ?? _direction;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.existing == null ? 'New regex rule' : 'Edit rule'),
        actions: [TextButton(onPressed: error != null || _saving ? null : _save, child: const Text('Save'))],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          TextField(controller: _name, decoration: const InputDecoration(labelText: 'Name')),
          const SizedBox(height: 12),
          TextField(
            controller: _sender,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(labelText: 'Sender, e.g. HDFCBK (optional)'),
          ),
          const SizedBox(height: 12),
          SegmentedButton<TxnDirection>(
            segments: const [
              ButtonSegment(value: TxnDirection.debit, label: Text('Expense · Debited')),
              ButtonSegment(value: TxnDirection.credit, label: Text('Income · Credited')),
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
          const SizedBox(height: 4),
          TextField(
            controller: _pattern,
            minLines: 2,
            maxLines: 6,
            autocorrect: false,
            onChanged: (_) => setState(() {}),
            style: const TextStyle(fontFamily: 'monospace'),
            decoration: InputDecoration(
              labelText: 'Pattern',
              helperText:
                  'Named groups: (?<amount>…) is required; (?<type>Dr|Cr|debited|credited), (?<merchant>…), (?<account>…), (?<reference>…) and (?<balance>…) are optional.',
              helperMaxLines: 4,
              errorText: error,
              errorMaxLines: 2,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _sample,
            minLines: 3,
            maxLines: 6,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'Sample message (to test the pattern)'),
          ),
          const SizedBox(height: 12),
          AppCard(
            color: (reading == null ? Palette.amber : Palette.mint).withValues(alpha: 0.12),
            padding: const EdgeInsets.all(14),
            child: reading == null
                ? Text(
                    error != null
                        ? 'Fix the pattern to test it.'
                        : _sample.text.trim().isEmpty
                        ? 'Paste a sample message to see what the rule reads.'
                        : "The rule doesn't match this message.",
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${_transfer ? 'Transfer' : effectiveDir == TxnDirection.credit ? 'Received (Income)' : 'Spent (Expense)'} '
                        '${money(reading.amountMinor, forceDecimals: true)}',
                        style: context.text.titleSmall,
                      ),
                      if (reading.matchedDirectionToken != null)
                        Text('Type token: "${reading.matchedDirectionToken}" → ${effectiveDir == TxnDirection.credit ? 'Credited' : 'Debited'}'),
                      if (reading.merchant != null) Text('Shop / person: ${reading.merchant}'),
                      if (reading.account != null) Text('Account: ••${reading.account}'),
                      if (reading.reference != null) Text('Reference: ${reading.reference}'),
                      if (reading.balanceMinor != null)
                        Text('Account balance: ${money(reading.balanceMinor!, forceDecimals: true)}'),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
