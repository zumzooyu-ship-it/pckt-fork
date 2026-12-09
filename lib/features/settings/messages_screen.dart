import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/icons.dart';

import '../../core/format.dart';
import '../../core/theme/palette.dart';
import '../../data/db/database.dart';
import '../../providers.dart';
import '../../ui/widgets.dart';
import '../activity/transaction_sheet.dart';
import '../templates/templates_screen.dart';

/// Shows how each SMS / email was handled — the main tool for spotting parser gaps.
class MessagesScreen extends ConsumerStatefulWidget {
  const MessagesScreen({super.key, this.source = SourceKind.sms});

  final SourceKind source;

  @override
  ConsumerState<MessagesScreen> createState() => _MessagesScreenState();
}

class _MessagesScreenState extends ConsumerState<MessagesScreen> {
  var _status = ParseStatus.ignored;
  final _searchCtrl = TextEditingController();
  var _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final db = ref.watch(databaseProvider);
    return Scaffold(
      appBar: AppBar(title: Text(widget.source == SourceKind.email ? 'Email log' : 'SMS log')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
              decoration: InputDecoration(
                hintText: 'Search sender, text, Dr/Cr, amount…',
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
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              children: [
                for (final (s, label) in const [
                  (ParseStatus.ignored, 'Ignored'),
                  (ParseStatus.pendingLlm, 'Unreadable'),
                  (ParseStatus.parsed, 'Parsed'),
                  (ParseStatus.merged, 'Merged'),
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(label),
                      selected: _status == s,
                      onSelected: (_) => setState(() => _status = s),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: StreamBuilder(
              stream: db.watchRawMessages(widget.source, {_status}),
              builder: (context, snap) {
                final raw = snap.data ?? const <RawMessage>[];
                final list = _query.isEmpty
                    ? raw
                    : [
                        for (final m in raw)
                          if (m.sender.toLowerCase().contains(_query) ||
                              m.body.toLowerCase().contains(_query) ||
                              (m.ignoreReason?.toLowerCase().contains(_query) ?? false))
                            m,
                      ];
                if (list.isEmpty) {
                  return EmptyState(
                    icon: widget.source == SourceKind.email
                        ? PhosphorIconsFill.envelopeSimple
                        : PhosphorIconsFill.chatText,
                    title: 'Nothing here',
                    message: _query.isNotEmpty ? 'No messages match your search.' : 'No messages in this bucket.',
                  );
                }
                return ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
                  itemCount: list.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, i) => _MessageCard(message: list[i]),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _MessageCard extends ConsumerWidget {
  const _MessageCard({required this.message});
  final RawMessage message;

  @override
  Widget build(BuildContext context, WidgetRef ref) => AppCard(
    padding: const EdgeInsets.all(14),
    onTap: () {
      Clipboard.setData(ClipboardData(text: '${message.sender}\n${message.body}'));
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied')));
    },
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text(message.sender, style: context.text.labelLarge)),
            if (message.ignoreReason != null)
              InfoPill(icon: PhosphorIconsBold.info, label: message.ignoreReason!, color: Palette.amber),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          message.body,
          // Emails can be long; tap copies the full text.
          maxLines: message.source == SourceKind.email ? 14 : null,
          overflow: message.source == SourceKind.email ? TextOverflow.ellipsis : null,
          style: context.text.bodySmall?.copyWith(height: 1.45),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: Text(
                dateTimeLabel(message.receivedAt),
                style: context.text.labelSmall?.copyWith(color: context.colors.onSurfaceVariant),
              ),
            ),
            if (message.transactionId != null)
              TextButton.icon(
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                onPressed: () => showTransactionSheet(context, message.transactionId!),
                icon: const Icon(PhosphorIconsBold.receipt, size: 16),
                label: const Text('View txn'),
              ),
            if (message.ignoreReason == 'Deleted by user')
              TextButton.icon(
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                onPressed: () async {
                  final ok = await ref.read(ingestionProvider).restoreMessage(message);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(ok ? 'Transaction restored' : 'Could not parse automatically — tap Teach Pckt'),
                      ),
                    );
                  }
                },
                icon: const Icon(PhosphorIconsRegular.arrowUUpLeft, size: 16),
                label: const Text('Restore'),
              ),
            if (message.source == SourceKind.sms || message.source == SourceKind.email)
              TextButton.icon(
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                onPressed: () => openTemplateEditor(context, message: message),
                icon: const Icon(PhosphorIconsRegular.magicWand, size: 16),
                label: const Text('Teach Pckt'),
              ),
          ],
        ),
      ],
    ),
  );
}
