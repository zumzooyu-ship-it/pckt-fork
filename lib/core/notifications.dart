import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Thin wrapper over flutter_local_notifications. Android only for now;
/// every call is a safe no-op elsewhere (and in tests).
class LocalNotifications {
  LocalNotifications();

  FlutterLocalNotificationsPlugin? _plugin;
  Future<bool>? _ready;

  static const _budgetChannel = AndroidNotificationDetails(
    'budget_alerts',
    'Budget alerts',
    channelDescription: 'When a monthly budget reaches 80% or is exceeded',
    importance: Importance.high,
    priority: Priority.high,
    category: AndroidNotificationCategory.reminder,
  );

  bool get isSupported => !kIsWeb && Platform.isAndroid;

  static final _taps = StreamController<String>.broadcast();

  /// Payloads (`activity`, `budgets`, `bills`) of notifications the user taps
  /// while the app is running.
  static Stream<String> get taps => _taps.stream;

  /// The payload of the notification that launched the app from a closed
  /// state, if any.
  Future<String?> launchPayload() async {
    if (!await _init()) return null;
    try {
      final d = await _plugin!.getNotificationAppLaunchDetails();
      if (d != null && d.didNotificationLaunchApp) return d.notificationResponse?.payload;
    } catch (e) {
      debugPrint('Launch details unavailable: $e');
    }
    return null;
  }

  bool _tzInitialized = false;

  Future<bool> _init() => _ready ??= () async {
    if (!isSupported) return false;
    try {
      if (!_tzInitialized) {
        tzdata.initializeTimeZones();
        _tzInitialized = true;
      }
      final plugin = _plugin ??= FlutterLocalNotificationsPlugin();
      final ok = await plugin.initialize(
        settings: const InitializationSettings(android: AndroidInitializationSettings('@drawable/ic_stat_pckt')),
        onDidReceiveNotificationResponse: (r) {
          final p = r.payload;
          if (p != null && p.isNotEmpty) _taps.add(p);
        },
      );
      return ok ?? false;
    } catch (e) {
      debugPrint('Notifications unavailable: $e');
      return false;
    }
  }();

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin?.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  /// Asks for POST_NOTIFICATIONS on Android 13+. True if granted.
  Future<bool> requestPermission() async {
    if (!await _init()) return false;
    try {
      return await _android?.requestNotificationsPermission() ?? false;
    } catch (e) {
      debugPrint('Notification permission request failed: $e');
      return false;
    }
  }

  Future<bool> areEnabled() async {
    if (!await _init()) return false;
    try {
      return await _android?.areNotificationsEnabled() ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> showBudgetAlert({required int id, required String title, required String body}) async {
    if (!await _init()) return;
    try {
      await _plugin!.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(android: _budgetChannel),
        payload: 'budgets',
      );
    } catch (e) {
      debugPrint('Showing notification failed: $e');
    }
  }

  static const _txnChannel = AndroidNotificationDetails(
    'txn_added',
    'Transactions added',
    channelDescription: 'When an expense, income or transfer is picked up from a message and added',
    importance: Importance.defaultImportance,
    priority: Priority.defaultPriority,
    category: AndroidNotificationCategory.status,
  );

  /// "Expense added · ₹250" — a transaction the app added by itself.
  Future<void> showTxnAdded({required int id, required String title, required String body}) async {
    if (!await _init()) return;
    try {
      await _plugin!.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(android: _txnChannel),
        payload: 'activity',
      );
    } catch (e) {
      debugPrint('Showing notification failed: $e');
    }
  }

  static const _billChannel = AndroidNotificationDetails(
    'bill_reminders',
    'Bill & subscription reminders',
    channelDescription: 'Before and on the due date of bills and subscriptions you added',
    importance: Importance.high,
    priority: Priority.high,
    category: AndroidNotificationCategory.reminder,
  );

  /// Bill reminder ids live in this range so they can be told apart from
  /// budget alerts when re-arming.
  static const billIdBase = 7000000;

  /// Replaces every scheduled bill reminder with [items]. Uses inexact
  /// alarms (no special permission; may fire a few minutes late in Doze).
  Future<void> rescheduleBills(List<({int id, String title, String body, DateTime at, String payload})> items) async {
    if (!await _init()) return;
    try {
      final plugin = _plugin!;
      for (final p in await plugin.pendingNotificationRequests()) {
        if (p.id >= billIdBase) await plugin.cancel(id: p.id);
      }
      for (final i in items) {
        await plugin.zonedSchedule(
          id: i.id,
          scheduledDate: tz.TZDateTime.from(i.at, tz.UTC),
          notificationDetails: const NotificationDetails(android: _billChannel),
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          title: i.title,
          body: i.body,
          payload: i.payload,
        );
      }
    } catch (e) {
      debugPrint('Scheduling bill reminders failed: $e');
    }
  }
}
