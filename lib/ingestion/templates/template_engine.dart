import 'dart:convert';
import 'dart:math' as math;

import '../../core/currency.dart';
import '../../data/db/database.dart';
import '../parser/parsed_txn.dart';
import '../parser/senders.dart';
import '../parser/text_utils.dart';

/// "Teach Pckt": user-made message templates.
///
/// A template is built from ONE sample message and the words the user tapped
/// in it (amount, debit/credit word, merchant, account, reference, balance).
/// For each tapped field we keep a little context from the sample: the few
/// characters *before* the value and the word *after* it. Matching another
/// message means finding those same anchors and reading whatever sits between
/// them, so the template keeps working when the amount, shop, date, direction
/// word (`Dr` / `Cr`, `debited` / `credited`) or reference change.
///
/// Numbers inside anchors match any number, spaces match any spacing, and
/// everything is case-insensitive.

/// A span of the (space-normalised) message body.
class Sel {
  const Sel(this.start, this.end);
  final int start;
  final int end;

  String of(String body) => body.substring(start, end);
}

class BodyToken {
  const BodyToken(this.start, this.end, this.text);
  final int start;
  final int end;
  final String text;
  bool get isNumber => RegExp(r'^\d[\d,]*(?:\.\d+)?$').hasMatch(text);
}

/// Splits a message into tappable pieces: numbers, words, single symbols.
List<BodyToken> tokenizeBody(String body) => [
  for (final m in RegExp(
    r"(?:Rs\.?|INR|USD|EUR|GBP|AED|SAR|SGD|CAD|AUD)(?=\d)|\d[\d,]*(?:\.\d+)?|[A-Za-z][A-Za-z0-9@_\-&']*|[\S]",
    caseSensitive: false,
  ).allMatches(body))
    BodyToken(m.start, m.end, m.group(0)!),
];

/// The context kept for one tapped field.
class TemplateField {
  const TemplateField({required this.before, required this.after});
  final String before;
  final String after;

  Map<String, Object?> toJson() => {'before': before, 'after': after};
  factory TemplateField.fromJson(Map<String, Object?> j) =>
      TemplateField(before: (j['before'] as String?) ?? '', after: (j['after'] as String?) ?? '');
}

const defaultDebitTokens = <String>[
  'debited',
  'debit',
  'dr',
  'dr.',
  'spent',
  'paid',
  'sent',
  'withdrawn',
  'withdrawal',
  'deducted',
  'purchase',
  'purchased',
  'charged',
  'out',
];

const defaultCreditTokens = <String>[
  'credited',
  'credit',
  'cr',
  'cr.',
  'received',
  'deposited',
  'refund',
  'refunded',
  'reversed',
  'reversal',
  'cashback',
  'added',
  'in',
];

class TemplateSpec {
  const TemplateSpec({
    required this.direction,
    required this.amount,
    this.directionField,
    this.directionToken,
    this.dynamicDirection = true,
    this.debitTokens = defaultDebitTokens,
    this.creditTokens = defaultCreditTokens,
    this.merchant,
    this.account,
    this.reference,
    this.balance,
    this.transfer = false,
    this.regex,
    this.groups,
  });

  /// A hand-written (or imported) regular expression instead of tapped
  /// anchors. It reads the amount from the named group `amount` (and
  /// optionally `type`/`direction`, `merchant`, `account`, `reference`,
  /// `balance`); [groups] maps those names to group numbers for patterns
  /// without named groups.
  final String? regex;
  final Map<String, int>? groups;

  bool get isRegex => regex != null;

  /// Default / sample direction (`debit` = Expense, `credit` = Income).
  final TxnDirection direction;
  final TemplateField amount;

  /// Optional "Debit / Credit" (`Dr` / `Cr`) word tapped in the message.
  final TemplateField? directionField;

  /// The literal word the user tapped in the sample message (e.g. "Cr", "Dr", "debited").
  final String? directionToken;

  /// When true, messages with a credit token become Income and messages with
  /// a debit token become Expense using this single template.
  final bool dynamicDirection;

  /// Words that mean Expense / Debited (`Money out`).
  final List<String> debitTokens;

  /// Words that mean Income / Credited (`Money in`).
  final List<String> creditTokens;

  final TemplateField? merchant;
  final TemplateField? account;
  final TemplateField? reference;

  /// Optional "Acc Bal": the account balance the message states after the transaction.
  final TemplateField? balance;

  /// The message describes a move between the user's own accounts.
  final bool transfer;

  /// Resolves what a matched token (like "Cr", "Dr.", "debited", "credited") means.
  TxnDirection? classifyDirectionToken(String? rawToken) {
    if (rawToken == null) return null;
    final clean = rawToken.trim().toLowerCase().replaceAll(RegExp(r'^[(\[{+-]+|[)\]}.,:;!]+$'), '');
    if (clean.isEmpty) return null;
    // Exact match against the user's explicitly taught sample token first.
    if (directionToken != null) {
      final taughtClean = directionToken!.trim().toLowerCase().replaceAll(RegExp(r'^[(\[{+-]+|[)\]}.,:;!]+$'), '');
      if (clean == taughtClean) return direction;
    }
    final isCr = creditTokens.any((w) => w.trim().toLowerCase().replaceAll('.', '') == clean);
    final isDr = debitTokens.any((w) => w.trim().toLowerCase().replaceAll('.', '') == clean);
    if (isCr && !isDr) return TxnDirection.credit;
    if (isDr && !isCr) return TxnDirection.debit;
    return null;
  }

  String encode() => jsonEncode({
    'direction': direction.name,
    'transfer': transfer,
    'amount': amount.toJson(),
    if (directionField != null) 'directionField': directionField!.toJson(),
    if (directionToken != null) 'directionToken': directionToken,
    'dynamicDirection': dynamicDirection,
    if (debitTokens != defaultDebitTokens) 'debitTokens': debitTokens,
    if (creditTokens != defaultCreditTokens) 'creditTokens': creditTokens,
    'merchant': merchant?.toJson(),
    'account': account?.toJson(),
    'reference': reference?.toJson(),
    'balance': balance?.toJson(),
    if (regex != null) 'regex': regex,
    if (groups != null) 'groups': groups,
  });

  static TemplateSpec? decode(String json) {
    try {
      final j = (jsonDecode(json) as Map).cast<String, Object?>();
      TemplateField? f(String k) => j[k] == null ? null : TemplateField.fromJson((j[k]! as Map).cast());
      List<String>? list(String k) =>
          j[k] is List ? [for (final x in j[k]! as List) x.toString().trim().toLowerCase()] : null;
      final dir = j['direction'] == 'credit' ? TxnDirection.credit : TxnDirection.debit;
      final dirToken = j['directionToken'] as String?;
      var drList = list('debitTokens') ?? List<String>.of(defaultDebitTokens);
      var crList = list('creditTokens') ?? List<String>.of(defaultCreditTokens);
      if (dirToken != null && dirToken.trim().isNotEmpty) {
        final norm = dirToken.trim().toLowerCase().replaceAll(RegExp(r'[.,:;!]+$'), '');
        if (dir == TxnDirection.credit) {
          if (!crList.contains(norm)) crList = [norm, ...crList];
          drList = drList.where((x) => x != norm).toList();
        } else {
          if (!drList.contains(norm)) drList = [norm, ...drList];
          crList = crList.where((x) => x != norm).toList();
        }
      }
      return TemplateSpec(
        direction: dir,
        transfer: j['transfer'] == true,
        amount: f('amount') ?? const TemplateField(before: '', after: ''),
        directionField: f('directionField'),
        directionToken: dirToken,
        dynamicDirection: j['dynamicDirection'] as bool? ?? true,
        debitTokens: drList,
        creditTokens: crList,
        merchant: f('merchant'),
        account: f('account'),
        reference: f('reference'),
        balance: f('balance'),
        regex: j['regex'] as String?,
        groups: j['groups'] is Map
            ? {for (final e in (j['groups']! as Map).entries) e.key as String: (e.value as num).toInt()}
            : null,
      );
    } catch (_) {
      return null;
    }
  }
}

/// What a template read out of a message.
class TemplateReading {
  const TemplateReading({
    required this.amountMinor,
    this.direction,
    this.matchedDirectionToken,
    this.merchant,
    this.account,
    this.reference,
    this.balanceMinor,
  });
  final int amountMinor;

  /// Resolved direction (`debit` = Expense, `credit` = Income) if determined.
  final TxnDirection? direction;

  /// The word in the message that indicated the direction (e.g. "Cr", "debited").
  final String? matchedDirectionToken;

  final String? merchant;
  final String? account;
  final String? reference;

  /// Account balance after the transaction ("Acc Bal"), if the template labels one.
  final int? balanceMinor;
}

class _Compiled {
  _Compiled(this.spec)
    : amount = _build(spec.amount, _amountCapture, extraDirTokens: _allDirTokens(spec)),
      direction = spec.directionField == null
          ? null
          : _build(spec.directionField!, _dirCapture(spec), lookahead: true, extraDirTokens: _allDirTokens(spec)),
      merchant = spec.merchant == null
          ? null
          : _build(spec.merchant!, _merchantCapture, lookahead: true, extraDirTokens: _allDirTokens(spec)),
      account = spec.account == null ? null : _build(spec.account!, _accountCapture, extraDirTokens: _allDirTokens(spec)),
      reference = spec.reference == null ? null : _build(spec.reference!, _refCapture, extraDirTokens: _allDirTokens(spec)),
      balance = spec.balance == null ? null : _build(spec.balance!, _amountCapture, extraDirTokens: _allDirTokens(spec)),
      rule = spec.regex == null ? null : RegExp(spec.regex!, caseSensitive: false, multiLine: true);

  final TemplateSpec spec;
  final RegExp? rule;
  final RegExp amount;
  final RegExp? direction;
  final RegExp? merchant;
  final RegExp? account;
  final RegExp? reference;
  final RegExp? balance;

  static const _amountCapture = r'(\d[\d,]*(?:\.\d+)?)';
  static const _merchantCapture = r'(.{1,60}?)';
  static const _accountCapture = r'(\d{3,8})';
  static const _refCapture = r'([A-Za-z0-9]{6,30})';

  static Set<String> _allDirTokens(TemplateSpec spec) => {
    for (final t in [...spec.debitTokens, ...spec.creditTokens, if (spec.directionToken != null) spec.directionToken!])
      if (t.trim().isNotEmpty) t.trim().toLowerCase().replaceAll(RegExp(r'[.]+$'), ''),
  };

  static String _dirCapture(TemplateSpec spec) {
    final tokens = _allDirTokens(spec).toList()..sort((a, b) => b.length.compareTo(a.length));
    final alts = tokens.map(RegExp.escape).join('|');
    return '((?:$alts|[A-Za-z]{2,12})\\.?)';
  }

  static RegExp _build(
    TemplateField f,
    String capture, {
    bool lookahead = false,
    Set<String> extraDirTokens = const {},
  }) {
    final before = f.before.isEmpty ? r'(?:^|\s)' : literalPattern(f.before, extraDirTokens: extraDirTokens);
    var tail = '';
    if (lookahead) {
      tail = f.after.isEmpty ? r'(?=\n|$)' : '(?=${literalPattern(f.after, extraDirTokens: extraDirTokens)})';
    }
    return RegExp('$before$capture$tail', caseSensitive: false);
  }
}

/// Anchor text as a regex: digits match any digits, whitespace any spacing,
/// month names match any month, and direction tokens (`debited`/`credited`/`Dr`/`Cr`)
/// inside anchors match any known direction token so a single template can
/// read both Expense and Income messages when only `Dr`/`Cr` changes.
String literalPattern(String s, {Set<String> extraDirTokens = const {}}) {
  final dirSet = <String>{
    'debited',
    'credited',
    'debit',
    'credit',
    'dr',
    'cr',
    'spent',
    'received',
    'withdrawn',
    'deposited',
    'deducted',
    ...extraDirTokens,
  };
  final dirAlts = (dirSet.toList()..sort((a, b) => b.length.compareTo(a.length))).map(RegExp.escape).join('|');

  final b = StringBuffer();
  for (final m in RegExp(r'\d+|\s+|[A-Za-z]+|[^\d\sA-Za-z]+').allMatches(s)) {
    final t = m.group(0)!;
    if (RegExp(r'^\d').hasMatch(t)) {
      b.write(r'\d+');
    } else if (RegExp(r'^\s').hasMatch(t)) {
      b.write(r'\s+');
    } else if (RegExp(r'^[A-Za-z]+$').hasMatch(t)) {
      final low = t.toLowerCase();
      if (_month.hasMatch(low)) {
        b.write(r'[A-Za-z]{3,9}');
      } else if (dirSet.contains(low)) {
        b.write('(?:$dirAlts)');
      } else {
        b.write(RegExp.escape(t));
      }
    } else {
      b.write(RegExp.escape(t));
    }
  }
  return b.toString();
}

final _month = RegExp(
  r'^(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|'
  r'nov(?:ember)?|dec(?:ember)?)$',
  caseSensitive: false,
);

abstract final class TemplateEngine {
  static final _cache = <String, _Compiled>{};

  static _Compiled? _compiled(String specJson) {
    final hit = _cache[specJson];
    if (hit != null) return hit;
    final spec = TemplateSpec.decode(specJson);
    if (spec == null) return null;
    try {
      return _cache[specJson] = _Compiled(spec);
    } catch (_) {
      return null;
    }
  }

  // ------------------------------------------------------------- building

  static TemplateField _anchor(String body, Sel s, {required bool narrowAfter}) {
    // The last two words before the value: enough to find it again, few
    // enough not to include things (a shop name) that change per message.
    final lead = body.substring(0, s.start);
    final words = RegExp(r'\S+\s*').allMatches(lead).map((m) => m.group(0)!).toList();
    var before = words.length <= 2 ? lead : words.sublist(words.length - 2).join();
    if (before.length > 30) before = before.substring(before.length - 30);
    if (before.length == 30 && !lead.endsWith(before.trimLeft())) before = before.trimLeft();
    // Only the first word/symbol after the value: robust across variants.
    final rest = body.substring(s.end);
    final after = RegExp(r'^\s*[^\s\w]*\w*').firstMatch(rest)?.group(0) ?? '';
    return TemplateField(before: before, after: narrowAfter ? after : '');
  }

  /// Builds a template from the tapped spans of [body] (space-normalised).
  static TemplateSpec build(
    String body, {
    required TxnDirection direction,
    required Sel amount,
    Sel? directionSel,
    bool dynamicDirection = true,
    List<String>? debitTokens,
    List<String>? creditTokens,
    Sel? merchant,
    Sel? account,
    Sel? reference,
    Sel? balance,
    bool transfer = false,
  }) {
    Sel? digits(Sel? s) {
      if (s == null) return null;
      final run = RegExp(r'\d+').allMatches(s.of(body)).lastOrNull;
      return run == null ? null : Sel(s.start + run.start, s.start + run.end);
    }

    Sel? numericSpan(Sel? s) {
      if (s == null) return null;
      final m = RegExp(r'\d[\d,]*(?:\.\d+)?').firstMatch(s.of(body));
      return m == null ? s : Sel(s.start + m.start, s.start + m.end);
    }

    final cleanAmount = numericSpan(amount) ?? amount;
    final cleanBalance = numericSpan(balance);
    final acc = digits(account);
    final rawDirToken = directionSel?.of(body).trim();
    var drList = List<String>.of(debitTokens ?? defaultDebitTokens);
    var crList = List<String>.of(creditTokens ?? defaultCreditTokens);
    if (rawDirToken != null && rawDirToken.isNotEmpty) {
      final norm = rawDirToken.toLowerCase().replaceAll(RegExp(r'^[(\[{+-]+|[)\]}.,:;!]+$'), '');
      if (norm.isNotEmpty) {
        if (direction == TxnDirection.credit) {
          if (!crList.contains(norm)) crList = [norm, ...crList];
          drList = drList.where((x) => x != norm).toList();
        } else {
          if (!drList.contains(norm)) drList = [norm, ...drList];
          crList = crList.where((x) => x != norm).toList();
        }
      }
    }

    return TemplateSpec(
      direction: direction,
      transfer: transfer,
      amount: _anchor(body, cleanAmount, narrowAfter: false),
      directionField: directionSel == null ? null : _anchor(body, directionSel, narrowAfter: true),
      directionToken: rawDirToken,
      dynamicDirection: dynamicDirection,
      debitTokens: drList,
      creditTokens: crList,
      merchant: merchant == null ? null : _anchor(body, merchant, narrowAfter: true),
      account: acc == null ? null : _anchor(body, acc, narrowAfter: false),
      reference: reference == null ? null : _anchor(body, reference, narrowAfter: false),
      balance: cleanBalance == null ? null : _anchor(body, cleanBalance, narrowAfter: false),
    );
  }

  // ------------------------------------------------------------- reading

  /// Reads [body] with [spec]; null when the amount anchor isn't found or
  /// when a single-direction template encounters the opposite direction word.
  static TemplateReading? read(String specJson, String body, {String currency = 'INR'}) {
    final c = _compiled(specJson);
    if (c == null) return null;
    final text = normalizeSpace(body);
    if (c.rule != null) return _readRegex(c, text, currency);
    final a = c.amount.firstMatch(text);
    if (a == null) return null;
    final minor = parseMinor(a.group(1)!, currency);
    if (minor == null || minor <= 0) return null;

    // Resolve direction from the tapped Debit/Credit field (or fallback scan).
    String? matchedDirWord = c.direction?.firstMatch(text)?.group(1)?.trim();
    TxnDirection? resolvedDir = c.spec.classifyDirectionToken(matchedDirWord);
    if (resolvedDir == null) {
      final fallback = _scanDirectionToken(c.spec, text);
      if (fallback != null) {
        matchedDirWord ??= fallback.$1;
        resolvedDir = fallback.$2;
      }
    }
    if (resolvedDir != null && !c.spec.dynamicDirection && resolvedDir != c.spec.direction) {
      // User chose "Only match this direction" and the message has the opposite verb.
      return null;
    }
    final finalDir = resolvedDir ?? c.spec.direction;

    String? merchant = c.merchant?.firstMatch(text)?.group(1);
    merchant = merchant?.replaceAll(RegExp(r'[\s.,;:\-]+$'), '').trim();
    var account = c.account?.firstMatch(text)?.group(1);
    if (account != null && account.length > 4) account = account.substring(account.length - 4);
    return TemplateReading(
      amountMinor: minor,
      direction: finalDir,
      matchedDirectionToken: matchedDirWord,
      merchant: merchant == null || merchant.isEmpty ? null : merchant,
      account: account,
      reference: c.reference?.firstMatch(text)?.group(1),
      balanceMinor: _balanceOf(c.balance?.firstMatch(text)?.group(1), currency),
    );
  }

  /// Scans [text] for known debit/credit tokens (ignoring balance Cr/Dr and card types).
  static (String, TxnDirection)? _scanDirectionToken(TemplateSpec spec, String text) {
    final cleaned = text
        .replaceAll(RegExp(r'credit card|debit card|credit limit|cr\.? card|dr\.? card', caseSensitive: false), ' ')
        .replaceAll(
          RegExp(
            r'\b(?:avl|avail|available|clear|closing|current|total|net|updated|cl)?\.?\s*bal(?:ance)?\b[^.;\n]{0,35}?\b(?:cr|dr)\b\.?',
            caseSensitive: false,
          ),
          ' ',
        );
    for (final tok in tokenizeBody(cleaned)) {
      final dir = spec.classifyDirectionToken(tok.text);
      if (dir != null) return (tok.text, dir);
    }
    return null;
  }

  static int? _balanceOf(String? raw, String currency) {
    if (raw == null) return null;
    final v = parseMinor(raw.replaceAll(RegExp(r'[.,]+$'), ''), currency);
    return v == null || v < 0 ? null : v;
  }

  static TemplateReading? _readRegex(_Compiled c, String text, String currency) {
    final m = c.rule!.firstMatch(text);
    if (m == null) return null;
    String? group(String name) {
      if (m.groupNames.contains(name)) return m.namedGroup(name);
      final i = c.spec.groups?[name];
      return i != null && i >= 0 && i <= m.groupCount ? m.group(i) : null;
    }

    final rawAmount = group('amount')?.replaceAll(RegExp(r'[^\d.,]'), '');
    if (rawAmount == null || rawAmount.isEmpty) return null;
    final minor = parseMinor(rawAmount, currency);
    if (minor == null || minor <= 0) return null;

    final rawType = (group('type') ?? group('direction'))?.trim();
    final regexDir = c.spec.classifyDirectionToken(rawType);
    if (regexDir != null && !c.spec.dynamicDirection && regexDir != c.spec.direction) {
      return null;
    }

    var merchant = group('merchant')?.replaceAll(RegExp(r'[\s.,;:\-]+$'), '').trim();
    if (merchant != null && merchant.isEmpty) merchant = null;
    var account = group('account')?.replaceAll(RegExp(r'\D'), '');
    if (account != null && account.length > 4) account = account.substring(account.length - 4);
    if (account != null && account.length < 3) account = null;
    final ref = group('reference')?.trim();
    return TemplateReading(
      amountMinor: minor,
      direction: regexDir ?? c.spec.direction,
      matchedDirectionToken: rawType,
      merchant: merchant,
      account: account,
      reference: ref == null || ref.isEmpty ? null : ref,
      balanceMinor: _balanceOf(group('balance')?.replaceAll(RegExp(r'[^\d.,]'), ''), currency),
    );
  }

  /// Where [specJson] finds each field in [body] (space-normalised), so the
  /// editor can show a saved template's selections again.
  static ({Sel? amount, Sel? direction, Sel? merchant, Sel? account, Sel? reference, Sel? balance}) locate(
    String specJson,
    String body,
  ) {
    final c = _compiled(specJson);
    if (c == null || c.rule != null) {
      return (amount: null, direction: null, merchant: null, account: null, reference: null, balance: null);
    }
    final text = normalizeSpace(body);
    Sel? find(RegExp? r) {
      final m = r?.firstMatch(text);
      final g = m?.group(1);
      // Every pattern is "context + capture (+ lookahead)", so the capture
      // ends where the match does.
      if (m == null || g == null) return null;
      return Sel(m.end - g.length, m.end);
    }

    return (
      amount: find(c.amount),
      direction: find(c.direction),
      merchant: find(c.merchant),
      account: find(c.account),
      reference: find(c.reference),
      balance: find(c.balance),
    );
  }

  /// "1,234.50" → 123450 in [currency]'s minor units; null if unreadable.
  static int? parseMinor(String s, String currency) {
    final clean = s.replaceAll(',', '');
    final parts = clean.split('.');
    if (parts.length > 2 || parts[0].isEmpty) return null;
    final d = currencyDigits(currency);
    final whole = int.tryParse(parts[0]);
    if (whole == null) return null;
    var frac = parts.length == 2 ? parts[1] : '';
    frac = frac.length > d ? frac.substring(0, d) : frac.padRight(d, '0');
    final f = d == 0 ? 0 : int.tryParse(frac);
    if (f == null) return null;
    return whole * math.pow(10, d).toInt() + f;
  }

  /// True when [template] applies to a message from [sender].
  static bool senderMatches(String? pattern, String sender) {
    if (pattern == null || pattern.trim().isEmpty) return true;
    final want = pattern.trim().toUpperCase();
    return sender.trim().toUpperCase() == want || Senders.parse(sender).header == want;
  }

  /// Short sender header for display / matching (`VM-HDFCBK-S` → `HDFCBK`).
  static String headerOf(String sender) => Senders.parse(sender).header;

  /// Parses [input] with [t], or returns null when it doesn't apply.
  static Parsed? tryParse(ParserTemplate t, RawInput input, {String home = 'INR'}) {
    if (!senderMatches(t.senderPattern, input.sender)) return null;
    final r = read(t.specJson, input.body, currency: home);
    if (r == null) return null;
    final spec = _compiled(t.specJson)!.spec;
    final lower = input.body.toLowerCase();
    final mode = lower.contains('upi')
        ? PaymentMode.upi
        : RegExp(r'\bcard\b').hasMatch(lower)
        ? PaymentMode.card
        : lower.contains('neft')
        ? PaymentMode.neft
        : lower.contains('imps')
        ? PaymentMode.imps
        : lower.contains('rtgs')
        ? PaymentMode.rtgs
        : lower.contains('atm')
        ? PaymentMode.atm
        : PaymentMode.other;
    return Parsed(
      ParsedTxn(
        amountMinor: r.amountMinor,
        currency: home,
        direction: r.direction ?? spec.direction,
        occurredAt: input.receivedAt,
        mode: mode,
        // The user taught this format, so trust it.
        confidence: 0.95,
        merchant: r.merchant,
        accountHint: r.account,
        reference: r.reference,
        institution: Senders.parse(input.sender).institution,
        transferHint: spec.transfer,
      ),
    );
  }

  // ---------------------------------------------------------- suggestions

  /// Best guesses for the editor so most messages need only a couple of taps.
  static ({
    TxnDirection direction,
    Sel? amount,
    Sel? directionSel,
    Sel? account,
    Sel? reference,
    Sel? balance,
  }) suggest(String body) {
    final lower = body.toLowerCase();
    Sel? amount;
    for (final m in RegExp(r'(?:rs\.?|inr|₹|usd|eur|gbp|aed|\$|€|£)\s*(\d[\d,]*(?:\.\d+)?)', caseSensitive: false).allMatches(body)) {
      final ctx = lower.substring(math.max(0, m.start - 16), m.start);
      if (RegExp(r'bal|avl|limit|lmt').hasMatch(ctx)) continue;
      amount = Sel(m.end - m.group(1)!.length, m.end);
      break;
    }
    amount ??= () {
      final n = RegExp(r'\d[\d,]*(?:\.\d+)?').firstMatch(body);
      return n == null ? null : Sel(n.start, n.end);
    }();

    // Find the closing balance ("Avl Bal Rs. 12,345.00") if present.
    Sel? balance;
    final balMatch = RegExp(
      r'(?:avl|avail|available|closing|clear|current|updated)?\.?\s*bal(?:ance)?\s*(?:is|of|:|-|=)?\s*(?:rs\.?|inr|₹|\$)?\s*(\d[\d,]*(?:\.\d+)?)',
      caseSensitive: false,
    ).firstMatch(body);
    if (balMatch != null && (amount == null || balMatch.start >= amount.end || balMatch.end <= amount.start)) {
      balance = Sel(balMatch.end - balMatch.group(1)!.length, balMatch.end);
    }

    // Find the Debited / Credited / Dr / Cr word in the message (ignoring "credit card" and balance "Cr").
    Sel? directionSel;
    var guessedDirection = TxnDirection.debit;
    final dirRegex = RegExp(
      r'\b(debited|credited|deducted|withdrawn|spent|paid|sent|received|deposited|refunded|refund|reversed|dr\.?|cr\.?)\b',
      caseSensitive: false,
    );
    for (final m in dirRegex.allMatches(body)) {
      final word = m.group(1)!.toLowerCase().replaceAll('.', '');
      final after = lower.substring(m.end, math.min(lower.length, m.end + 10));
      final before = lower.substring(math.max(0, m.start - 25), m.start);
      // Skip "credit card" / "debit card" / "credit limit"
      if ((word == 'credit' || word == 'debit' || word == 'cr' || word == 'dr') &&
          RegExp(r'^\s*(?:card|limit)\b').hasMatch(after)) {
        continue;
      }
      // Skip balance suffix "Avl Bal Rs 500 Cr"
      if ((word == 'cr' || word == 'dr') && RegExp(r'\bbal(?:ance)?\b').hasMatch(before)) {
        continue;
      }
      // Skip Doctor title "Dr. Name"
      if (word == 'dr' && RegExp(r'\b(?:to|from|at|by)\s+$').hasMatch(before)) {
        continue;
      }
      directionSel = Sel(m.start, m.end);
      guessedDirection = const {'credited', 'received', 'deposited', 'refunded', 'refund', 'reversed', 'cr'}.contains(word)
          ? TxnDirection.credit
          : TxnDirection.debit;
      break;
    }

    final acc = RegExp(
      r'(?:a/?c|acct|account|card)\s*(?:no\.?|number)?\s*(?:ending(?:\s*(?:with|in))?)?\W{0,6}?[x*]*\s*(\d{3,6})\b',
      caseSensitive: false,
    ).firstMatch(body);
    final ref = RegExp(r'(?:ref(?:erence)?|rrn|utr|txn)\D{0,12}(\d{8,})', caseSensitive: false).firstMatch(body);
    return (
      direction: guessedDirection,
      amount: amount,
      directionSel: directionSel,
      account: acc == null ? null : Sel(acc.end - acc.group(1)!.length, acc.end),
      reference: ref == null ? null : Sel(ref.end - ref.group(1)!.length, ref.end),
      balance: balance,
    );
  }
}
