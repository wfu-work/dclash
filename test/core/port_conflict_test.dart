import 'dart:async';
import 'dart:io';

import 'package:dclash_flutter/domains/clash_profile.dart';
import 'package:dclash_flutter/domains/core_status.dart';
import 'package:dclash_flutter/platform/core_error.dart';
import 'package:dclash_flutter/platform/core_rpc.dart';
import 'package:dclash_flutter/platform/core_runtime.dart';
import 'package:dclash_flutter/platform/port_conflict.dart';
import 'package:dclash_flutter/services/core/core_recovery_controller.dart';
import 'package:dclash_flutter/services/core_service.dart';
import 'package:dclash_flutter/services/profile_service.dart';
import 'package:dclash_flutter/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

class _TestProfiles extends ProfileService {
  final ClashProfile current = const ClashProfile(
    id: 'fixture',
    name: 'Fixture',
    source: ProfileSource.custom,
    path: 'fixture.yaml',
  );

  @override
  ClashProfile? get active => current;

  @override
  Future<String> readContent(ClashProfile profile) async =>
      'proxies: []\nproxy-groups: []\nrules:\n  - MATCH,DIRECT\n';
}

class _FakeRuntime implements CoreRuntime {
  final controller = StreamController<Map<String, dynamic>>.broadcast();
  final calls = <String>[];
  Object? startError;

  @override
  Stream<Map<String, dynamic>> get events => controller.stream;

  @override
  void cancelPendingStart() => calls.add('cancel');

  @override
  Future<void> open(String homeDirectory, Map<String, dynamic> fields) async {
    calls.add('open');
  }

  @override
  Future<dynamic> invoke(String method, [dynamic arguments]) async {
    calls.add(method);
    return switch (method) {
      'setupConfig' => '',
      'getVersion' => 'mihomo test',
      'getProxies' => {'proxies': <String, dynamic>{}, 'all': <String>[]},
      'getConnections' => {'connections': <dynamic>[]},
      'getMemoryStats' => {'rss': 0},
      'getExternalProviders' => <String, dynamic>{},
      _ => true,
    };
  }

  @override
  Future<void> start(Map<String, dynamic> fields) async {
    calls.add('start');
    if (startError != null) throw startError!;
  }

  @override
  Future<void> stop() async => calls.add('stop');

  @override
  Future<void> close() async {
    calls.add('close');
    await controller.close();
  }

  @override
  Future<void> setSystemProxy(bool enabled, Map<String, dynamic> fields) async {
    calls.add('systemProxy');
  }
}

class _FakePortInspector implements PortInspector {
  _FakePortInspector({
    this.occupiedPorts = const {},
    this.occupants = const {},
  });

  final Set<int> occupiedPorts;
  final Map<int, PortOccupant> occupants;

  @override
  Future<bool> isPortAvailable(
    int port, {
    bool allowLan = false,
    bool checkUdp = true,
  }) async => !occupiedPorts.contains(port);

  @override
  Future<PortOccupant?> findOccupant(int port) async => occupants[port];

  @override
  Future<int?> findAvailablePort(
    int preferredPort, {
    bool allowLan = false,
    bool checkUdp = true,
    Set<int> exclude = const <int>{},
  }) async {
    for (var candidate = preferredPort + 1; candidate <= 65535; candidate++) {
      if (exclude.contains(candidate) || occupiedPorts.contains(candidate)) {
        continue;
      }
      return candidate;
    }
    return null;
  }
}

void main() {
  late Directory directory;
  late SettingsService settings;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    Get.testMode = true;
    directory = await Directory.systemTemp.createTemp('dclash_port_conflict_');
    settings = SettingsService(memoryOnly: true);
    await settings.initialize();
  });

  tearDown(() async {
    Get.reset();
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  group('SystemPortInspector', () {
    test(
      'detects an actually occupied local TCP port and suggests a free one',
      () async {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);
        const inspector = SystemPortInspector();

        expect(
          await inspector.isPortAvailable(server.port, checkUdp: false),
          isFalse,
        );
        final freePort = await inspector.findAvailablePort(
          server.port,
          checkUdp: false,
        );
        expect(freePort, isNotNull);
        expect(freePort, isNot(server.port));
        expect(
          await inspector.isPortAvailable(freePort!, checkUdp: false),
          isTrue,
        );
      },
    );

    test('parses lsof, ss, netstat, and tasklist occupant outputs', () {
      final lsof = SystemPortInspector.parseLsofOutput(
        'p4123\ncClash\\x20Verge\np9999\ncother\n',
        ignorePid: 9999,
      );
      expect(lsof?.name, 'Clash Verge');
      expect(lsof?.pid, 4123);

      final ss = SystemPortInspector.parseSsOutput(
        'LISTEN 0 4096 127.0.0.1:7890 0.0.0.0:* users:(("verge-mihomo",pid=5201,fd=9))',
      );
      expect(ss?.name, 'verge-mihomo');
      expect(ss?.pid, 5201);

      final winPid = SystemPortInspector.parseWindowsNetstatPid(
        '  TCP    127.0.0.1:7890         0.0.0.0:0              LISTENING       6412\r\n',
        7890,
      );
      expect(winPid, 6412);

      final winName = SystemPortInspector.parseWindowsTasklistName(
        '"verge-mihomo.exe","6412","Console","1","45,120 K"\r\n',
      );
      expect(winName, 'verge-mihomo.exe');
    });
  });

  group('CoreService port conflict handling', () {
    test(
      'blocks fake startup when mixedPort is occupied and allows one-click switch',
      () async {
        final runtime = _FakeRuntime();
        final inspector = _FakePortInspector(
          occupiedPorts: {7890},
          occupants: const {
            7890: PortOccupant(name: 'verge-mihomo', pid: 4321),
          },
        );
        final service = CoreService(
          _TestProfiles(),
          settings,
          runtimeFactory: () => runtime,
          supportDirectory: () async => directory,
          portInspector: inspector,
          isAndroid: false,
        );

        await expectLater(
          service.start(),
          throwsA(isA<PortConflictException>()),
        );
        expect(service.status.value, CoreStatus.failed);
        expect(service.errorCategory.value, CoreErrorCategory.portConflict);
        expect(
          runtime.calls,
          isEmpty,
          reason: 'must not boot sidecar on occupied port',
        );
        final conflict = service.portConflict.value;
        expect(conflict, isNotNull);
        expect(conflict!.port, 7890);
        expect(conflict.settingKey, 'mixedPort');
        expect(conflict.processName, 'verge-mihomo');
        expect(conflict.processId, 4321);
        expect(conflict.suggestedPort, 7891);
        expect(
          CoreRecoveryController.isNonRecoverable(
            PortConflictException(conflict),
          ),
          isTrue,
        );

        await service.switchPortAndReconnect(conflict, 7891);
        expect(settings.fields['mixedPort'], 7891);
        expect(service.status.value, CoreStatus.running);
        expect(service.portConflict.value, isNull);
        expect(service.error.value, isNull);
        expect(runtime.calls, contains('start'));

        await service.disposeRuntime();
      },
    );

    test(
      'enriches Go core port_in_use error returned during startListener',
      () async {
        final runtime = _FakeRuntime()
          ..startError = const CoreException(
            'port_in_use',
            'mixed port 7890 failed to listen on 127.0.0.1:7890: address already in use',
          );
        final inspector = _FakePortInspector(
          occupants: const {7890: PortOccupant(name: 'Clash Verge', pid: 8800)},
        );
        final service = CoreService(
          _TestProfiles(),
          settings,
          runtimeFactory: () => runtime,
          supportDirectory: () async => directory,
          portInspector: inspector,
          isAndroid: false,
        );

        await expectLater(
          service.start(),
          throwsA(isA<PortConflictException>()),
        );
        expect(service.status.value, CoreStatus.failed);
        expect(service.portConflict.value?.port, 7890);
        expect(service.portConflict.value?.processName, 'Clash Verge');
        expect(service.portConflict.value?.suggestedPort, 7891);

        // Clicking toggle after a failed start should attempt start() again, not stop().
        runtime.startError = null;
        await service.toggle();
        expect(service.status.value, CoreStatus.running);
        expect(service.portConflict.value, isNull);

        await service.disposeRuntime();
      },
    );
  });
}
