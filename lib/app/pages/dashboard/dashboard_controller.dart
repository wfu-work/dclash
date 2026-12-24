import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:get/get.dart';

import '../../../platform/port_conflict.dart';
import '../../../services/core_ports.dart';
import '../../../services/profile_service.dart';
import '../../../services/settings_service.dart';

class DashboardController extends GetxController {
  DashboardController(this.core, this.profiles, this.settings);
  final CoreDashboardPort core;
  final ProfileService profiles;
  final SettingsService settings;
  final uploadHistory = <double>[0].obs;
  final downloadHistory = <double>[0].obs;
  final elapsed = Duration.zero.obs;
  final outboundIp = ''.obs;
  final outboundError = Rxn<Object>();
  final outboundDetectedAt = Rxn<DateTime>();
  final checking = false.obs;
  final checkingServices = false.obs;
  final serviceChecks = <Map<String, dynamic>>[].obs;
  Timer? _timer;
  Worker? _routeWorker;
  int _probeGeneration = 0;
  List<String> _route = const [];

  @override
  void onInit() {
    super.onInit();
    _route = _routeFingerprint();
    _routeWorker = everAll([core.status, core.groups, settings.networkState], (
      _,
    ) {
      final route = _routeFingerprint();
      if (listEquals(_route, route)) return;
      _route = route;
      _probeGeneration++;
      outboundIp.value = '';
      outboundError.value = null;
      outboundDetectedAt.value = null;
      serviceChecks.clear();
      checking.value = checkingServices.value = false;
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      _append(uploadHistory, core.upload.value.toDouble());
      _append(downloadHistory, core.download.value.toDouble());
      final start = core.startedAt.value;
      elapsed.value = start == null
          ? Duration.zero
          : DateTime.now().difference(start);
    });
  }

  List<String> _routeFingerprint() => [
    core.status.value.name,
    settings.network.mode,
    for (final group in core.groups) ...[group.name, group.selected],
  ];

  void _append(RxList<double> values, double value) {
    const limit = 45;
    if (values.length == limit && values.every((sample) => sample == value)) {
      return;
    }
    values.value = [
      if (values.length == limit) ...values.skip(1) else ...values,
      value,
    ];
  }

  Future<void> toggle() async {
    if (!core.running && profiles.active == null) {
      throw StateError('addProfileHint'.tr);
    }
    await core.toggle();
  }

  Future<void> retryConnect() async {
    if (profiles.active == null) {
      throw StateError('addProfileHint'.tr);
    }
    await core.start();
  }

  Future<void> switchConflictPort(
    PortConflictInfo conflict,
    int newPort,
  ) async {
    if (profiles.active == null) {
      throw StateError('addProfileHint'.tr);
    }
    await core.switchPortAndReconnect(conflict, newPort);
  }

  Future<void> changeSetting(String key, dynamic value) =>
      core.runtimeSettings.set(key, value);

  Future<void> detectIp() async {
    if (checking.value) return;
    if (!core.running) {
      final error = StateError('connectFirst'.tr);
      outboundError.value = error;
      throw error;
    }
    final generation = _probeGeneration;
    outboundIp.value = '';
    outboundError.value = null;
    outboundDetectedAt.value = null;
    checking.value = true;
    try {
      final result = await core.diagnostics.outboundIp();
      if (result['error'] != null && result['error'] != '') {
        throw StateError('${result['error']}');
      }
      final body = result['body'] as String? ?? '';
      String ip;
      try {
        final decoded = jsonDecode(body);
        ip = decoded is Map ? '${decoded['ip'] ?? body}' : body.trim();
      } on FormatException {
        ip = body.trim();
      }
      if (InternetAddress.tryParse(ip) == null) {
        throw StateError('outboundInvalid'.tr);
      }
      if (!isClosed && generation == _probeGeneration) {
        outboundIp.value = ip;
        outboundDetectedAt.value = DateTime.now();
      }
    } on Object catch (error) {
      if (isClosed || generation != _probeGeneration) return;
      outboundError.value = error;
      rethrow;
    } finally {
      if (!isClosed && generation == _probeGeneration) checking.value = false;
    }
  }

  Future<void> checkServices() async {
    if (!core.running) throw StateError('connectFirst'.tr);
    if (checkingServices.value) return;
    final generation = _probeGeneration;
    checkingServices.value = true;
    try {
      final items = await core.diagnostics.checkServices(
        ['google', 'github', 'youtube', 'chatgpt'],
        proxy: '',
        timeout: 8000,
      );
      if (!isClosed && generation == _probeGeneration) {
        serviceChecks.value = List.of(items);
      }
    } finally {
      if (generation == _probeGeneration) checkingServices.value = false;
    }
  }

  @override
  void onClose() {
    _timer?.cancel();
    _probeGeneration++;
    _routeWorker?.dispose();
    super.onClose();
  }
}
