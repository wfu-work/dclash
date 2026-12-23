import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:get/get.dart';

import '../configs/localization/app_translations.dart';
import '../configs/theme/app_theme.dart';
import '../configs/app_services.dart';
import '../configs/app_services_bridge.dart';
import '../services/app_feedback.dart';
import 'routes/app_pages.dart';
import 'routes/app_routes.dart';
import 'widgets/app_system_ui.dart';
import 'widgets/app_widgets.dart';
import 'widgets/app_window_frame.dart';

class CloudriftApp extends StatelessWidget {
  const CloudriftApp({super.key, this.services});

  /// Optional only for legacy tests and embedded callers. The production
  /// entry point always supplies the composition-root dependencies.
  final AppServices? services;

  @override
  Widget build(BuildContext context) {
    final dependencies = services ?? appServicesFromGetX();
    final settings = dependencies.settings;
    return Obx(() {
      // Subscribe only to shell-level appearance/locale changes so unrelated
      // preference writes (window size, proxy selections, etc.) do not rebuild
      // the root GetMaterialApp.
      settings.appearanceVersion.value;
      final appearance = settings.appearance;
      final motionMode = AppMotionMode.fromValue(appearance.motionPreference);
      final localeParts = appearance.locale.split('_');
      final locale = localeParts.length >= 2
          ? Locale(localeParts[0], localeParts[1])
          : const Locale('zh', 'CN');
      return GetMaterialApp(
        title: 'dclash',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.resolve(
          Brightness.light,
          appearance.accent,
          fontFamily: appearance.fontFamily,
        ),
        darkTheme: AppTheme.resolve(
          Brightness.dark,
          appearance.accent,
          pureBlack: appearance.pureBlack,
          fontFamily: appearance.fontFamily,
        ),
        themeMode: switch (appearance.themeMode) {
          'light' => ThemeMode.light,
          'dark' => ThemeMode.dark,
          _ => ThemeMode.system,
        },
        translations: AppTranslations(),
        locale: locale,
        fallbackLocale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: (builderContext, child) {
          final media = MediaQuery.of(builderContext);
          final reduced = resolveReducedMotion(
            mode: motionMode,
            platformDisableAnimations: media.disableAnimations,
          );
          return MediaQuery(
            data: media.copyWith(disableAnimations: reduced),
            child: AppMotion(
              data: AppMotionData(mode: motionMode, reduced: reduced),
              child: _AppFeedbackHost(
                feedback: dependencies.feedback,
                child: AppWindowFrame(child: AppSystemUi(child: child!)),
              ),
            ),
          );
        },
        initialRoute: AppRoutes.workspace,
        getPages: AppPages.forServices(dependencies),
      );
    });
  }
}

class _AppFeedbackHost extends StatefulWidget {
  const _AppFeedbackHost({required this.feedback, required this.child});
  final AppFeedback? feedback;
  final Widget child;

  @override
  State<_AppFeedbackHost> createState() => _AppFeedbackHostState();
}

class _AppFeedbackHostState extends State<_AppFeedbackHost> {
  @override
  void initState() {
    super.initState();
    _attach(widget.feedback);
  }

  @override
  void didUpdateWidget(covariant _AppFeedbackHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.feedback, widget.feedback)) {
      oldWidget.feedback?.detach();
      _attach(widget.feedback);
    }
  }

  void _attach(AppFeedback? feedback) {
    feedback?.attach(
      onError: (error) {
        final context = Get.context;
        if (context != null && context.mounted) showAppError(context, error);
      },
      onNotice: (message) {
        final context = Get.context;
        if (context != null && context.mounted) {
          AppMessage.error(context, message);
        }
      },
      onConfirm: ({required title, required message}) async {
        final context = Get.context;
        if (context == null || !context.mounted) return false;
        return AppDialogs.confirm(context, title: title, message: message);
      },
    );
  }

  @override
  void dispose() {
    widget.feedback?.detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
