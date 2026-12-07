import '../features/call/presentation/call_host.dart';
import '../core/localization/app_localization.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_native_splash/flutter_native_splash.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme/app_layout_settings_controller.dart';
import '../core/theme/app_theme.dart';
import '../core/theme/chat_appearance_controller.dart';
import '../core/theme/font_scale_controller.dart';
import '../core/theme/overscroll_style_controller.dart';
import '../core/theme/theme_mode_controller.dart';
import '../core/floating_window/floating_window.dart';
import '../core/widgets/app_scroll_behavior.dart';
import '../core/realtime/network_connectivity_coordinator.dart';
import '../features/auth/application/auth_controller.dart';
import '../features/session/application/realtime_sync_coordinator.dart';
import '../features/session/application/presence_heartbeat_coordinator.dart';
import '../features/session/application/friend_presence_store.dart';
import '../features/session/application/active_chat_registry.dart';
import '../features/session/application/message_alert_settings.dart';
import '../features/social/application/social_notifications_controller.dart';
import '../features/social/application/social_identity_controller.dart';
import '../core/services/window_service.dart';
import 'application_providers.dart';
import 'app_navigation.dart';
import 'router/app_router.dart';

class GotoImApp extends ConsumerStatefulWidget {
  const GotoImApp({super.key});

  @override
  ConsumerState<GotoImApp> createState() => _GotoImAppState();
}

class _GotoImAppState extends ConsumerState<GotoImApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      FlutterNativeSplash.remove();
    });
    unawaited(ref.read(messageAlertSettingsProvider).initialize());
    ref.listenManual<RealtimeSyncCoordinator>(
      realtimeSyncCoordinatorProvider,
      (_, coordinator) => coordinator.start(),
      fireImmediately: true,
    );
    ref.read(presenceHeartbeatCoordinatorProvider).start();
    ref.read(friendPresenceStoreProvider).start();
    ref.read(networkConnectivityCoordinatorProvider).start();
    // Device registration is independent of user login and uses a dedicated
    // client-credentials token. A failed registration must never block startup.
    Future<void>.microtask(() async {
      try {
        await ref.read(deviceRegistrationApiProvider).register();
      } catch (_) {}
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        ref.read(authControllerProvider).status == AuthStatus.authenticated) {
      unawaited(ref.read(realtimeSyncCoordinatorProvider).syncCurrentOwner());
    }
    ref.read(activeChatRegistryProvider).updateLifecycle(state);
    ref
        .read(networkConnectivityCoordinatorProvider)
        .handleAppLifecycleState(state);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      socialIdentityProvider.select(
        (state) => (state.chatObjectId, state.name, state.actor?.id),
      ),
      (previous, next) {
        if (previous == null || previous == next) return;
        final windows = ref.read(windowServiceProvider);
        if (windows is DefaultWindowService) {
          unawaited(
            windows.broadcastToAllSubWindows('social_identity_changed', {
              'chatObjectId': next.$1,
              'chatObjectName': next.$2,
              'actorId': next.$3,
            }),
          );
        }
      },
    );
    ref.listen<int>(
      socialNotificationsProvider.select((state) => state.newMessageVersion),
      (previous, next) {
        if (previous == null ||
            next <= previous ||
            !ref.read(messageAlertSettingsProvider).notificationsEnabled) {
          return;
        }
        rootScaffoldMessengerKey.currentState?.showSnackBar(
          SnackBar(
            content: const Text('Social 有新的社交通知'),
            action: SnackBarAction(
              label: '查看',
              onPressed:
                  () => ref
                      .read(windowServiceProvider)
                      .openSocial(initialPath: '/social/notifications'),
            ),
          ),
        );
      },
    );
    final themeMode = ref.watch(themeModeProvider);
    final overscrollStyle = ref.watch(overscrollStyleProvider);
    final fontScale = ref.watch(fontScaleProvider);
    final chatAppearance = ref.watch(chatAppearanceProvider);
    final layoutSettings = ref.watch(appLayoutSettingsProvider);

    return MaterialApp.router(
      locale: AppLocalization.locale,
      supportedLocales: AppLocalization.supportedLocales,
      localizationsDelegates: AppLocalization.delegates,
      title: 'Goto IM',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme(
        chatAppearance: chatAppearance,
        layoutSettings: layoutSettings,
      ),
      darkTheme: AppTheme.darkTheme(
        chatAppearance: chatAppearance,
        layoutSettings: layoutSettings,
      ),
      themeMode: themeMode,
      scrollBehavior: AppScrollBehavior(style: overscrollStyle),
      scaffoldMessengerKey: rootScaffoldMessengerKey,
      routerConfig: ref.watch(appRouterProvider),
      builder: (context, child) {
        final manager = ref.read(floatingWindowManagerProvider);
        final mediaQuery =
            MediaQuery.maybeOf(context) ??
            MediaQueryData.fromView(View.of(context));
        final scaledMediaQuery = mediaQuery.copyWith(
          textScaler: TextScaler.linear(fontScale),
        );

        return MediaQuery(
          data: scaledMediaQuery,
          child: FloatingWindowScope(
            manager: manager,
            child: Stack(
              children: [
                child ?? const SizedBox.shrink(),
                FloatingWindowLayer(manager: manager),
                CallHost(key: callHostKey),
              ],
            ),
          ),
        );
      },
    );
  }
}
