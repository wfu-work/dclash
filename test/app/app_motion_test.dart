import 'package:dclash_flutter/app/cloudrift_app.dart';
import 'package:dclash_flutter/app/pages/settings/appearance_view.dart';
import 'package:dclash_flutter/app/pages/settings/settings_controller.dart';
import 'package:dclash_flutter/app/widgets/app_motion.dart';
import 'package:dclash_flutter/app/widgets/connect_button.dart';
import 'package:dclash_flutter/configs/app_services.dart';
import 'package:dclash_flutter/domains/core_status.dart';
import 'package:dclash_flutter/services/core_service.dart';
import 'package:dclash_flutter/services/profile_service.dart';
import 'package:dclash_flutter/services/settings_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

void main() {
  tearDown(Get.reset);

  test(
    'motion mode resolves reduced motion across system, full, and reduced',
    () {
      for (final mode in AppMotionMode.values) {
        expect(AppMotionMode.fromValue(mode.value), mode);
      }
      expect(AppMotionMode.fromValue('unknown'), AppMotionMode.system);

      expect(
        resolveReducedMotion(
          mode: AppMotionMode.system,
          platformDisableAnimations: false,
        ),
        isFalse,
      );
      expect(
        resolveReducedMotion(
          mode: AppMotionMode.system,
          platformDisableAnimations: true,
        ),
        isTrue,
      );
      expect(
        resolveReducedMotion(
          mode: AppMotionMode.full,
          platformDisableAnimations: true,
        ),
        isFalse,
      );
      expect(
        resolveReducedMotion(
          mode: AppMotionMode.reduced,
          platformDisableAnimations: false,
        ),
        isTrue,
      );
    },
  );

  test(
    'settings validates motionPreference and bumps appearanceVersion',
    () async {
      final settings = SettingsService(memoryOnly: true);
      await settings.initialize();
      expect(settings.appearance.motionPreference, 'system');

      await expectLater(
        settings.set('motionPreference', 'turbo'),
        throwsFormatException,
      );

      final before = settings.appearanceVersion.value;
      await settings.set('motionPreference', 'reduced');
      expect(settings.appearance.motionPreference, 'reduced');
      expect(settings.appearanceVersion.value, before + 1);

      await settings.set('motionPreference', 'full');
      expect(settings.appearance.motionPreference, 'full');
      expect(settings.appearanceVersion.value, before + 2);
    },
  );

  testWidgets(
    'AppearanceView motion picker propagates AppMotion and MediaQuery.disableAnimations',
    (tester) async {
      Get.testMode = true;
      await tester.binding.setSurfaceSize(const Size(1240, 850));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final settings = SettingsService(memoryOnly: true);
      await settings.initialize();
      await settings.set('locale', 'en_US');
      final profiles = ProfileService();
      final core = CoreService(profiles, settings, preview: true);
      await core.initialize();
      addTearDown(core.disposeRuntime);

      final services = AppServices(
        settings: settings,
        profiles: profiles,
        core: core,
      );
      Get.put(settings);
      Get.put(profiles);
      Get.put(core);
      Get.put(SettingsController(settings, core));

      await tester.pumpWidget(CloudriftApp(services: services));
      await tester.pumpAndSettle();

      Navigator.of(
        tester.element(find.byType(Navigator)),
      ).push(MaterialPageRoute<void>(builder: (_) => const AppearanceView()));
      await tester.pumpAndSettle();

      final rowContext = tester.element(
        find.byKey(const ValueKey('motionPreferenceRow')),
      );
      expect(AppMotion.of(rowContext).mode, AppMotionMode.system);
      expect(AppMotion.of(rowContext).reduced, isFalse);
      expect(
        AppMotion.of(rowContext).duration(AppMotionTokens.enterContent),
        AppMotionTokens.enterContent,
      );

      // Switch to Reduced motion via segmented control.
      final reducedOption = find.byKey(const ValueKey('motionOption:reduced'));
      await tester.ensureVisible(reducedOption);
      await tester.tap(reducedOption);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();

      expect(settings.fields['motionPreference'], 'reduced');
      final reducedContext = tester.element(
        find.byKey(const ValueKey('motionPreferenceRow')),
      );
      expect(AppMotion.of(reducedContext).reduced, isTrue);
      expect(MediaQuery.disableAnimationsOf(reducedContext), isTrue);
      expect(
        AppMotion.of(reducedContext).duration(AppMotionTokens.enterContent),
        Duration.zero,
      );

      // Switch to Full motion via segmented control.
      final fullOption = find.byKey(const ValueKey('motionOption:full'));
      await tester.tap(fullOption);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();

      expect(settings.fields['motionPreference'], 'full');
      final fullContext = tester.element(
        find.byKey(const ValueKey('motionPreferenceRow')),
      );
      expect(AppMotion.of(fullContext).reduced, isFalse);
      expect(MediaQuery.disableAnimationsOf(fullContext), isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'AppAnimatedReveal, AppContentTransition, and ConnectButton settle cleanly in full and reduced modes',
    (tester) async {
      for (final reduced in [false, true]) {
        var expanded = false;
        var tab = 0;
        var status = CoreStatus.stopped;
        late StateSetter rebuild;

        await tester.pumpWidget(
          MaterialApp(
            home: AppMotion(
              data: AppMotionData(
                mode: reduced ? AppMotionMode.reduced : AppMotionMode.full,
                reduced: reduced,
              ),
              child: StatefulBuilder(
                builder: (context, setState) {
                  rebuild = setState;
                  return Scaffold(
                    body: Column(
                      children: [
                        AppContentTransition(
                          transitionKey: tab,
                          child: Text('Tab $tab'),
                        ),
                        AppAnimatedReveal(
                          visible: expanded,
                          child: const Text('Details'),
                        ),
                        ConnectButton(status: status, onPressed: () {}),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Tab 0'), findsOneWidget);
        expect(find.text('Details'), findsNothing);

        rebuild(() {
          tab = 1;
          expanded = true;
          status = CoreStatus.running;
        });
        await tester.pumpAndSettle();
        expect(find.text('Tab 1'), findsOneWidget);
        expect(find.text('Details'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    },
  );
}
