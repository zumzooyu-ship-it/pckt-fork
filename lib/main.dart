import 'dart:async';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart' show FileDownloader;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_edge_ai_litertlm/flutter_edge_ai_litertlm.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'ingestion/share/share_intake.dart';
import 'ingestion/sms/live_sms.dart';
import 'llm/on_device/on_device_client.dart';
import 'providers.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Before runApp: its route observer must precede the router's (iOS links).
  IncomingShares.instance.start();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  final prefs = await SharedPreferences.getInstance();
  // Show the UI first. The on-device AI engine is optional, so it starts in the
  // background and can never block (or crash) app start-up.
  runApp(ProviderScope(overrides: [prefsProvider.overrideWithValue(prefs)], child: const PcktApp()));
  unawaited(_initOnDeviceAi().timeout(const Duration(seconds: 20), onTimeout: () {
    debugPrint('On-device AI init timed out; continuing without it');
  }).catchError((Object e) {
    debugPrint('On-device AI init failed: $e');
  }));
}

/// Entry point of the headless engine SmsAlertReceiver starts when a bank SMS
/// arrives while the app is closed: it adds the transaction and posts the
/// "Expense added" notification (see ingestion/sms/live_sms.dart).
@pragma('vm:entry-point')
Future<void> smsBackgroundMain() => runSmsBackground();

/// Registers the LiteRT-LM engine for on-device Gemma. A failure only
/// disables on-device AI; it must never stop the app from starting.
Future<void> _initOnDeviceAi() async {
  if (!Platform.isAndroid && !Platform.isIOS) return;
  try {
    await FlutterEdgeAi.initialize(inferenceEngines: [const LiteRtLmEngine()]);
    // Keeps a loaded model warm between questions; frees it when idle or on
    // memory pressure.
    OnDeviceClient.runtime.attach();
    // Model downloads start only from Settings, so a download WorkManager
    // revived after the app was killed is an orphan: stop it before it
    // quietly continues (possibly on mobile data).
    await FileDownloader().cancelAll(group: 'smart_downloads');
  } catch (e) {
    debugPrint('On-device AI unavailable: $e');
  }
}
