import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:go_router/go_router.dart';

import 'core/theme/app_theme.dart';
import 'features/activity/activity_screen.dart';
import 'features/assistant/assistant_screen.dart';
import 'features/bills/bill_detail_screen.dart';
import 'features/bills/bills_screen.dart';
import 'features/budgets/budgets_screen.dart';
import 'features/templates/templates_screen.dart';
import 'features/dashboard/dashboard_screen.dart';
import 'features/insights/insights_screen.dart';
import 'features/lock/app_lock_gate.dart';
import 'features/onboarding/onboarding_screen.dart';
import 'data/db/tables.dart';
import 'features/recurring/recurring_screen.dart';
import 'features/settings/accounts_screen.dart';
import 'features/settings/categories_screen.dart';
import 'features/settings/email_connect_screen.dart';
import 'features/settings/llm_settings_screen.dart';
import 'features/settings/messages_screen.dart';
import 'features/settings/settings_screen.dart';
import 'features/shell/home_shell.dart';
import 'providers.dart';
import 'providers_extra.dart';

final _routerProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    initialLocation: '/',
    redirect: (context, state) {
      final onboarded = ref.read(onboardedProvider);
      if (!onboarded && state.matchedLocation != '/welcome') return '/welcome';
      if (onboarded && state.matchedLocation == '/welcome') return '/';
      return null;
    },
    refreshListenable: _ProviderListenable(ref, onboardedProvider),
    routes: [
      GoRoute(path: '/welcome', builder: (_, _) => const OnboardingScreen()),
      GoRoute(
        path: '/messages',
        builder: (_, s) =>
            MessagesScreen(source: s.uri.queryParameters['source'] == 'email' ? SourceKind.email : SourceKind.sms),
      ),
      GoRoute(path: '/email/connect', builder: (_, _) => const EmailConnectScreen()),
      GoRoute(path: '/llm', builder: (_, _) => const LlmSettingsScreen()),
      GoRoute(path: '/budgets', builder: (_, _) => const BudgetsScreen()),
      GoRoute(path: '/bills', builder: (_, _) => const BillsScreen()),
      GoRoute(
        path: '/bills/:id',
        builder: (_, s) => BillDetailScreen(billId: int.tryParse(s.pathParameters['id'] ?? '') ?? 0),
      ),
      GoRoute(path: '/templates', builder: (_, _) => const TemplatesScreen()),
      GoRoute(path: '/recurring', builder: (_, _) => const RecurringScreen()),
      GoRoute(path: '/settings/accounts', builder: (_, _) => const AccountsScreen()),
      GoRoute(path: '/settings/categories', builder: (_, _) => const CategoriesScreen()),
      StatefulShellRoute.indexedStack(
        builder: (_, _, shell) => HomeShell(shell: shell),
        branches: [
          StatefulShellBranch(
            routes: [GoRoute(path: '/', builder: (_, _) => const DashboardScreen())],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/activity',
                builder: (_, s) => ActivityScreen(
                  initialFilter: s.uri.queryParameters['filter'],
                  initialAccountId: int.tryParse(s.uri.queryParameters['account'] ?? ''),
                  initialCategoryId: int.tryParse(s.uri.queryParameters['category'] ?? ''),
                  initialQuery: s.uri.queryParameters['q'],
                ),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [GoRoute(path: '/insights', builder: (_, _) => const InsightsScreen())],
          ),
          StatefulShellBranch(
            routes: [GoRoute(path: '/ask', builder: (_, _) => const AssistantScreen())],
          ),
          StatefulShellBranch(
            routes: [GoRoute(path: '/settings', builder: (_, _) => const SettingsScreen())],
          ),
        ],
      ),
    ],
  );
});

class _ProviderListenable extends ChangeNotifier {
  _ProviderListenable(Ref ref, ProviderListenable<Object?> provider) {
    ref.listen(provider, (_, _) => notifyListeners());
  }
}

class PcktApp extends ConsumerWidget {
  const PcktApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Loads the home currency before anything formats an amount.
    ref.watch(homeCurrencyProvider);
    // Keeps bill reminders scheduled (re-armed on every start and edit).
    ref.watch(billRemindersProvider);
    return MaterialApp.router(
      title: 'Pckt',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: ref.watch(themeModeProvider),
      routerConfig: ref.watch(_routerProvider),
      // Optional app lock over every route (off by default).
      builder: (context, child) => AppLockGate(child: child ?? const SizedBox.shrink()),
    );
  }
}
