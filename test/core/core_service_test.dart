import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppLifecycleState;
import 'package:dclash_flutter/domains/clash_profile.dart';
import 'package:dclash_flutter/domains/core_status.dart';
import 'package:dclash_flutter/domains/traffic_statistics.dart';
import 'package:dclash_flutter/platform/core_rpc.dart';
import 'package:dclash_flutter/platform/core_error.dart';
import 'package:dclash_flutter/platform/core_runtime.dart';
import 'package:dclash_flutter/services/core_service.dart';
import 'package:dclash_flutter/services/profile_service.dart';
import 'package:dclash_flutter/services/settings_service.dart';
import 'package:dclash_flutter/services/traffic_statistics_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

Map<String, dynamic> proxySnapshot(String selected) => {
  'all': ['Proxy', 'Auto'],
  'proxies': {
    'Proxy': {
      'type': 'Selector',
      'now': selected,
      'all': ['Tokyo', 'Seoul'],
    },
    'Auto': {
      'type': 'URLTest',
      'now': 'Seoul',
      'all': ['Tokyo', 'Seoul'],
    },
  },
};

class TestProfiles extends ProfileService {
  String content = 'proxies: []\nproxy-groups: []\nrules:\n  - MATCH,DIRECT\n';
  Completer<void>? readGate;
  ClashProfile current = const ClashProfile(
    id: 'fixture',
    name: 'Test fixture',
    source: ProfileSource.custom,
    path: 'fixture.yaml',
  );
  @override
  ClashProfile? get active => current;
  @override
  Future<String> readContent(ClashProfile profile) async {
    if (readGate != null) await readGate!.future;
    return content;
  }
}

class TestRuntime implements CoreRuntime {
  final controller = StreamController<Map<String, dynamic>>.broadcast();
  final calls = <String>[];
  Completer<void>? gate;
  Object? openError;
  Object? updateError;
  bool failClose = false;
  final modeUpdates = <String>[];
  final openedFields = <Map<String, dynamic>>[];
  final startedFields = <Map<String, dynamic>>[];
  Map<String, dynamic> memoryStats = {
    'rss': 32 * 1024 * 1024,
    'heapInuse': 8 * 1024 * 1024,
    'stackInuse': 1024 * 1024,
    'runtimeOther': 1024 * 1024,
  };
  String setupMessage = '';
  Map<String, dynamic>? setupArguments;
  Future<dynamic> Function()? readProxies;
  Completer<void>? changeProxyGate;
  Map<String, dynamic> proxySnapshot = {'proxies': {}, 'all': []};
  bool failTrafficBaseline = false;
  bool crashOnStart = false;
  Map<String, dynamic> trafficTotals = {'up': 0, 'down': 0};
  Map<String, dynamic> connectionSnapshot = {'connections': []};
  @override
  Stream<Map<String, dynamic>> get events => controller.stream;
  @override
  void cancelPendingStart() {
    calls.add('cancel');
  }

  @override
  Future<void> open(String home, Map<String, dynamic> fields) async {
    calls.add('open');
    openedFields.add(Map<String, dynamic>.from(fields));
    if (gate != null) await gate!.future;
    if (openError != null) throw openError!;
  }

  @override
  Future<void> start(Map<String, dynamic> fields) async {
    calls.add('start');
    startedFields.add(Map<String, dynamic>.from(fields));
    if (crashOnStart) {
      controller.add({'type': 'crash', 'data': 'Core process exited'});
    }
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
  }

  @override
  Future<void> close() async {
    calls.add('close');
    if (failClose) throw StateError('proxy cleanup failed');
    await controller.close();
  }

  @override
  Future<void> setSystemProxy(bool enabled, Map<String, dynamic> fields) async {
    calls.add('systemProxy');
  }

  @override
  Future<dynamic> invoke(String method, [dynamic arguments]) async {
    calls.add(method);
    if (method == 'getTotalTraffic' && failTrafficBaseline) {
      failTrafficBaseline = false;
      throw StateError('statistics baseline unavailable');
    }
    if (method == 'updateConfig') {
      modeUpdates.add((arguments as Map)['mode'] as String);
      if (updateError != null) throw updateError!;
    }
    if (method == 'setupConfig' && arguments is Map) {
      setupArguments = Map<String, dynamic>.from(arguments);
    }
    if (method == 'changeProxy') await changeProxyGate?.future;
    return switch (method) {
      'getProxies' => readProxies?.call() ?? proxySnapshot,
      'getExternalProviders' => [],
      'getConnections' => connectionSnapshot,
      'getTotalTraffic' => trafficTotals,
      'getMemoryStats' => memoryStats,
      'getVersion' => 'test-fixture',
      'watchRoute' => {'core-epoch': 1, 'picks-version': 1, 'picks': {}},
      'setupConfig' => setupMessage,
      _ => {},
    };
  }
}

class _VpnPromptRuntime extends TestRuntime {
  final prompt = Completer<void>();
  final deny = Completer<void>();
  @override
  Future<void> start(Map<String, dynamic> fields) async {
    prompt.complete();
    await deny.future;
    throw const CoreException('vpn_permission', 'VPN permission denied');
  }
}

class _DelayedRuntime extends TestRuntime {
  String? blockMethod;
  final entered = Completer<void>();
  final unblock = Completer<void>();
  final systemProxyUpdates = <bool>[];

  Future<void> _pause(String method) async {
    if (blockMethod != method) return;
    blockMethod = null;
    entered.complete();
    await unblock.future;
  }

  @override
  Future<dynamic> invoke(String method, [dynamic arguments]) async {
    await _pause(method);
    return super.invoke(method, arguments);
  }

  @override
  Future<void> setSystemProxy(bool enabled, Map<String, dynamic> fields) async {
    await _pause('systemProxy');
    systemProxyUpdates.add(enabled);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late SettingsService settings;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('dclash_service_');
    settings = SettingsService(memoryOnly: true);
    await settings.initialize();
  });
  tearDown(() async {
    await directory.delete(recursive: true);
  });
  test('initialize and preview never create a native runtime', () async {
    var creations = 0;
    final service = CoreService(
      TestProfiles(),
      settings,
      runtimeFactory: () {
        creations++;
        return TestRuntime();
      },
    );
    await service.initialize();
    expect(creations, 0);
    expect(service.status.value, CoreStatus.stopped);
    await service.disposeRuntime();
    final preview = CoreService(
      TestProfiles(),
      settings,
      preview: true,
      runtimeFactory: () {
        creations++;
        return TestRuntime();
      },
    );
    await preview.initialize();
    expect(preview.version.value, contains('Preview'));
    expect(creations, 0);
    await expectLater(preview.start(), throwsA(isA<CoreException>()));
    await preview.disposeRuntime();
  });
  test(
    'route events invalidate snapshots and stopping clears route state',
    () async {
      final runtime = TestRuntime();
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () => runtime,
        supportDirectory: () async => directory,
      );
      await service.initialize();
      addTearDown(service.disposeRuntime);
      await service.start();
      await service.setRouteWatching(Object(), enabled: true);
      expect(service.routeState['picks-version'], 1);
      runtime.controller.add({
        'type': 'routeChanged',
        'data': {
          'core-epoch': 1,
          'picks-version': 2,
          'picks': {'Proxy': 'Seoul'},
        },
      });
      await Future<void>.delayed(Duration.zero);
      expect(service.routeState['picks-version'], 2);
      expect(service.routeState['picks'], {'Proxy': 'Seoul'});
      runtime.controller.add({
        'type': 'routeChanged',
        'data': {'core-epoch': 1, 'picks-version': 1, 'picks': {}},
      });
      await Future<void>.delayed(Duration.zero);
      expect(service.routeState['picks-version'], 2);
      await service.stop();
      expect(service.routeState, isEmpty);
    },
  );
  test(
    'statistics captures event totals independently of request history and takes a final snapshot on stop',
    () async {
      final runtime = TestRuntime()
        ..trafficTotals = {'up': 100, 'down': 200}
        ..connectionSnapshot = {
          'uploadTotal': 100,
          'downloadTotal': 200,
          'connections': [],
        };
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () => runtime,
        supportDirectory: () async => directory,
      );
      final statistics = TrafficStatisticsService(service, memoryOnly: true);
      await statistics.initialize();
      addTearDown(() async {
        await service.disposeRuntime();
        statistics.onClose();
        await statistics.flush();
      });
      await service.initialize();
      await service.start();
      expect(statistics.usage(TrafficPeriod.today).total, 0);
      runtime.controller.add({
        'type': 'request',
        'data': {
          'id': 'short',
          'start': DateTime.now().toIso8601String(),
          'metadata': {
            'process': '',
            'processPath': '/Apps/Browser',
            'host': '',
            'destinationIP': '203.0.113.1',
          },
          'upload': 0,
          'download': 0,
          'chains': ['Tokyo', 'Proxy'],
        },
      });
      await Future<void>.delayed(Duration.zero);
      service.requests.clear();
      runtime.controller.add({
        'type': 'requestTraffic',
        'data': [
          {'id': 'short', 'upload': 200, 'download': 400},
        ],
      });
      await Future<void>.delayed(Duration.zero);
      expect(service.requests, isEmpty);
      expect(
        statistics
            .ranking(TrafficDimension.application, TrafficPeriod.today)
            .single
            .name,
        'Browser',
      );
      expect(
        statistics
            .ranking(TrafficDimension.domain, TrafficPeriod.today)
            .single
            .name,
        '203.0.113.1',
      );
      expect(
        statistics
            .ranking(TrafficDimension.node, TrafficPeriod.today)
            .single
            .usage
            .total,
        600,
      );

      runtime.connectionSnapshot = {
        'uploadTotal': 300,
        'downloadTotal': 600,
        'connections': [],
      };
      await service.refreshRuntime();
      expect(statistics.usage(TrafficPeriod.today).total, 600);
      runtime.connectionSnapshot = {
        'uploadTotal': 350,
        'downloadTotal': 650,
        'connections': [],
      };
      await service.stop();
      expect(statistics.usage(TrafficPeriod.today).total, 700);
    },
  );
  test(
    'request traffic batches list notifications and skips unchanged counters',
    () async {
      final runtime = TestRuntime();
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () => runtime,
        supportDirectory: () async => directory,
      );
      await service.initialize();
      addTearDown(service.disposeRuntime);
      await service.start();

      var notifications = 0;
      final subscription = service.requests.listen((_) => notifications++);
      addTearDown(subscription.cancel);
      notifications = 0;
      for (final id in ['one', 'two']) {
        runtime.controller.add({
          'type': 'request',
          'data': {
            'id': id,
            'start': DateTime.now().toIso8601String(),
            'metadata': {'host': '$id.example.com'},
            'upload': 0,
            'download': 0,
            'chains': const <String>[],
          },
        });
      }
      await Future<void>.delayed(Duration.zero);
      notifications = 0;

      runtime.controller.add({
        'type': 'requestTraffic',
        'data': [
          {'id': 'one', 'upload': 10, 'download': 20},
          {'id': 'two', 'upload': 30, 'download': 40},
        ],
      });
      await Future<void>.delayed(Duration.zero);
      expect(notifications, 1);
      expect(service.requests, hasLength(2));
      expect(service.requests[0]['upload'], 10);
      expect(service.requests[1]['download'], 40);

      notifications = 0;
      runtime.controller.add({
        'type': 'requestTraffic',
        'data': [
          {'id': 'one', 'upload': 10, 'download': 20},
          {'id': 'two', 'upload': 30, 'download': 40},
        ],
      });
      await Future<void>.delayed(Duration.zero);
      expect(notifications, 0);
    },
  );
  test(
    'an unavailable statistics baseline does not prevent connecting',
    () async {
      final runtime = TestRuntime()..failTrafficBaseline = true;
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () => runtime,
        supportDirectory: () async => directory,
      );
      await service.initialize();
      addTearDown(service.disposeRuntime);
      await service.start();
      expect(service.status.value, CoreStatus.running);
      expect(service.error.value, isNull);
    },
  );
  test('proxy selections persist and restore for the active profile', () async {
    final runtimes = [TestRuntime(), TestRuntime()];
    var creations = 0;
    final profiles = TestProfiles();
    final service = CoreService(
      profiles,
      settings,
      runtimeFactory: () => runtimes[creations++],
      supportDirectory: () async => directory,
    );
    await service.initialize();
    await service.start();
    await service.selectProxy('GLOBAL', 'Tokyo');
    final saved = jsonDecode(settings.fields['proxySelections'] as String);
    expect(saved['fixture']['GLOBAL'], 'Tokyo');
    await service.stop();
    await service.start();
    expect(runtimes[1].setupArguments?['selected-map'], {'GLOBAL': 'Tokyo'});
    await service.disposeRuntime();
  });
  test(
    'profile reload restores explicit choices instead of the UI snapshot',
    () async {
      final runtime = TestRuntime()..proxySnapshot = proxySnapshot('Tokyo');
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () => runtime,
        supportDirectory: () async => directory,
      );
      addTearDown(service.disposeRuntime);
      await service.initialize();
      await service.start();
      await service.selectProxy('Proxy', 'Seoul');
      // The UI can still contain a response captured before the native change.
      expect(service.groups.first.selected, 'Tokyo');
      await service.reload();
      expect(runtime.setupArguments?['selected-map'], {'Proxy': 'Seoul'});
      expect(runtime.calls.where((call) => call == 'open'), hasLength(1));
    },
  );
  test(
    'a late runtime refresh cannot replace a newer proxy snapshot',
    () async {
      final runtime = TestRuntime()..proxySnapshot = proxySnapshot('Tokyo');
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () => runtime,
        supportDirectory: () async => directory,
      );
      addTearDown(service.disposeRuntime);
      await service.start();
      final first = Completer<dynamic>();
      final second = Completer<dynamic>();
      var reads = 0;
      runtime.readProxies = () => reads++ == 0 ? first.future : second.future;
      final older = service.refreshRuntime();
      final newer = service.refreshRuntime();
      second.complete(proxySnapshot('Seoul'));
      await newer;
      expect(service.groups.first.selected, 'Seoul');
      first.complete(proxySnapshot('Tokyo'));
      await older;
      expect(service.groups.first.selected, 'Seoul');
    },
  );
  test('selecting invalidates refreshes already in flight', () async {
    final runtime = TestRuntime()..proxySnapshot = proxySnapshot('Seoul');
    final service = CoreService(
      TestProfiles(),
      settings,
      runtimeFactory: () => runtime,
      supportDirectory: () async => directory,
    );
    addTearDown(service.disposeRuntime);
    await service.start();
    final stale = Completer<dynamic>();
    runtime.readProxies = () => stale.future;
    final older = service.refreshRuntime();
    runtime.changeProxyGate = Completer<void>();
    final selection = service.selectProxy('Proxy', 'Seoul');
    stale.complete(proxySnapshot('Tokyo'));
    await older;
    expect(service.groups.first.selected, 'Seoul');
    runtime.readProxies = null;
    runtime.proxySnapshot = proxySnapshot('Seoul');
    runtime.changeProxyGate!.complete();
    await selection;
    expect(service.groups.first.selected, 'Seoul');
  });
  test(
    'a pending selection is saved against the profile it was applied to',
    () async {
      final runtime = TestRuntime();
      final profiles = TestProfiles();
      final service = CoreService(
        profiles,
        settings,
        runtimeFactory: () => runtime,
        supportDirectory: () async => directory,
      );
      addTearDown(service.disposeRuntime);
      await service.start();
      runtime.changeProxyGate = Completer<void>();
      final selection = service.selectProxy('Proxy', 'Seoul');
      profiles.current = const ClashProfile(
        id: 'other-profile',
        name: 'Other profile',
        source: ProfileSource.custom,
        path: 'other.yaml',
      );
      runtime.changeProxyGate!.complete();
      await selection;
      final saved =
          jsonDecode(settings.fields['proxySelections'] as String) as Map;
      expect(saved['fixture'], {'Proxy': 'Seoul'});
      expect(saved.containsKey('other-profile'), isFalse);
    },
  );
  test(
    'runtime polling prefers the core process RSS for memory usage',
    () async {
      final runtime = TestRuntime();
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () => runtime,
        supportDirectory: () async => directory,
      );
      await service.initialize();
      await service.start();
      expect(service.memory.value, 32 * 1024 * 1024);
      await service.disposeRuntime();
    },
  );
  test(
    'background refresh slows polling without recreating the runtime',
    () async {
      final runtime = TestRuntime()
        ..connectionSnapshot = {
          'connections': [
            {
              'id': 'connection-1',
              'start': DateTime(2026, 10, 24).toIso8601String(),
              'metadata': {
                'host': 'example.com',
                'network': 'tcp',
                'sourceIP': '127.0.0.1',
                'sourcePort': 1234,
                'destinationIP': '203.0.113.1',
                'destinationPort': 443,
              },
              'rule': 'MATCH',
              'chains': ['DIRECT'],
              'upload': 10,
              'download': 20,
            },
          ],
        };
      var creations = 0;
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () {
          creations++;
          return runtime;
        },
        supportDirectory: () async => directory,
      );
      await service.initialize();
      addTearDown(service.disposeRuntime);
      await service.start();
      expect(service.trafficUpdate.value?.connections, hasLength(1));
      final initialPolls = runtime.calls
          .where((call) => call == 'getMemoryStats')
          .length;
      final initialTrafficPolls = runtime.calls
          .where((call) => call == 'getTraffic')
          .length;
      final initialConnectionPolls = runtime.calls
          .where((call) => call == 'getConnections')
          .length;
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect(
        runtime.calls.where((call) => call == 'getMemoryStats').length,
        initialPolls,
      );
      expect(
        runtime.calls.where((call) => call == 'getTraffic').length,
        greaterThan(initialTrafficPolls),
      );
      expect(
        runtime.calls.where((call) => call == 'getConnections').length,
        initialConnectionPolls,
      );
      expect(service.trafficUpdate.value?.connections, hasLength(1));
      await Future<void>.delayed(const Duration(milliseconds: 4200));
      expect(
        runtime.calls.where((call) => call == 'getMemoryStats').length,
        greaterThan(initialPolls),
      );
      expect(
        runtime.calls.where((call) => call == 'getConnections').length,
        greaterThan(initialConnectionPolls),
      );
      service.setForeground(false);
      final backgroundPolls = runtime.calls
          .where((call) => call == 'getMemoryStats')
          .length;
      expect(service.pollIntervalSeconds, 5);
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect(
        runtime.calls.where((call) => call == 'getMemoryStats').length,
        backgroundPolls,
      );
      await settings.set('reduceBackgroundRefresh', false);
      expect(service.pollIntervalSeconds, 1);
      await settings.set('pollIntervalSeconds', 2);
      expect(service.pollIntervalSeconds, 2);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(creations, 1);
      expect(runtime.calls.where((call) => call == 'open').length, 1);
      expect(service.running, isTrue);
    },
  );
  test('restart closes the previous runtime and opens a new one', () async {
    final runtimes = <TestRuntime>[];
    final service = CoreService(
      TestProfiles(),
      settings,
      runtimeFactory: () {
        final runtime = TestRuntime();
        runtimes.add(runtime);
        return runtime;
      },
      supportDirectory: () async => directory,
    );
    await service.initialize();
    addTearDown(service.disposeRuntime);
    await expectLater(service.restart(), throwsA(isA<CoreException>()));
    expect(runtimes, isEmpty);
    await service.start();
    await service.restart();
    expect(runtimes, hasLength(2));
    expect(
      runtimes.first.calls,
      containsAllInOrder(['start', 'stop', 'close']),
    );
    expect(runtimes.last.calls, containsAllInOrder(['open', 'start']));
    expect(service.running, isTrue);
  });
  test('restart does not open another runtime when cleanup fails', () async {
    final runtime = TestRuntime();
    var creations = 0;
    final service = CoreService(
      TestProfiles(),
      settings,
      runtimeFactory: () {
        creations++;
        return runtime;
      },
      supportDirectory: () async => directory,
    );
    await service.initialize();
    addTearDown(() async {
      runtime.failClose = false;
      await service.disposeRuntime();
    });
    await service.start();
    runtime.failClose = true;
    await expectLater(service.restart(), throwsStateError);
    expect(creations, 1);
    expect(service.status.value, CoreStatus.failed);
    expect(service.error.value, contains('cleanup failed'));
  });
  test(
    'runtime memory falls back to allocation statistics without RSS',
    () async {
      final runtime = TestRuntime()
        ..memoryStats = {
          'rss': 0,
          'heapInuse': 8 * 1024 * 1024,
          'stackInuse': 1024 * 1024,
          'runtimeOther': 1024 * 1024,
        };
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () => runtime,
        supportDirectory: () async => directory,
      );
      await service.initialize();
      await service.start();
      expect(service.memory.value, 10 * 1024 * 1024);
      await service.disposeRuntime();
    },
  );
  test(
    'superseded open does not start listeners and closes owned runtime',
    () async {
      final runtime = TestRuntime()..gate = Completer<void>();
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () => runtime,
        supportDirectory: () async => directory,
      );
      await service.initialize();
      final start = service.start();
      while (!runtime.calls.contains('open')) {
        await Future<void>.delayed(Duration.zero);
      }
      final stop = service.stop();
      runtime.gate!.complete();
      await Future.wait([start, stop]);
      expect(runtime.calls, isNot(contains('start')));
      expect(runtime.calls, contains('close'));
      expect(service.status.value, CoreStatus.stopped);
      await service.disposeRuntime();
    },
  );
  test(
    'running event histories remain bounded and native failure is visible',
    () async {
      final runtime = TestRuntime();
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () => runtime,
        supportDirectory: () async => directory,
      );
      await service.initialize();
      await service.start();
      var logNotifications = 0;
      final logSubscription = service.logs.listen((_) => logNotifications++);
      addTearDown(logSubscription.cancel);
      for (var i = 0; i < 1200; i++) {
        runtime.controller.add({
          'type': 'log',
          'data': {'Payload': 'fixture $i'},
        });
      }
      await Future<void>.delayed(Duration.zero);
      expect(service.logs.length, 1000);
      expect(service.logs.first.message, 'fixture 200');
      logNotifications = 0;
      runtime.controller.add({
        'type': 'log',
        'data': {'Payload': 'fixture overflow'},
      });
      await Future<void>.delayed(Duration.zero);
      expect(logNotifications, 1);
      expect(service.logs.last.message, 'fixture overflow');
      await service.disposeRuntime();
      final broken = TestRuntime()
        ..openError = const CoreException(
          'missing_core',
          'DClashCore is missing',
        );
      final failed = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () => broken,
        supportDirectory: () async => directory,
      );
      await expectLater(failed.start(), throwsA(isA<CoreException>()));
      expect(failed.status.value, CoreStatus.failed);
      expect(failed.error.value, contains('missing'));
      await failed.disposeRuntime();
    },
  );
  for (final (key, value, method) in [
    ('mode', 'direct', 'updateConfig'),
    ('systemProxy', true, 'systemProxy'),
    ('allowLan', true, 'setupConfig'),
  ]) {
    test('reverting $key during $method restores the actual runtime', () async {
      final runtime = _DelayedRuntime();
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () => runtime,
        supportDirectory: () async => directory,
      );
      await service.initialize();
      addTearDown(service.disposeRuntime);
      await service.start();
      runtime.calls.clear();
      runtime.blockMethod = method;
      final first = service.runtimeSettings.set(key, value);
      await runtime.entered.future.timeout(const Duration(seconds: 3));
      await settings.set(key, SettingsService.defaults[key]);
      final latest = service.start();
      runtime.unblock.complete();
      await Future.wait([first, latest]);
      expect(service.running, isTrue);
      expect(runtime.calls, isNot(contains('stop')));
      switch (method) {
        case 'updateConfig':
          expect(runtime.modeUpdates, ['direct', 'rule']);
        case 'systemProxy':
          expect(runtime.systemProxyUpdates, [true, false]);
        case 'setupConfig':
          expect(runtime.calls.where((m) => m == 'setupConfig'), hasLength(2));
      }
    });
  }
  test('a successful retry clears a prior profile apply error', () async {
    final runtime = TestRuntime();
    final profiles = TestProfiles();
    final service = CoreService(
      profiles,
      settings,
      runtimeFactory: () => runtime,
      supportDirectory: () async => directory,
    );
    await service.initialize();
    addTearDown(service.disposeRuntime);
    await service.start();
    runtime.setupMessage = 'temporarily unavailable';
    profiles.current = profiles.current.copyWith(
      standardRules: ['MATCH,DIRECT'],
    );
    await expectLater(
      service.reconcileProfile(),
      throwsA(isA<CoreException>()),
    );
    runtime.setupMessage = '';
    await service.start();
    await service.reconcileProfile();
    expect(runtime.calls.where((m) => m == 'setupConfig'), hasLength(3));
  });

  test('mode RPC failure leaves the persisted mode unchanged', () async {
    final runtime = TestRuntime();
    final service = CoreService(
      TestProfiles(),
      settings,
      runtimeFactory: () => runtime,
      supportDirectory: () async => directory,
    );
    await service.initialize();
    await service.start();
    runtime.updateError = const CoreException(
      'update_failed',
      'Mode update failed',
    );
    await expectLater(service.setMode('global'), throwsA(isA<CoreException>()));
    expect(settings.fields['mode'], 'rule');
    await service.disposeRuntime();
  });
  test(
    'failed cleanup retains its runtime and disposal can be retried',
    () async {
      final runtime = TestRuntime();
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () => runtime,
        supportDirectory: () async => directory,
      );
      await service.start();
      runtime.failClose = true;
      await expectLater(service.disposeRuntime(), throwsStateError);
      expect(service.status.value, CoreStatus.failed);
      runtime.failClose = false;
      await service.disposeRuntime();
      expect(runtime.calls.where((call) => call == 'close'), hasLength(2));
      expect(service.status.value, CoreStatus.stopped);
    },
  );
  test(
    'mode changes during opening supersede the captured startup fields',
    () async {
      final opening = TestRuntime()..gate = Completer<void>();
      final replacement = TestRuntime();
      var creations = 0;
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () => creations++ == 0 ? opening : replacement,
        supportDirectory: () async => directory,
      );
      await service.initialize();
      final start = service.start();
      while (opening.openedFields.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      final changed = service.setMode('direct');
      while (settings.fields['mode'] != 'direct') {
        await Future<void>.delayed(Duration.zero);
      }
      opening.gate!.complete();
      await Future.wait([start, changed]);
      expect(opening.openedFields.single['mode'], 'rule');
      expect(opening.calls, isNot(contains('start')));
      expect(replacement.openedFields.single['mode'], 'direct');
      expect(service.status.value, CoreStatus.running);
      await service.disposeRuntime();
    },
  );
  test(
    'a rejected profile apply preserves the last generated file and runtime',
    () async {
      final runtime = TestRuntime();
      final profiles = TestProfiles();
      final service = CoreService(
        profiles,
        settings,
        runtimeFactory: () => runtime,
        supportDirectory: () async => directory,
      );
      await service.start();
      final file = File('${directory.path}/config.yaml');
      final previous = await file.readAsString();
      profiles.content =
          'proxies: []\nproxy-groups: []\nrules:\n  - MATCH,missing\n';
      runtime.setupMessage = 'proxy missing';
      await expectLater(service.reload(), throwsA(isA<CoreException>()));
      expect(await file.readAsString(), previous);
      expect(service.status.value, CoreStatus.running);
      expect(runtime.calls.where((call) => call == 'open'), hasLength(1));
      await service.disposeRuntime();
    },
  );
  test(
    'stopped-core maintenance blocks starts and releases on failure',
    () async {
      final runtime = TestRuntime();
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () => runtime,
        supportDirectory: () async => directory,
      );
      final gate = Completer<void>();
      final maintenance = service.withStoppedCore(() => gate.future);
      await expectLater(service.start(), throwsA(isA<CoreException>()));
      await expectLater(service.reload(), throwsA(isA<CoreException>()));
      await expectLater(service.toggle(), throwsA(isA<CoreException>()));
      expect(runtime.calls, isEmpty);
      gate.complete();
      await maintenance;
      await expectLater(
        service.withStoppedCore<void>(() async => throw StateError('restore')),
        throwsStateError,
      );
      await service.start();
      expect(service.status.value, CoreStatus.running);
      await expectLater(
        service.withStoppedCore<void>(() async {}),
        throwsA(isA<CoreException>()),
      );
      await service.disposeRuntime();
    },
  );
  test('a native crash is classified and recovers the owned runtime', () async {
    final crashed = TestRuntime();
    final replacement = TestRuntime();
    var creations = 0;
    final service = CoreService(
      TestProfiles(),
      settings,
      runtimeFactory: () => creations++ == 0 ? crashed : replacement,
      supportDirectory: () async => directory,
      recoveryBaseDelay: const Duration(milliseconds: 10),
    );
    await service.start();
    crashed.controller.add({'type': 'crash', 'data': 'Core process exited'});
    final classifiedDeadline = DateTime.now().add(const Duration(seconds: 1));
    while (service.errorCategory.value != CoreErrorCategory.process &&
        DateTime.now().isBefore(classifiedDeadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(service.error.value, contains('Core process exited'));
    expect(service.errorCategory.value, CoreErrorCategory.process);
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while ((!crashed.controller.isClosed ||
            service.status.value != CoreStatus.running) &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(crashed.controller.isClosed, isTrue);
    expect(service.status.value, CoreStatus.running);
    expect(replacement.calls, contains('open'));
    await service.disposeRuntime();
  });
  test(
    'a core exit before the IPC handshake enters automatic recovery',
    () async {
      final failed = TestRuntime()
        ..openError = const CoreException(
          'process_exit',
          'Core exited before connecting (1)',
        );
      final replacement = TestRuntime();
      var creations = 0;
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () => creations++ == 0 ? failed : replacement,
        supportDirectory: () async => directory,
        recoveryBaseDelay: const Duration(milliseconds: 1),
      );
      await service.initialize();
      await expectLater(service.start(), throwsA(isA<CoreException>()));
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (service.status.value != CoreStatus.running &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(service.status.value, CoreStatus.running);
      expect(service.recoveryAttempt.value, 1);
      expect(replacement.calls, contains('open'));
      expect(failed.controller.isClosed, isTrue);
      await service.disposeRuntime();
    },
  );
  test(
    'repeated native crashes stop after the bounded recovery attempts',
    () async {
      final runtimes = [
        for (var i = 0; i < 4; i++) TestRuntime()..crashOnStart = true,
      ];
      var creations = 0;
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () => runtimes[creations++],
        supportDirectory: () async => directory,
        recoveryBaseDelay: const Duration(milliseconds: 1),
      );
      await service.start();
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (!service.recoveryExhausted.value &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(service.recoveryExhausted.value, isTrue);
      expect(service.recoveryAttempt.value, 3);
      expect(service.status.value, CoreStatus.failed);
      expect(creations, 4);
      for (final runtime in runtimes) {
        expect(runtime.controller.isClosed, isTrue);
      }
      await service.disposeRuntime();
    },
  );
  test(
    'an active profile content revision reapplies without an id change',
    () async {
      final runtime = TestRuntime();
      final profiles = TestProfiles();
      final service = CoreService(
        profiles,
        settings,
        runtimeFactory: () => runtime,
        supportDirectory: () async => directory,
      );
      await service.initialize();
      await service.start();
      runtime.calls.clear();
      profiles.current = profiles.current.copyWith(
        updatedAt: DateTime(2026, 10, 19),
      );
      profiles.profiles.assignAll([profiles.current]);
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (!runtime.calls.contains('setupConfig') &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(runtime.calls, contains('setupConfig'));
      expect(runtime.calls, isNot(contains('open')));
      await service.disposeRuntime();
    },
  );
  test(
    'start forwards saved proxy selections and restores route watching after recovery',
    () async {
      await settings.set(
        'proxySelections',
        jsonEncode({
          'fixture': {'Proxy': 'Seoul'},
        }),
      );
      final first = TestRuntime();
      final replacement = TestRuntime();
      var creations = 0;
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () => creations++ == 0 ? first : replacement,
        supportDirectory: () async => directory,
        recoveryBaseDelay: const Duration(milliseconds: 5),
      );
      final watcher = Object();
      await service.setRouteWatching(watcher, enabled: true);
      await service.start();
      expect(first.startedFields.single['selectedMap'], {'Proxy': 'Seoul'});
      expect(first.calls, contains('watchRoute'));

      first.controller.add({'type': 'crash', 'data': 'Core process exited'});
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while ((creations < 2 || service.status.value != CoreStatus.running) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(replacement.calls, contains('watchRoute'));
      await service.disposeRuntime();
    },
  );
  test(
    'resume during and after VPN denial waits for an explicit retry',
    () async {
      final first = _VpnPromptRuntime();
      var starts = 0;
      final service = CoreService(
        TestProfiles(),
        settings,
        isAndroid: true,
        runtimeFactory: () => starts++ == 0 ? first : TestRuntime(),
        supportDirectory: () async => directory,
      );
      addTearDown(service.disposeRuntime);
      final denied = expectLater(
        service.start(),
        throwsA(isA<CoreException>()),
      );
      await first.prompt.future;
      service.didChangeAppLifecycleState(AppLifecycleState.resumed);
      first.deny.complete();
      await denied;
      expect(service.errorCategory.value, CoreErrorCategory.permission);
      service.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(service.status.value, CoreStatus.failed);
      expect(starts, 1);
      await service.start();
      expect(service.running, isTrue);
      expect(starts, 2);
    },
  );
  test(
    'an Android notification stop stays stopped without crash recovery',
    () async {
      final runtime = TestRuntime();
      var starts = 0;
      final service = CoreService(
        TestProfiles(),
        settings,
        isAndroid: true,
        runtimeFactory: () {
          starts++;
          return runtime;
        },
        supportDirectory: () async => directory,
        recoveryBaseDelay: const Duration(milliseconds: 1),
      );
      addTearDown(service.disposeRuntime);
      await service.start();
      runtime.controller.add({'type': 'stopped'});
      await service.status.stream
          .firstWhere((value) => value == CoreStatus.stopped)
          .timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(service.status.value, CoreStatus.stopped);
      expect(service.error.value, isNull);
      expect(service.recoveryAttempt.value, 0);
      expect(starts, 1);
    },
  );

  test(
    'non-recoverable permission crash stops without automatic retries',
    () async {
      final runtime = TestRuntime();
      var creations = 0;
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () {
          creations++;
          return runtime;
        },
        supportDirectory: () async => directory,
        recoveryBaseDelay: const Duration(milliseconds: 5),
      );
      await service.start();
      runtime.controller.add({
        'type': 'crash',
        'code': 'vpn_permission',
        'data': 'VPN permission was denied',
      });
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(creations, 1);
      expect(service.recoveryAttempt.value, 0);
      expect(service.errorCategory.value, CoreErrorCategory.permission);
      expect(service.status.value, CoreStatus.failed);
      await service.disposeRuntime();
    },
  );
  test(
    'stopping during profile hot-apply cancels stale setupConfig and file write',
    () async {
      final runtime = TestRuntime();
      final profiles = TestProfiles();
      final service = CoreService(
        profiles,
        settings,
        runtimeFactory: () => runtime,
        supportDirectory: () async => directory,
      );
      await service.start();
      final configFile = File('${directory.path}/config.yaml');
      final before = await configFile.readAsString();
      runtime.calls.clear();

      profiles.content = 'proxies: []\nrules:\n  - DOMAIN,stale.test,DIRECT\n';
      profiles.readGate = Completer<void>();
      final reload = service.reload();
      await Future<void>.delayed(Duration.zero);
      final stop = service.stop();
      profiles.readGate!.complete();
      await Future.wait([reload, stop]);

      expect(runtime.calls, isNot(contains('setupConfig')));
      expect(await configFile.readAsString(), before);
      expect(service.status.value, CoreStatus.stopped);
      await service.disposeRuntime();
    },
  );
  test(
    'AndroidCoreRuntime sends real SDK int, forwards selectedMap, and fails fast on denied start',
    () async {
      const serviceChannel = MethodChannel('com.cloudrift.dclash/service');
      const coreChannel = MethodChannel('com.cloudrift.dclash/core');
      var conflict = false;
      Map<String, dynamic>? initArgs;
      Map<String, dynamic>? syncedState;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(serviceChannel, (call) async {
        switch (call.method) {
          case 'init':
            return '';
          case 'getSdkInt':
            return 35;
          case 'syncState':
            syncedState = Map<String, dynamic>.from(
              jsonDecode(call.arguments as String) as Map,
            );
            return '';
          case 'start':
            final revision = call.arguments as int;
            scheduleMicrotask(() {
              final encoded = const StandardMethodCodec().encodeMethodCall(
                MethodCall(
                  'stopped',
                  conflict
                      ? {
                          'revision': revision,
                          'code': 'port_in_use',
                          'message': 'mixed port busy',
                        }
                      : revision,
                ),
              );
              messenger.handlePlatformMessage(
                serviceChannel.name,
                encoded,
                (_) {},
              );
            });
            return true;
          case 'getRunTime':
            return 0;
          case 'shutdown':
            return true;
        }
        return null;
      });
      messenger.setMockMethodCallHandler(coreChannel, (call) async {
        final req =
            jsonDecode(call.arguments as String) as Map<String, dynamic>;
        if (req['method'] == 'initClash') {
          initArgs = Map<String, dynamic>.from(req['arguments'] as Map);
        }
        return Uint8List.fromList(
          utf8.encode(jsonEncode({'id': req['id'], 'result': true})),
        );
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(serviceChannel, null);
        messenger.setMockMethodCallHandler(coreChannel, null);
      });

      final runtime = AndroidCoreRuntime();
      final crashes = <Map<String, dynamic>>[];
      final sub = runtime.events.listen((event) {
        if (event['type'] == 'crash') crashes.add(event);
      });
      addTearDown(sub.cancel);

      await runtime.open(directory.path, const {});
      expect(initArgs?['version'], 35);

      await expectLater(
        runtime
            .start({
              'profileName': 'Demo',
              'selectedMap': {'Proxy': 'Tokyo'},
              'tunEnabled': true,
            })
            .timeout(const Duration(seconds: 2)),
        throwsA(
          isA<CoreException>().having((e) => e.code, 'code', 'vpn_permission'),
        ),
      );
      expect(syncedState?['setupParams']['selected-map'], {'Proxy': 'Tokyo'});
      conflict = true;
      await expectLater(
        runtime
            .start({'tunEnabled': false})
            .timeout(const Duration(seconds: 2)),
        throwsA(
          isA<CoreException>()
              .having((e) => e.code, 'code', 'port_in_use')
              .having((e) => e.message, 'message', 'mixed port busy'),
        ),
      );
      expect(crashes, isEmpty);
      await runtime.close();
    },
  );
  test(
    'desktop reconciliation applies systemProxy live, hot-reloads config overrides, and restarts only on transport changes',
    () async {
      final runtimes = <TestRuntime>[];
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () {
          final runtime = TestRuntime();
          runtimes.add(runtime);
          return runtime;
        },
        supportDirectory: () async => directory,
        isAndroid: false,
      );
      await service.initialize();
      addTearDown(service.disposeRuntime);
      await service.start();
      expect(runtimes, hasLength(1));

      // Tier 1: live desktop systemProxy toggle without setupConfig or restart.
      runtimes.single.calls.clear();
      await settings.set('systemProxy', true);
      await service.reload();
      expect(runtimes, hasLength(1));
      expect(runtimes.single.calls, ['systemProxy']);

      // Tier 1: testUrl / testTimeout update live without any RPC or restart.
      runtimes.single.calls.clear();
      await settings.set('testTimeout', 3000);
      await service.reload();
      expect(runtimes, hasLength(1));
      expect(runtimes.single.calls, isEmpty);

      // Tier 2: config-only overrides hot-reload via setupConfig without restart.
      runtimes.single.calls.clear();
      await settings.set('logLevel', 'debug');
      await service.reload();
      expect(runtimes, hasLength(1));
      expect(runtimes.single.calls, contains('setupConfig'));
      expect(runtimes.single.calls, isNot(contains('open')));

      // Tier 3: mixedPort / tunEnabled triggers a full restart.
      await settings.set('mixedPort', 7891);
      await service.reload();
      expect(runtimes, hasLength(2));
      expect(runtimes.last.calls, containsAllInOrder(['open', 'start']));
    },
  );
  test('Android systemProxy change triggers a full VPN restart', () async {
    final runtimes = <TestRuntime>[];
    final service = CoreService(
      TestProfiles(),
      settings,
      runtimeFactory: () {
        final runtime = TestRuntime();
        runtimes.add(runtime);
        return runtime;
      },
      supportDirectory: () async => directory,
      isAndroid: true,
    );
    await service.initialize();
    addTearDown(service.disposeRuntime);
    await service.start();
    expect(runtimes, hasLength(1));

    await settings.set('systemProxy', true);
    await service.reload();
    expect(runtimes, hasLength(2));
    expect(runtimes.first.calls, isNot(contains('systemProxy')));
    expect(runtimes.last.calls, containsAllInOrder(['open', 'start']));
  });
  test(
    'batched event window coalesces high-frequency log bursts into one UI refresh',
    () async {
      final runtime = TestRuntime();
      final service = CoreService(
        TestProfiles(),
        settings,
        runtimeFactory: () => runtime,
        supportDirectory: () async => directory,
        eventBatchWindow: const Duration(milliseconds: 30),
      );
      await service.initialize();
      addTearDown(service.disposeRuntime);
      await service.start();

      var notifications = 0;
      final sub = service.logs.listen((_) => notifications++);
      addTearDown(sub.cancel);

      for (var i = 0; i < 60; i++) {
        runtime.controller.add({
          'type': 'log',
          'data': {'Payload': 'burst $i'},
        });
      }
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(notifications, 1);
      expect(service.logs, hasLength(60));
    },
  );
  test('removing a profile prunes its stale proxy selections', () async {
    final profiles = TestProfiles();
    const kept = ClashProfile(
      id: 'kept',
      name: 'Kept',
      source: ProfileSource.custom,
      path: 'kept.yaml',
    );
    const deleted = ClashProfile(
      id: 'deleted',
      name: 'Deleted',
      source: ProfileSource.custom,
      path: 'deleted.yaml',
    );
    profiles.profiles.assignAll([kept, deleted]);
    profiles.current = kept;
    await settings.set(
      'proxySelections',
      jsonEncode({
        'kept': {'Proxy': 'Tokyo'},
        'deleted': {'Proxy': 'Seoul'},
      }),
    );

    final service = CoreService(
      profiles,
      settings,
      runtimeFactory: () => TestRuntime(),
      supportDirectory: () async => directory,
    );
    await service.initialize();
    addTearDown(service.disposeRuntime);

    profiles.profiles.assignAll([kept]);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final saved =
        jsonDecode(settings.fields['proxySelections'] as String) as Map;
    expect(saved.containsKey('deleted'), isFalse);
    expect(saved['kept'], {'Proxy': 'Tokyo'});
  });
}
