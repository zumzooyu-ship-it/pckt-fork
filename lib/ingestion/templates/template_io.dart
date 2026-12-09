import 'dart:convert';

import 'package:drift/drift.dart' show Value;

import '../../data/db/database.dart';
import 'template_engine.dart';

/// What importing a rules file produced.
class TemplateImport {
  const TemplateImport({required this.templates, this.skipped = const []});

  /// Ready to save.
  final List<ParserTemplatesCompanion> templates;

  /// Human-readable reasons for entries that were left out.
  final List<String> skipped;
}

class TemplateFormatException implements Exception {
  const TemplateFormatException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Export / import of message parser rules ("templates").
///
/// Accepted on import:
///  * Pckt's own export (`format: pckt-templates`),
///  * a full Pckt backup (its `parser_templates` table),
///  * a generic rule list — a JSON array, or an object with `rules`,
///    `templates` or `parsers` — whose entries have a regular expression
///    (`regex` / `pattern`) with named groups `amount`, `merchant`,
///    `account`, `reference` (or `groups: {amount: 1, merchant: 2}`), plus
///    optional `name`, `sender`, `direction` (`debit`/`credit`, also
///    `expense`/`income`) and `sample`.
abstract final class TemplateIo {
  static const format = 'pckt-templates';
  static const version = 1;

  static String exportJson(List<ParserTemplate> list) => const JsonEncoder.withIndent(' ').convert({
    'format': format,
    'version': version,
    'exportedAt': DateTime.now().toUtc().toIso8601String(),
    'templates': [
      for (final t in list)
        {
          'name': t.name,
          'sender': t.senderPattern,
          'enabled': t.enabled,
          'sample': t.sampleBody,
          'sampleSender': t.sampleSender,
          'spec': _specMap(t.specJson),
        },
    ],
  });

  static Object? _specMap(String specJson) {
    try {
      return jsonDecode(specJson);
    } catch (_) {
      return specJson;
    }
  }

  /// Parses [text]; throws [TemplateFormatException] when it isn't a rules file.
  static TemplateImport parse(String text, {String home = 'INR'}) {
    final Object? root;
    try {
      root = jsonDecode(text.startsWith('\uFEFF') ? text.substring(1) : text);
    } on FormatException {
      throw const TemplateFormatException('This is not valid JSON.');
    }
    List<Object?>? entries;
    var fromBackup = false;
    if (root is List) {
      entries = root;
    } else if (root is Map) {
      for (final k in const ['templates', 'rules', 'parsers']) {
        if (root[k] is List) {
          entries = root[k] as List;
          break;
        }
      }
      if (entries == null && root['tables'] is Map && (root['tables'] as Map)['parser_templates'] is List) {
        entries = (root['tables'] as Map)['parser_templates'] as List;
        fromBackup = true;
      }
    }
    if (entries == null) {
      throw const TemplateFormatException('No message rules found in this file.');
    }

    final out = <ParserTemplatesCompanion>[];
    final skipped = <String>[];
    for (final (i, raw) in entries.indexed) {
      if (raw is! Map) {
        skipped.add('Entry ${i + 1}: not an object');
        continue;
      }
      final e = raw.cast<String, Object?>();
      final label = (e['name'] ?? e['title'] ?? 'Entry ${i + 1}').toString();
      try {
        final c = fromBackup ? _fromBackupRow(e) : _fromEntry(e, home);
        if (c == null) {
          skipped.add('$label: unsupported format');
        } else {
          out.add(c);
        }
      } catch (err) {
        skipped.add('$label: ${err is TemplateFormatException ? err.message : 'could not be read'}');
      }
    }
    return TemplateImport(templates: out, skipped: skipped);
  }

  static ParserTemplatesCompanion? _fromBackupRow(Map<String, Object?> r) {
    final spec = r['spec_json'];
    if (spec is! String || TemplateSpec.decode(spec) == null) return null;
    return ParserTemplatesCompanion.insert(
      name: (r['name'] ?? 'Imported rule').toString(),
      specJson: spec,
      sampleBody: (r['sample_body'] ?? '').toString(),
      senderPattern: Value(r['sender_pattern'] as String?),
      sampleSender: Value(r['sample_sender'] as String?),
      enabled: Value(r['enabled'] != 0 && r['enabled'] != false),
    );
  }

  static String? _s(Map<String, Object?> e, List<String> keys) {
    for (final k in keys) {
      final v = e[k];
      if (v is String && v.trim().isNotEmpty) return v.trim();
    }
    return null;
  }

  static ParserTemplatesCompanion? _fromEntry(Map<String, Object?> e, String home) {
    final sample = _s(e, const ['sample', 'sampleBody', 'sample_body', 'example', 'message']) ?? '';
    final sender = _s(e, const ['sender', 'senderPattern', 'sender_pattern', 'senderId', 'header']);
    final enabled = e['enabled'] != false;

    // Pckt's own entry, or a stored spec.
    final spec = e['spec'] ?? e['specJson'];
    if (spec != null) {
      final json = spec is String ? spec : jsonEncode(spec);
      final decoded = TemplateSpec.decode(json);
      if (decoded == null) throw const TemplateFormatException('invalid rule');
      if (decoded.regex != null) _checkRegex(decoded.regex!, decoded.groups);
      return ParserTemplatesCompanion.insert(
        name: _s(e, const ['name', 'title']) ?? 'Imported rule',
        specJson: decoded.encode(),
        sampleBody: sample,
        senderPattern: Value(sender == null ? null : TemplateEngine.headerOf(sender)),
        sampleSender: Value(_s(e, const ['sampleSender', 'sample_sender'])),
        enabled: Value(enabled),
      );
    }

    // Generic regex rule.
    final regex = _s(e, const ['regex', 'pattern', 'regexp', 'expression']);
    if (regex == null) return null;
    Map<String, int>? groups;
    if (e['groups'] is Map) {
      groups = {for (final g in (e['groups']! as Map).entries) g.key.toString(): (g.value as num).toInt()};
    } else {
      // Flat keys such as amountGroup / merchantGroup.
      for (final f in const ['amount', 'merchant', 'account', 'reference']) {
        final v = e['${f}Group'] ?? e['${f}_group'];
        if (v is num) (groups ??= {})[f] = v.toInt();
      }
    }
    _checkRegex(regex, groups);
    final dir = (_s(e, const ['direction', 'type', 'kind']) ?? 'debit').toLowerCase();
    final credit = const ['credit', 'credited', 'income', 'received', 'cr', 'deposit', 'in'].contains(dir);
    final transfer = dir == 'transfer' || e['transfer'] == true;
    final built = TemplateSpec(
      direction: credit ? TxnDirection.credit : TxnDirection.debit,
      amount: const TemplateField(before: '', after: ''),
      transfer: transfer,
      regex: regex,
      groups: groups,
    );
    final specJson = built.encode();
    if (sample.isNotEmpty && TemplateEngine.read(specJson, sample, currency: home) == null) {
      throw const TemplateFormatException("the rule doesn't read its own sample message");
    }
    return ParserTemplatesCompanion.insert(
      name: _s(e, const ['name', 'title', 'bank']) ?? 'Imported rule',
      specJson: specJson,
      sampleBody: sample,
      senderPattern: Value(sender == null ? null : TemplateEngine.headerOf(sender)),
      sampleSender: Value(sender),
      enabled: Value(enabled),
    );
  }

  /// Throws when [pattern] doesn't compile or can't name an amount.
  static void _checkRegex(String pattern, Map<String, int>? groups) {
    final RegExp re;
    try {
      re = RegExp(pattern, caseSensitive: false, multiLine: true);
    } catch (_) {
      throw const TemplateFormatException('the pattern is not a valid regular expression');
    }
    final hasAmount = re.pattern.contains('(?<amount>') || (groups != null && groups['amount'] != null);
    if (!hasAmount) {
      throw const TemplateFormatException('the pattern has no "amount" group');
    }
  }

  /// Validates a hand-written pattern for the editor; null when fine.
  static String? validateRegex(String pattern, Map<String, int>? groups) {
    try {
      _checkRegex(pattern, groups);
      return null;
    } on TemplateFormatException catch (e) {
      return e.message;
    }
  }
}
