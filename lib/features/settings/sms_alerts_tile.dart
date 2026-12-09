import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/icons.dart';
import '../../providers.dart';

/// Controls live SMS pickup ("Add transactions instantly"); system alerts
/// live in Settings → Notifications.
class SmsAlertsTile extends ConsumerWidget {
  const SmsAlertsTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final instant = ref.watch(smsAlertsProvider);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: SwitchListTile(
        contentPadding: EdgeInsets.zero,
        secondary: const Icon(PhosphorIconsRegular.lightning),
        title: const Text('Add transactions instantly'),
        subtitle: const Text(
          'New bank SMS are read and added the moment they arrive, even when Pckt is closed. '
          'Off: they are added the next time you open the app.',
        ),
        value: instant,
        onChanged: (v) => ref.read(smsAlertsProvider.notifier).set(v),
      ),
    );
  }
}
