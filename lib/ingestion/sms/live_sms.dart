import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/budgets/budget_providers.dart';
import '../../providers.dart';

/// An SMS the native receiver (SmsAlertReceiver.kt) saw arrive. Used only to
/// know *what to wait for* in the inbox: the transaction itself is always
/// read from the inbox, so it has the same id as every later scan and can never
/// be added twice.
class LiveSmsHint {
  const LiveSmsHint({required this.sender, required this.body, required this.at});

  final String sender;
  final String body;
  final DateTime at;

  /// Whitespace-insensitive form, so a message matches however the inbox
  /// stores its line breaks.
  String get key => normalize(body);

  static String normalize(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

  static List<LiveSmsHint> fromArguments(Object? args) {
    final list = args is Map ? args['messages'] : args;
    if (list is! List) return const [];
    return [
      for (final m in list)
        if (m is Map && m['body'] is String)
          LiveSmsHint(
            sender: (m['sender'] as String?) ?? '',
            body: m['body']! as String,
            at: DateTime.fromMillisecondsSinceEpoch((m['at'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch),
          ),
    ];
  }
}

/// Native -> Dart bridge for a message that arrives while the app process is
/// alive (see SmsBackgroundIngest.kt). [handler] reads, parses and stores it.
abstract final class LiveSms {
  static const _channel = MethodChannel('pckt/live');

  static void bind(Future<void> Function(List<LiveSmsHint> hints) handler) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'drain') await handler(LiveSmsHint.fromArguments(call.arguments));
      return null;
    });
  }

  static void unbind() => _channel.setMethodCallHandler(null);
}

/// Body of the headless entry point `smsBackgroundMain` (lib/main.dart): the
/// app is closed, the OS woke us for a bank SMS. Runs the normal ingestion
/// pipeline once, which posts the "Expense added" notification, then reports
/// back so the native side can shut the engine down.
Future<void> runSmsBackground() async {
  WidgetsFlutterBinding.ensureInitialized();
  const bg = MethodChannel('pckt/bg');
  ProviderContainer? container;
  try {
    final raw = await bg.invokeMethod<Object?>('takePending');
    final hints = LiveSmsHint.fromArguments(raw);
    final prefs = await SharedPreferences.getInstance();
    container = ProviderContainer(overrides: [prefsProvider.overrideWithValue(prefs)]);
    final report = await container.read(smsSyncProvider.notifier).pickupLive(hints);
    // Budget alerts normally fire from the open app; a transaction added in
    // the background can cross 80% / 100% of a budget too.
    if (report != null && report.added > 0) {
      await container.read(budgetAlertsProvider.notifier).check();
    }
  } catch (e, st) {
    debugPrint('Background SMS ingest failed: $e\n$st');
  } finally {
    // Wait for SQLCipher to flush and close before the native engine tears down.
    if (container != null) {
      try {
        await container.read(databaseProvider).close();
      } catch (_) {}
      container.dispose();
    }
    try {
      await bg.invokeMethod<void>('done');
    } catch (_) {}
  }
}
