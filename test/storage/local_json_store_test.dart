import 'dart:convert';
import 'dart:io';

import 'package:dclash_flutter/domains/network_health.dart';
import 'package:dclash_flutter/domains/network_health_report.dart';
import 'package:dclash_flutter/domains/network_timeline.dart';
import 'package:dclash_flutter/domains/traffic_statistics.dart';
import 'package:dclash_flutter/services/core_service.dart';
import 'package:dclash_flutter/services/health_history_service.dart';
import 'package:dclash_flutter/services/network_timeline_service.dart';
import 'package:dclash_flutter/services/node_quality_service.dart';
import 'package:dclash_flutter/services/profile_service.dart';
import 'package:dclash_flutter/services/settings_service.dart';
import 'package:dclash_flutter/services/traffic_statistics_service.dart';
import 'package:dclash_flutter/storage/local_json_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/traffic_fixture.dart';

class _LegacyPreferences implements SharedPreferences {
  final values = <String, String>{};
  int writes = 0;

  @override
  String? getString(String key) => values[key];

  @override
  Future<bool> setString(String key, String value) async {
    writes++;
    values[key] = value;
    return true;
  }

  @override
  Future<bool> remove(String key) async {
    values.remove(key);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('dclash-store-test-');
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  test(
    'PrivateFileJsonStore persists private files and migrates legacy SharedPreferences once',
    () async {
      final legacy = _LegacyPreferences();
      legacy.values['legacy.key'] = '{"version":1,"migrated":true}';

      final store = PrivateFileJsonStore(
        directory: directory,
        filename: 'telemetry.v1.json',
        legacyPreferences: () async => legacy,
        legacyKey: 'legacy.key',
      );

      final firstRead = await store.read();
      expect(firstRead, '{"version":1,"migrated":true}');
      expect(legacy.values.containsKey('legacy.key'), isFalse);

      final file = File('${directory.path}/telemetry.v1.json');
      expect(await file.exists(), isTrue);
      if (!Platform.isWindows) {
        final mode = (await file.stat()).mode & 0x1ff;
        expect(mode, 0x180);
      }

      // Subsequent writes stay in the private file and ignore legacy prefs.
      await store.write('{"version":1,"updated":true}');
      legacy.values['legacy.key'] = '{"stale":true}';
      expect(await store.read(), '{"version":1,"updated":true}');
      expect(legacy.writes, 0);

      await store.delete();
      expect(await file.exists(), isFalse);
    },
  );

  test(
    'telemetry services persist to private directory files without writing SharedPreferences',
    () async {
      final legacy = _LegacyPreferences();
      final settings = SettingsService(memoryOnly: true);
      await settings.initialize();
      final core = CoreService(ProfileService(), settings);
      final now = DateTime.now().toUtc();

      final traffic = TrafficStatisticsService(
        core,
        directory: directory,
        preferences: legacy,
        clock: () => now,
      );
      await traffic.initialize();
      trafficBaseline(core);
      trafficSample(core, upload: 512, download: 1024);
      await traffic.flush();

      final quality = NodeQualityService(
        core,
        directory: directory,
        preferences: legacy,
        clock: () => now,
      );
      await quality.initialize();
      core.delays['Tokyo'] = 48;
      await quality.flush();

      final health = HealthHistoryService(
        directory: directory,
        preferences: legacy,
        settings: settings,
      );
      await health.initialize();
      await health.add(
        HealthReportEntry.capture(
          id: 'h1',
          checkedAt: now,
          target: 'https://example.com',
          results: {
            for (final check in HealthCheck.values)
              check: const HealthResult(HealthStatus.passed, 'ok'),
          },
        ),
      );

      final timeline = NetworkTimelineService(
        core,
        settings,
        health,
        traffic,
        directory: directory,
        preferences: legacy,
        clock: () => now,
      );
      await timeline.initialize();
      timeline.add(
        kind: TimelineKind.core,
        severity: TimelineSeverity.info,
        titleKey: 'timelineCoreStatus',
        occurredAt: now,
      );
      await timeline.flush();

      // Zero writes went to SharedPreferences; all 4 wrote to private files.
      expect(legacy.writes, 0);
      final files = Directory('${directory.path}/telemetry')
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .toSet();
      expect(
        files,
        containsAll([
          'traffic_statistics.v1.json',
          'node_quality.v1.json',
          'health_history.v1.json',
          'network_timeline.v1.json',
        ]),
      );

      // Reopen from private files and confirm round-trip durability.
      final traffic2 = TrafficStatisticsService(
        core,
        directory: directory,
        clock: () => now,
      );
      await traffic2.initialize();
      expect(traffic2.usage(TrafficPeriod.today).total, 1536);

      final quality2 = NodeQualityService(
        core,
        directory: directory,
        clock: () => now,
      );
      await quality2.initialize();
      expect(quality2.summaries(const Duration(days: 1)).single.lastDelay, 48);

      final health2 = HealthHistoryService(
        directory: directory,
        settings: settings,
      );
      await health2.initialize();
      expect(health2.entries.single.id, 'h1');

      final timeline2 = NetworkTimelineService(
        core,
        settings,
        health2,
        traffic2,
        directory: directory,
        clock: () => now,
      );
      await timeline2.initialize();
      expect(timeline2.entries.single.titleKey, 'timelineCoreStatus');
      expect(
        jsonDecode(
          await File(
            '${directory.path}/telemetry/traffic_statistics.v1.json',
          ).readAsString(),
        )['version'],
        1,
      );

      timeline2.onClose();
      timeline.onClose();
      health2.onClose();
      health.onClose();
      quality2.onClose();
      quality.onClose();
      traffic2.onClose();
      traffic.onClose();
      await Future.wait([
        timeline2.flush(),
        timeline.flush(),
        quality2.flush(),
        quality.flush(),
        traffic2.flush(),
        traffic.flush(),
      ]);
      await core.disposeRuntime();
    },
  );
}
