import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/icons.dart';

import '../../ingestion/email/email_sync.dart';
import '../../core/notifications.dart';
import '../../ingestion/ingestion_service.dart';
import '../../ingestion/sms/live_sms.dart';
import '../../llm/llm_providers.dart';
import '../../providers.dart';
import '../../data/backup/auto_backup.dart';
import '../activity/add_transaction_sheet.dart';
import 'share_outcome.dart';
import '../budgets/budget_providers.dart';

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key, required this.shell});

  final StatefulNavigationShell shell;

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  late final AppLifecycleListener _lifecycle;
  StreamSubscription<String>? _taps;

  @override
  void initState() {
    super.initState();
    // Pick up only newly received SMS (and email) when the app comes to the
    // foreground. Historical periods are only scanned when the user presses Scan.
    _lifecycle = AppLifecycleListener(onResume: _sync);
    // A bank SMS that arrives while the app is open or in the background is
    // added right away (SmsAlertReceiver -> SmsBackgroundIngest -> here).
    LiveSms.bind(_onLiveSms);
    // Tapping "Expense added" / a bill reminder / a budget alert opens that screen.
    _taps = LocalNotifications.taps.listen(_openFromNotification);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final launched = await ref.read(txnNotificationsProvider).launchPayload();
      if (launched != null) _openFromNotification(launched);
      await _sync();
      await ref.read(smsAlertsProvider.notifier).ensurePermission();
    });
  }

  void _openFromNotification(String payload) {
    if (!mounted) return;
    final router = GoRouter.of(context);
    final current = router.routerDelegate.currentConfiguration.uri.path;
    if (payload == 'activity') {
      router.go('/activity');
      return;
    }
    if (payload == 'budgets') {
      if (current != '/budgets') router.push('/budgets');
      return;
    }
    if (payload == 'bills') {
      if (current != '/bills') router.push('/bills');
      return;
    }
    if (payload.startsWith('bill:')) {
      final id = int.tryParse(payload.substring(5));
      if (id != null && current != '/bills/$id') {
        router.push('/bills/$id');
      } else if (current != '/bills') {
        router.push('/bills');
      }
    }
  }

  Future<void> _onLiveSms(List<LiveSmsHint> hints) async {
    final report = await ref.read(smsSyncProvider.notifier).pickupLive(hints);
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      _announce(report);
    }
  }

  Future<void> _sync() async {
    // Rows may have been added by the background engine while the app was away.
    final db = ref.read(databaseProvider);
    db.markTablesUpdated(db.allTables);
    await Future.wait([
      ref.read(smsSyncProvider.notifier).pickupIncomingSms().then(_announce),
      ref.read(emailSyncProvider.notifier).syncIfDue().then(_announce),
    ]);
    // Daily backup, after the sync so it includes what was just read.
    await ref.read(autoBackupProvider.notifier).runIfDue();
  }

  void _announce(IngestReport? report) {
    if (!mounted || report == null || report.added + report.merged == 0) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '${report.added} new transaction${report.added == 1 ? '' : 's'}'
          '${report.merged > 0 ? ' · ${report.merged} duplicate${report.merged == 1 ? '' : 's'} merged' : ''}',
        ),
      ),
    );
  }

  @override
  void dispose() {
    _taps?.cancel();
    LiveSms.unbind();
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final index = widget.shell.currentIndex;
    final review = ref.watch(reviewCountProvider).value ?? 0;
    // Keeps the AI jobs alive so they run after each sync.
    ref.listen(aiJobsProvider, (_, _) {});
    // Keeps automatic backups alive (daily + after changes).
    ref.listen(autoBackupProvider, (_, _) {});
    ref.listen(shareIntakeProvider, (_, outcome) {
      if (outcome != null) showShareOutcome(context, outcome);
    });
    // Budget alerts watch the DB, so they fire after syncs, adds and edits.
    ref.listen(budgetAlertsProvider, (_, _) {});
    return Scaffold(
      body: widget.shell,
      floatingActionButton: index <= 1
          ? FloatingActionButton(
              onPressed: () => showAddTransactionSheet(context),
              tooltip: 'Add transaction',
              child: const Icon(PhosphorIconsBold.plus),
            )
          : null,
      bottomNavigationBar: NavigationBar(
        selectedIndex: index,
        onDestinationSelected: (i) => widget.shell.goBranch(i, initialLocation: i == index),
        destinations: [
          const NavigationDestination(
            icon: Icon(PhosphorIconsRegular.house),
            selectedIcon: Icon(PhosphorIconsFill.house),
            label: 'Home',
          ),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: review > 0,
              label: Text('$review'),
              child: const Icon(PhosphorIconsRegular.listBullets),
            ),
            selectedIcon: Badge(
              isLabelVisible: review > 0,
              label: Text('$review'),
              child: const Icon(PhosphorIconsFill.listBullets),
            ),
            label: 'Activity',
          ),
          const NavigationDestination(
            icon: Icon(PhosphorIconsRegular.chartPie),
            selectedIcon: Icon(PhosphorIconsFill.chartPie),
            label: 'Insights',
          ),
          const NavigationDestination(
            icon: Icon(PhosphorIconsRegular.sparkle),
            selectedIcon: Icon(PhosphorIconsFill.sparkle),
            label: 'Ask',
          ),
          const NavigationDestination(
            icon: Icon(PhosphorIconsRegular.gearSix),
            selectedIcon: Icon(PhosphorIconsFill.gearSix),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
}
