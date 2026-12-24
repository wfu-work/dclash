import 'dart:convert';

import 'package:dclash_flutter/domains/clash_connection.dart';
import 'package:dclash_flutter/platform/core_rpc.dart';
import 'package:dclash_flutter/services/core/core_config_reconciler.dart';
import 'package:dclash_flutter/services/core/core_event_batcher.dart';
import 'package:dclash_flutter/services/core/core_proxy_selection_store.dart';
import 'package:dclash_flutter/services/core/core_recovery_controller.dart';
import 'package:dclash_flutter/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

void main() {
  group('CoreConfigReconciler', () {
    Map<String, dynamic> baseFields([Map<String, dynamic>? overrides]) => {
      ...SettingsService.defaults,
      ...?overrides,
    };

    test('plans fullRestart when no snapshot has been applied yet', () {
      final desired = CoreConfigSnapshot.fromFields(
        baseFields(),
        profileId: 'p1',
      );
      final plan = CoreConfigReconciler.plan(null, desired, isAndroid: false);
      expect(plan.tier, CoreConfigChangeTier.fullRestart);
      expect(plan.profileChanged, isTrue);
    });

    test('plans none for unchanged or non-runtime preferences', () {
      final applied = CoreConfigSnapshot.fromFields(
        baseFields(),
        profileId: 'p1',
      );
      final desired = CoreConfigSnapshot.fromFields(
        baseFields({'themeMode': 'dark', 'windowWidth': 1100}),
        profileId: 'p1',
      );
      final plan = CoreConfigReconciler.plan(
        applied,
        desired,
        isAndroid: false,
      );
      expect(plan.tier, CoreConfigChangeTier.none);
      expect(plan.changedKeys, isEmpty);

      final forced = CoreConfigReconciler.plan(
        applied,
        desired,
        isAndroid: false,
        forceProfileApply: true,
      );
      expect(forced.tier, CoreConfigChangeTier.hotReload);
    });

    test(
      'classifies live runtime updates for mode, desktop proxy, and test params',
      () {
        final applied = CoreConfigSnapshot.fromFields(
          baseFields(),
          profileId: 'p1',
        );

        final modePlan = CoreConfigReconciler.plan(
          applied,
          CoreConfigSnapshot.fromFields(
            baseFields({'mode': 'global'}),
            profileId: 'p1',
          ),
          isAndroid: false,
        );
        expect(modePlan.tier, CoreConfigChangeTier.liveRuntime);
        expect(modePlan.updateMode, isTrue);
        expect(modePlan.updateSystemProxy, isFalse);

        final proxyPlan = CoreConfigReconciler.plan(
          applied,
          CoreConfigSnapshot.fromFields(
            baseFields({'systemProxy': true}),
            profileId: 'p1',
          ),
          isAndroid: false,
        );
        expect(proxyPlan.tier, CoreConfigChangeTier.liveRuntime);
        expect(proxyPlan.updateSystemProxy, isTrue);

        // Changing bypassDomains while systemProxy is disabled needs no proxy call.
        final inactiveBypass = CoreConfigReconciler.plan(
          applied,
          CoreConfigSnapshot.fromFields(
            baseFields({
              'bypassDomains': ['localhost'],
            }),
            profileId: 'p1',
          ),
          isAndroid: false,
        );
        expect(inactiveBypass.tier, CoreConfigChangeTier.liveRuntime);
        expect(inactiveBypass.updateSystemProxy, isFalse);

        // Changing bypassDomains while systemProxy is enabled reapplies proxy live.
        final activeApplied = CoreConfigSnapshot.fromFields(
          baseFields({'systemProxy': true}),
          profileId: 'p1',
        );
        final activeBypass = CoreConfigReconciler.plan(
          activeApplied,
          CoreConfigSnapshot.fromFields(
            baseFields({
              'systemProxy': true,
              'bypassDomains': ['localhost'],
            }),
            profileId: 'p1',
          ),
          isAndroid: false,
        );
        expect(activeBypass.tier, CoreConfigChangeTier.liveRuntime);
        expect(activeBypass.updateSystemProxy, isTrue);

        final testParams = CoreConfigReconciler.plan(
          applied,
          CoreConfigSnapshot.fromFields(
            baseFields({
              'testUrl': 'https://cp.cloudflare.com/generate_204',
              'testTimeout': 3000,
            }),
            profileId: 'p1',
          ),
          isAndroid: false,
        );
        expect(testParams.tier, CoreConfigChangeTier.liveRuntime);
        expect(testParams.updateMode, isFalse);
        expect(testParams.updateSystemProxy, isFalse);

        // Android-only access control settings are no-op live changes on desktop.
        final desktopAccessControl = CoreConfigReconciler.plan(
          applied,
          CoreConfigSnapshot.fromFields(
            baseFields({'accessControlEnabled': true}),
            profileId: 'p1',
          ),
          isAndroid: false,
        );
        expect(desktopAccessControl.tier, CoreConfigChangeTier.liveRuntime);
        expect(desktopAccessControl.updateSystemProxy, isFalse);
      },
    );

    test(
      'classifies config-only settings as hotReload and combines desktop systemProxy',
      () {
        final applied = CoreConfigSnapshot.fromFields(
          baseFields(),
          profileId: 'p1',
        );
        for (final entry in <String, dynamic>{
          'dnsOverride': 'enable: true',
          'tunOverride': 'mtu: 1500',
          'snifferOverride': 'enable: true',
          'ntpOverride': 'enable: true',
          'addedRules': '- DOMAIN,example.com,DIRECT',
          'hosts': 'example.com: 127.0.0.1',
          'logLevel': 'debug',
          'controllerEnabled': true,
          'controllerPort': 19091,
          'scripts': '{"scripts":[]}',
          'allowLan': true,
          'unifiedDelay': false,
          'tcpConcurrent': false,
          'ipv6': true,
        }.entries) {
          final plan = CoreConfigReconciler.plan(
            applied,
            CoreConfigSnapshot.fromFields(
              baseFields({entry.key: entry.value}),
              profileId: 'p1',
            ),
            isAndroid: false,
          );
          expect(
            plan.tier,
            CoreConfigChangeTier.hotReload,
            reason: 'desktop ${entry.key} should hot-reload',
          );
        }

        final combined = CoreConfigReconciler.plan(
          applied,
          CoreConfigSnapshot.fromFields(
            baseFields({'dnsOverride': 'enable: true', 'systemProxy': true}),
            profileId: 'p1',
          ),
          isAndroid: false,
        );
        expect(combined.tier, CoreConfigChangeTier.hotReload);
        expect(combined.updateSystemProxy, isTrue);
      },
    );

    test(
      'classifies tun/port/stack, profile switch, and Android VPN options as fullRestart',
      () {
        final applied = CoreConfigSnapshot.fromFields(
          baseFields(),
          profileId: 'p1',
        );
        for (final entry in <String, dynamic>{
          'tunEnabled': true,
          'stack': 'gvisor',
          'mixedPort': 7891,
        }.entries) {
          expect(
            CoreConfigReconciler.plan(
              applied,
              CoreConfigSnapshot.fromFields(
                baseFields({entry.key: entry.value}),
                profileId: 'p1',
              ),
              isAndroid: false,
            ).tier,
            CoreConfigChangeTier.fullRestart,
            reason: 'desktop ${entry.key} requires restart',
          );
        }

        final switchedProfile = CoreConfigReconciler.plan(
          applied,
          CoreConfigSnapshot.fromFields(baseFields(), profileId: 'p2'),
          isAndroid: false,
        );
        expect(switchedProfile.tier, CoreConfigChangeTier.fullRestart);
        expect(switchedProfile.profileChanged, isTrue);

        for (final entry in <String, dynamic>{
          'systemProxy': true,
          'bypassDomains': ['localhost'],
          'ipv6': true,
          'accessControlEnabled': true,
          'accessControlMode': 'acceptSelected',
          'accessControlPackages': ['com.example.app'],
          'allowBypass': false,
        }.entries) {
          expect(
            CoreConfigReconciler.plan(
              applied,
              CoreConfigSnapshot.fromFields(
                baseFields({entry.key: entry.value}),
                profileId: 'p1',
              ),
              isAndroid: true,
            ).tier,
            CoreConfigChangeTier.fullRestart,
            reason: 'android ${entry.key} requires VPN restart',
          );
        }
      },
    );
  });

  group('CoreRecoveryController', () {
    test(
      'backs off up to maxAttempts, stops on exhaustion, and resets after stable period',
      () async {
        var desired = false;
        var running = false;
        var failedCount = 0;
        var startCalls = 0;
        var shouldFailStarts = true;

        late CoreRecoveryController recovery;
        recovery = CoreRecoveryController(
          baseDelay: const Duration(milliseconds: 5),
          stablePeriod: const Duration(milliseconds: 25),
          maxAttempts: 3,
          canSchedule: () => !desired,
          isRunning: () => running,
          requestStart: () async {
            startCalls++;
            desired = true;
            if (shouldFailStarts) {
              throw const CoreException('process_exit', 'exited');
            }
            running = true;
            recovery.markHealthyStart();
          },
          requestStop: () async {
            desired = false;
            running = false;
          },
          markFailed: () => failedCount++,
          onError: (_) {},
        );
        addTearDown(recovery.dispose);

        recovery.schedule();
        final exhaustedDeadline = DateTime.now().add(
          const Duration(seconds: 2),
        );
        while (!recovery.recoveryExhausted.value &&
            DateTime.now().isBefore(exhaustedDeadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(recovery.recoveryExhausted.value, isTrue);
        expect(recovery.recoveryAttempt.value, 3);
        expect(startCalls, 3);
        expect(failedCount, greaterThanOrEqualTo(1));

        // Reset, allow start to succeed, and verify stable period clears counter.
        recovery.cancel(resetAttempt: true);
        shouldFailStarts = false;
        recovery.schedule();
        final runningDeadline = DateTime.now().add(const Duration(seconds: 2));
        while (!running && DateTime.now().isBefore(runningDeadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(running, isTrue);
        expect(recovery.recoveryAttempt.value, 1);

        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(recovery.recoveryAttempt.value, 0);
      },
    );

    test(
      'stops immediately on non-recoverable errors and respects cancellation',
      () async {
        var desired = false;
        var startCalls = 0;
        final recovery = CoreRecoveryController(
          baseDelay: const Duration(milliseconds: 10),
          stablePeriod: const Duration(seconds: 1),
          canSchedule: () => !desired,
          isRunning: () => false,
          requestStart: () async {
            startCalls++;
            desired = true;
            throw const CoreException('vpn_permission', 'denied');
          },
          requestStop: () async {
            desired = false;
          },
          markFailed: () {},
          onError: (_) {},
        );
        addTearDown(recovery.dispose);

        expect(
          CoreRecoveryController.isNonRecoverable(
            const CoreException('vpn_permission', 'denied'),
          ),
          isTrue,
        );
        expect(
          CoreRecoveryController.isNonRecoverable(
            const CoreException('process_exit', 'exited'),
          ),
          isFalse,
        );

        recovery.schedule();
        final deadline = DateTime.now().add(const Duration(seconds: 1));
        while (!recovery.recoveryExhausted.value &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(startCalls, 1);
        expect(recovery.recoveryExhausted.value, isTrue);

        // Cancelling before the timer fires prevents execution.
        recovery.cancel(resetAttempt: true);
        recovery.schedule();
        recovery.cancel(resetAttempt: true);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(startCalls, 1);
      },
    );
  });

  group('CoreEventBatcher', () {
    test(
      'counter bursts preserve visible requests and all unique node delays',
      () {
        final requests = <Map<String, dynamic>>[
          {'id': 'A'},
          {'id': 'B'},
        ].obs;
        final delays = <String, int>{}.obs;
        final batch = CoreEventBatcher(
          logs: <CoreLog>[].obs,
          requests: requests,
          dnsQueries: <Map<String, dynamic>>[].obs,
          delays: delays,
          limit: 2,
        );
        addTearDown(batch.dispose);
        batch.enqueueRequest({'id': 'C'});
        batch.enqueueRequestTraffic([
          for (var i = 0; i < 100; i++) {'id': 'hidden$i', 'upload': i},
          {'id': 'B', 'upload': 20},
          {'id': 'C', 'upload': 30},
          {'id': 'B', 'upload': 21},
        ]);
        for (var i = 0; i < 25; i++) {
          batch.enqueueDelay('node$i', i);
        }
        batch.flush();
        expect(requests.map((e) => e['upload']), [21, 30]);
        expect(delays, hasLength(25));
      },
    );

    test(
      'coalesces bursts across a batch window and keeps ring buffers bounded',
      () async {
        final logs = <CoreLog>[].obs;
        final requests = <Map<String, dynamic>>[].obs;
        final dns = <Map<String, dynamic>>[].obs;
        final delays = <String, int>{}.obs;

        var logNotifications = 0;
        var delayNotifications = 0;
        final logSub = logs.listen((_) => logNotifications++);
        final delaySub = delays.listen((_) => delayNotifications++);
        addTearDown(() async {
          await logSub.cancel();
          await delaySub.cancel();
        });

        final batcher = CoreEventBatcher(
          logs: logs,
          requests: requests,
          dnsQueries: dns,
          delays: delays,
          batchWindow: const Duration(milliseconds: 30),
          limit: 5,
        );
        addTearDown(batcher.dispose);

        for (var i = 0; i < 12; i++) {
          batcher.enqueueLog(
            CoreLog(level: 'info', message: 'msg $i', time: DateTime.now()),
          );
          batcher.enqueueDelay('node-${i % 3}', 100 + i);
        }
        expect(logs, isEmpty);
        expect(delays, isEmpty);

        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(logNotifications, 1);
        expect(delayNotifications, 1);
        expect(logs.map((e) => e.message).toList(), [
          'msg 7',
          'msg 8',
          'msg 9',
          'msg 10',
          'msg 11',
        ]);
        expect(delays['node-0'], 109);
        expect(delays['node-1'], 110);
        expect(delays['node-2'], 111);

        // Duplicate delay values emit zero notifications.
        delayNotifications = 0;
        batcher.enqueueDelay('node-0', 109);
        batcher.flush();
        expect(delayNotifications, 0);
      },
    );

    test(
      'coalesces requestTraffic with requests and respects external clear',
      () {
        final logs = <CoreLog>[].obs;
        final requests = <Map<String, dynamic>>[].obs;
        final dns = <Map<String, dynamic>>[].obs;
        final delays = <String, int>{}.obs;
        var requestNotifications = 0;
        final sub = requests.listen((_) => requestNotifications++);
        addTearDown(sub.cancel);

        final batcher = CoreEventBatcher(
          logs: logs,
          requests: requests,
          dnsQueries: dns,
          delays: delays,
          batchWindow: const Duration(milliseconds: 50),
        );
        addTearDown(batcher.dispose);

        batcher.enqueueRequest({'id': 'r1', 'upload': 0, 'download': 0});
        batcher.enqueueRequestTraffic([
          {'id': 'r1', 'upload': 10, 'download': 20},
        ]);
        batcher.flush();

        expect(requestNotifications, 1);
        expect(requests.single['upload'], 10);
        expect(requests.single['download'], 20);

        // External clear followed by traffic update must stay empty.
        requests.clear();
        requestNotifications = 0;
        batcher.enqueueRequestTraffic([
          {'id': 'r1', 'upload': 99, 'download': 99},
        ]);
        batcher.flush();
        expect(requests, isEmpty);
        expect(requestNotifications, 0);
      },
    );
  });

  group('CoreProxySelectionStore', () {
    test(
      'serializes concurrent writes, prunes deleted profiles, and recovers from malformed JSON',
      () async {
        final settings = SettingsService(memoryOnly: true);
        await settings.initialize();
        await settings.set('proxySelections', '{malformed');

        final store = CoreProxySelectionStore(settings);
        expect(store.forProfile('p1'), isEmpty);

        await Future.wait([
          store.remember('p1', 'Proxy', 'Tokyo'),
          store.remember('p1', 'Streaming', 'Osaka'),
          store.remember('p2', 'Proxy', 'Singapore'),
        ]);

        expect(store.forProfile('p1'), {
          'Proxy': 'Tokyo',
          'Streaming': 'Osaka',
        });
        expect(store.forProfile('p2'), {'Proxy': 'Singapore'});

        await store.removeProfiles({'p2'});
        final afterRemove =
            jsonDecode(settings.fields['proxySelections'] as String) as Map;
        expect(afterRemove.containsKey('p2'), isFalse);
        expect(afterRemove['p1'], {'Proxy': 'Tokyo', 'Streaming': 'Osaka'});

        // Pruning with all valid IDs is a no-op write.
        var writes = 0;
        final sub = settings.fields.listen((_) => writes++);
        addTearDown(sub.cancel);
        await store.prune({'p1'});
        expect(writes, 0);

        await store.prune({'other'});
        expect(writes, 1);
        expect(store.forProfile('p1'), isEmpty);
      },
    );
  });
}
