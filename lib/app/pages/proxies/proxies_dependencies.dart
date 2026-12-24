import 'package:get/get.dart';

import '../../../configs/app_services.dart';
import '../../../configs/app_services_bridge.dart';
import '../../../services/core_ports.dart';
import '../../../services/settings_service.dart';

/// Services used by the proxies feature.
class ProxiesDependencies {
  const ProxiesDependencies({required this.core, required this.settings});

  factory ProxiesDependencies.fromAppServices(AppServices services) =>
      ProxiesDependencies(core: services.core, settings: services.settings);

  /// Compatibility path for standalone routes and legacy tests.
  factory ProxiesDependencies.fromGetX() => ProxiesDependencies(
    core: coreFromGetX(),
    settings: Get.find<SettingsService>(),
  );

  final CoreProxyPort core;
  final SettingsService settings;
}
