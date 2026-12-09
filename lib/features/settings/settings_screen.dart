import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/icons.dart';

import '../../core/format.dart';
import '../../core/theme/palette.dart';
import '../../data/db/database.dart';
import '../../ingestion/email/email_sync.dart';
import '../../providers.dart';
import '../../providers_extra.dart';
import 'auto_backup_card.dart';
import '../../ui/widgets.dart';
import 'currency_tile.dart';
import 'data_section.dart';
import '../budgets/budget_providers.dart';
import '../dashboard/scan_period_sheet.dart';
import 'email_source_card.dart';
import 'llm_status_card.dart';
import 'sms_alerts_tile.dart';
import 'security_card.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(themeModeProvider);
    final accounts = ref.watch(accountsProvider).value ?? const <Account>[];

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 12),
              child: Text('Settings', style: context.text.headlineSmall),
            ),
            const SectionHeader('Sources'),
            const _SmsCard(),
            const SizedBox(height: 10),
            const EmailSourceCard(),
            const SizedBox(height: 10),
            const LlmStatusCard(),
            const SizedBox(height: 20),
            const SectionHeader('Money'),
            AppCard(
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
              child: Column(
                children: [
                  const HomeCurrencyTile(),
                  ListTile(
                    leading: const Icon(PhosphorIconsRegular.target),
                    title: const Text('Budgets'),
                    subtitle: const Text('Monthly and per-category limits'),
                    trailing: const Icon(PhosphorIconsBold.caretRight, size: 16),
                    onTap: () => context.push('/budgets'),
                  ),
                  ListTile(
                    leading: const Icon(PhosphorIconsRegular.bellRinging),
                    title: const Text('Bills & subscriptions'),
                    subtitle: const Text('Add manually, get reminded before they are due'),
                    trailing: const Icon(PhosphorIconsBold.caretRight, size: 16),
                    onTap: () => context.push('/bills'),
                  ),
                  ListTile(
                    leading: const Icon(PhosphorIconsRegular.bank),
                    title: const Text('Accounts'),
                    subtitle: Text(
                      accounts.isEmpty
                          ? 'Rename, archive or add cash'
                          : '${accounts.length} account${accounts.length == 1 ? '' : 's'}',
                    ),
                    trailing: const Icon(PhosphorIconsBold.caretRight, size: 16),
                    onTap: () => context.push('/settings/accounts'),
                  ),
                  ListTile(
                    leading: const Icon(PhosphorIconsRegular.tag),
                    title: const Text('Categories'),
                    subtitle: const Text('Add, rename, reorder or delete'),
                    trailing: const Icon(PhosphorIconsBold.caretRight, size: 16),
                    onTap: () => context.push('/settings/categories'),
                  ),
                  ListTile(
                    leading: const Icon(PhosphorIconsRegular.magicWand),
                    title: const Text('Message templates'),
                    subtitle: const Text('Teach Pckt a bank message or Dr/Cr rule'),
                    trailing: const Icon(PhosphorIconsBold.caretRight, size: 16),
                    onTap: () => context.push('/templates'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            const SectionHeader('Notifications'),
            const _NotificationsCard(),
            const SizedBox(height: 20),
            const SectionHeader('Appearance'),
            SegmentedButton<ThemeMode>(
              segments: const [
                ButtonSegment(
                  value: ThemeMode.system,
                  label: Text('System'),
                  icon: Icon(PhosphorIconsRegular.deviceMobile),
                ),
                ButtonSegment(value: ThemeMode.dark, label: Text('Dark'), icon: Icon(PhosphorIconsRegular.moon)),
                ButtonSegment(value: ThemeMode.light, label: Text('Light'), icon: Icon(PhosphorIconsRegular.sun)),
              ],
              selected: {themeMode},
              onSelectionChanged: (s) => ref.read(themeModeProvider.notifier).set(s.first),
            ),
            const SizedBox(height: 20),
            const SectionHeader('Security'),
            const SecurityCard(),
            const SizedBox(height: 20),
            const SectionHeader('Data'),
            AppCard(
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
              child: Column(
                children: [
                  ListTile(
                    leading: const Icon(PhosphorIconsRegular.shieldCheck),
                    title: const Text('Stored only on this phone'),
                    subtitle: const Text('Messages are parsed on-device. Nothing is uploaded.'),
                  ),
                  const DataExportTiles(),
                  const AutoBackupTiles(),
                  ListTile(
                    leading: const Icon(PhosphorIconsRegular.trash, color: Palette.coral),
                    title: const Text('Reset imported data'),
                    subtitle: const Text('Clears transactions & messages; keeps categories and rules'),
                    onTap: () async {
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (c) => AlertDialog(
                          title: const Text('Reset imported data?'),
                          content: const Text(
                            'All transactions and parsed messages will be deleted. '
                            'Past SMS will not be re-imported automatically unless you press Scan.',
                          ),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                            TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Reset')),
                          ],
                        ),
                      );
                      if (ok == true) {
                        final nowMillis = DateTime.now().millisecondsSinceEpoch;
                        await ref.read(databaseProvider).resetImported();
                        final prefs = ref.read(prefsProvider);
                        await prefs.setInt(PrefKeys.smsLastSync, nowMillis);
                        await prefs.setInt(EmailPrefKeys.lastSync, nowMillis);
                        await prefs.remove(PrefKeys.smsPendingRealtime);
                      }
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SmsCard extends ConsumerWidget {
  const _SmsCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sync = ref.watch(smsSyncProvider);
    final stats = ref.watch(smsStatsProvider).value ?? const {};
    final ctrl = ref.read(smsSyncProvider.notifier);
    final supported = ref.read(smsSourceProvider).isSupported;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Palette.mint.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Icon(PhosphorIconsFill.chatText, color: Palette.mint),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('SMS', style: context.text.titleMedium),
                    Text(
                      !supported
                          ? 'Not available on iOS'
                          : !sync.enabled
                          ? 'Not connected'
                          : sync.running
                          ? 'Syncing…'
                          : sync.lastSync == null
                          ? 'Connected · listening for new SMS'
                          : 'Listening for new SMS · last check ${relativeTime(sync.lastSync!)}',
                      style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              if (sync.enabled) Switch(value: true, onChanged: (_) => ctrl.disconnect()),
            ],
          ),
          if (sync.error != null) ...[
            const SizedBox(height: 10),
            Text(sync.error!, style: context.text.bodySmall?.copyWith(color: Palette.coral)),
          ],
          if (stats.isNotEmpty) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                InfoPill(
                  icon: PhosphorIconsBold.checkCircle,
                  label: '${stats[ParseStatus.parsed] ?? 0} parsed',
                  color: Palette.mint,
                ),
                InfoPill(icon: PhosphorIconsBold.gitMerge, label: '${stats[ParseStatus.merged] ?? 0} merged'),
                InfoPill(icon: PhosphorIconsBold.eyeSlash, label: '${stats[ParseStatus.ignored] ?? 0} ignored'),
                if ((stats[ParseStatus.pendingLlm] ?? 0) > 0)
                  InfoPill(
                    icon: PhosphorIconsBold.question,
                    label: '${stats[ParseStatus.pendingLlm]} unreadable',
                    color: Palette.amber,
                  ),
              ],
            ),
          ],
          if (supported && sync.enabled) ...[
            const SizedBox(height: 12),
            Text(
              'New bank SMS are added automatically (see below). Use Scan period below, or Scan on Home, to read past messages.',
              style: context.text.bodySmall?.copyWith(color: context.colors.onSurfaceVariant),
            ),
          ],
          if (supported && sync.enabled) const SmsAlertsTile(),
          const SizedBox(height: 14),
          if (supported)
            Row(
              children: [
                if (!sync.enabled)
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                      onPressed: () => _pickRangeAndConnect(context, ref),
                      child: const Text('Connect'),
                    ),
                  )
                else ...[
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => context.push('/templates'),
                      icon: const Icon(PhosphorIconsRegular.magicWand, size: 18),
                      label: const Text('Teach Pckt'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => context.push('/messages'),
                      icon: const Icon(PhosphorIconsBold.listMagnifyingGlass, size: 18),
                      label: const Text('Inspect'),
                    ),
                  ),
                ],
              ],
            ),
          if (supported && sync.enabled) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: sync.running ? null : () => showScanPeriodSheet(context, ref),
                    icon: const Icon(PhosphorIconsBold.calendarBlank, size: 18),
                    label: const Text('Scan period manually'),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// 0 = every message on the phone; -1 = from now on (no historical scan).
Future<int?> _pickRange(BuildContext context, {required String title, int? current}) => showModalBottomSheet<int>(
  context: context,
  builder: (c) => SafeArea(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(title, style: c.text.titleMedium),
        ),
        const SizedBox(height: 8),
        for (final m in const [-1, 1, 3, 6, 12, 24, 0])
          ListTile(
            leading: const Icon(PhosphorIconsRegular.clockCounterClockwise),
            title: Text(
              m < 0
                  ? 'From now on (do not scan past SMS)'
                  : m == 0
                  ? 'All messages'
                  : m == 1
                  ? 'Last month'
                  : m == 12
                  ? 'Last year'
                  : m == 24
                  ? 'Last 2 years'
                  : 'Last $m months',
            ),
            trailing: current == m ? const Icon(PhosphorIconsBold.check) : null,
            onTap: () => Navigator.pop(c, m),
          ),
        const SizedBox(height: 8),
      ],
    ),
  ),
);

Future<void> _pickRangeAndConnect(BuildContext context, WidgetRef ref) async {
  final months = await _pickRange(context, title: 'Import history from');
  if (months != null) await ref.read(smsSyncProvider.notifier).connect(months: months);
}

class _NotificationsCard extends ConsumerStatefulWidget {
  const _NotificationsCard();

  @override
  ConsumerState<_NotificationsCard> createState() => _NotificationsCardState();
}

class _NotificationsCardState extends ConsumerState<_NotificationsCard> {
  Future<bool>? _allowed;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  void _refresh() {
    final n = ref.read(txnNotificationsProvider);
    _allowed = n.isSupported ? n.areEnabled() : Future.value(true);
  }

  @override
  Widget build(BuildContext context) {
    final txnAlerts = ref.watch(txnAddedAlertsProvider);
    final budgetAlerts = ref.watch(budgetAlertsProvider);
    final billReminders = ref.watch(billRemindersEnabledProvider);
    final billHour = ref.watch(billReminderHourProvider);
    final timeText = TimeOfDay(hour: billHour, minute: 0).format(context);

    return AppCard(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
      child: Column(
        children: [
          FutureBuilder<bool>(
            future: _allowed,
            builder: (context, snap) {
              if (snap.data != false) return const SizedBox.shrink();
              return Container(
                margin: const EdgeInsets.fromLTRB(8, 6, 8, 4),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: Palette.amber.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  children: [
                    const Icon(PhosphorIconsFill.warningCircle, color: Palette.amber, size: 20),
                    const SizedBox(width: 10),
                    const Expanded(child: Text('Notifications are turned off for Pckt in Android settings.')),
                    TextButton(
                      onPressed: () async {
                        await ref.read(txnNotificationsProvider).requestPermission();
                        if (mounted) setState(_refresh);
                      },
                      child: const Text('Allow'),
                    ),
                  ],
                ),
              );
            },
          ),
          SwitchListTile(
            secondary: const Icon(PhosphorIconsRegular.checkCircle),
            title: const Text('Transaction added alerts'),
            subtitle: const Text('Notify when an expense, income or transfer is picked up automatically'),
            value: txnAlerts,
            onChanged: (v) async {
              await ref.read(txnAddedAlertsProvider.notifier).set(v);
              if (mounted) setState(_refresh);
            },
          ),
          SwitchListTile(
            secondary: const Icon(PhosphorIconsRegular.target),
            title: const Text('Budget alerts'),
            subtitle: const Text('Notify at 80% and 100% of a monthly limit'),
            value: budgetAlerts,
            onChanged: (v) async {
              await ref.read(budgetAlertsProvider.notifier).setEnabled(v);
              if (mounted) setState(_refresh);
            },
          ),
          SwitchListTile(
            secondary: const Icon(PhosphorIconsRegular.bellRinging),
            title: const Text('Bill & subscription reminders'),
            subtitle: const Text('Remind ahead of time and on the due date'),
            value: billReminders,
            onChanged: (v) async {
              await ref.read(billRemindersEnabledProvider.notifier).set(v);
              if (mounted) setState(_refresh);
            },
          ),
          if (billReminders)
            ListTile(
              leading: const Icon(PhosphorIconsRegular.clock),
              title: const Text('Bill reminder time'),
              subtitle: Text('Around $timeText local time'),
              trailing: const Icon(PhosphorIconsBold.caretRight, size: 16),
              onTap: () async {
                final picked = await showTimePicker(
                  context: context,
                  initialTime: TimeOfDay(hour: billHour, minute: 0),
                );
                if (picked != null) {
                  await ref.read(billReminderHourProvider.notifier).setHour(picked.hour);
                }
              },
            ),
        ],
      ),
    );
  }
}
