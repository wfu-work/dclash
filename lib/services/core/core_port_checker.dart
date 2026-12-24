import '../../platform/core_error.dart';
import '../../platform/port_conflict.dart';

class CorePortChecker {
  const CorePortChecker(this._portInspector);
  final PortInspector _portInspector;

  Future<void> check(Map<String, dynamic> fields) async {
    final mixedPort = fields['mixedPort'] as int? ?? 7890;
    final allowLan = fields['allowLan'] == true;
    final controllerEnabled = fields['controllerEnabled'] == true;
    final controllerPort = fields['controllerPort'] as int? ?? 19090;

    if (mixedPort > 0 &&
        !await _portInspector.isPortAvailable(
          mixedPort,
          allowLan: allowLan,
          checkUdp: true,
        )) {
      throw await _buildPortConflict(
        port: mixedPort,
        settingKey: 'mixedPort',
        allowLan: allowLan,
        checkUdp: true,
        exclude: controllerEnabled && controllerPort > 0
            ? {controllerPort}
            : const <int>{},
      );
    }

    if (controllerEnabled &&
        controllerPort > 0 &&
        !await _portInspector.isPortAvailable(
          controllerPort,
          allowLan: false,
          checkUdp: false,
        )) {
      throw await _buildPortConflict(
        port: controllerPort,
        settingKey: 'controllerPort',
        allowLan: false,
        checkUdp: false,
        exclude: mixedPort > 0 ? {mixedPort} : const <int>{},
      );
    }
  }

  Future<Object> enrich(Object failure, Map<String, dynamic> fields) async {
    if (failure is PortConflictException) return failure;
    if (classifyCoreError(failure) != CoreErrorCategory.portConflict) {
      return failure;
    }
    final mixedPort = fields['mixedPort'] as int? ?? 7890;
    final controllerEnabled = fields['controllerEnabled'] == true;
    final controllerPort = fields['controllerPort'] as int? ?? 19090;
    final allowLan = fields['allowLan'] == true;
    final text = failure.toString().toLowerCase();
    final isController =
        controllerEnabled &&
        (text.contains('controller') || text.contains('$controllerPort'));
    final port = isController ? controllerPort : mixedPort;
    final settingKey = isController ? 'controllerPort' : 'mixedPort';
    return _buildPortConflict(
      port: port,
      settingKey: settingKey,
      allowLan: !isController && allowLan,
      checkUdp: !isController,
      exclude: isController
          ? {if (mixedPort > 0) mixedPort}
          : {if (controllerEnabled && controllerPort > 0) controllerPort},
      detail: coreErrorMessage(failure),
    );
  }

  Future<PortConflictException> _buildPortConflict({
    required int port,
    required String settingKey,
    required bool allowLan,
    required bool checkUdp,
    Set<int> exclude = const <int>{},
    String? detail,
  }) async {
    final occupant = await _portInspector.findOccupant(port);
    final suggested = await _portInspector.findAvailablePort(
      port,
      allowLan: allowLan,
      checkUdp: checkUdp,
      exclude: exclude,
    );
    return PortConflictException(
      PortConflictInfo(
        port: port,
        settingKey: settingKey,
        processName: occupant?.name,
        processId: occupant?.pid,
        suggestedPort: suggested,
        detail: detail,
      ),
    );
  }
}
