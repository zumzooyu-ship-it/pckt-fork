import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/db/database.dart';
import '../data/db/extras.dart';
import 'format.dart';
import 'notifications.dart';

abstract final class TxnNotifyPrefs {
  /// "Tell me when a transaction is picked up and added" (default on).
  static const added = 'notify.txnAdded';
}

/// Posts a notification for every transaction the app adds by itself from a
/// bank SMS / email: expense, income or transfer.
///
/// Only recent transactions (last 3 days) are announced, so importing six
/// months of history never floods the shade, and more than three at once
/// collapse into one summary.
class TxnAddedNotifier {
  TxnAddedNotifier({required this.db, required this.notifications, required this.prefs});

  final AppDatabase db;
  final LocalNotifications notifications;
  final SharedPreferences prefs;

  static const idBase = 8000000;

  bool get enabled => prefs.getBool(TxnNotifyPrefs.added) ?? true;

  static String _account(Account? a) => a == null
      ? ''
      : a.last4 == null || a.last4!.isEmpty
      ? a.name
      : '${a.name} ••${a.last4}';

  Future<void> notify(List<int> ids, {DateTime? now}) async {
    if (!enabled || ids.isEmpty) return;
    try {
      final cutoff = (now ?? DateTime.now()).subtract(const Duration(days: 3));
      final accounts = {for (final a in await db.allAccounts()) a.id: a};
      final categories = {for (final c in await db.allCategories()) c.id: c.name};
      final txns = <Transaction>[];
      for (final id in ids) {
        final t = await db.txnById(id);
        if (t != null && t.occurredAt.isAfter(cutoff)) txns.add(t);
      }
      // A transfer is two legs but one event.
      final skip = <int>{};
      final items = <Transaction>[];
      for (final t in txns) {
        if (skip.contains(t.id)) continue;
        if (t.isTransfer && t.transferPairId != null) skip.add(t.transferPairId!);
        items.add(t);
      }
      if (items.isEmpty) return;

      if (items.length > 3) {
        var spent = 0, received = 0;
        for (final t in items) {
          final a = t.homeMinor;
          if (t.isTransfer || a == null) continue;
          t.direction == TxnDirection.debit ? spent += a : received += a;
        }
        await notifications.showTxnAdded(
          id: idBase,
          title: '${items.length} transactions added',
          body: [
            if (spent > 0) 'Spent ${money(spent)}',
            if (received > 0) 'Received ${money(received)}',
            if (spent == 0 && received == 0) 'Open Pckt to review them',
          ].join(' · '),
        );
        return;
      }
      for (final t in items) {
        final amount = money(t.amountMinor, currency: t.currency, forceDecimals: true);
        final String title;
        final String body;
        if (t.isTransfer) {
          title = 'Transfer added · $amount';
          final partner = t.transferPairId == null ? null : await db.txnById(t.transferPairId!);
          final mine = _account(accounts[t.accountId]);
          final theirs = _account(partner == null ? null : accounts[partner.accountId]);
          if (partner != null && mine.isNotEmpty && theirs.isNotEmpty) {
            body = t.direction == TxnDirection.debit ? '$mine → $theirs' : '$theirs → $mine';
          } else {
            body = [
              t.merchant ?? (t.direction == TxnDirection.debit ? 'Sent to your account' : 'Received from your account'),
              mine,
            ].where((s) => s.isNotEmpty).join(' · ');
          }
        } else if (t.direction == TxnDirection.debit) {
          title = 'Expense added · $amount';
          body = [
            t.merchant ?? t.counterparty ?? 'Payment',
            _account(accounts[t.accountId]),
            categories[t.categoryId],
          ].where((s) => s != null && s.isNotEmpty).join(' · ');
        } else {
          title = 'Income added · $amount';
          body = [
            t.merchant ?? t.counterparty ?? 'Money received',
            _account(accounts[t.accountId]),
            categories[t.categoryId],
          ].where((s) => s != null && s.isNotEmpty).join(' · ');
        }
        await notifications.showTxnAdded(id: idBase + 1 + (t.id % 900000), title: title, body: body);
      }
    } catch (e, st) {
      debugPrint('Transaction notification failed: $e\n$st');
    }
  }
}
