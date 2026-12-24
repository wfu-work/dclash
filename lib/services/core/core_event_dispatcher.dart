import 'package:get/get.dart';

import '../../domains/clash_connection.dart';
import '../../domains/traffic_statistics.dart';
import '../../platform/core_rpc.dart';
import 'core_event_batcher.dart';
import 'core_metrics_parser.dart';

/// Decodes the native event contract. Accounting receives every counter,
/// independently of the bounded request history used for display.
class CoreEventDispatcher {
  CoreEventDispatcher({
    required this.batcher,
    required this.trafficUpdate,
    required this.onRoute,
    required this.onLoaded,
    required this.onError,
    required this.onStop,
    required this.onCrash,
  });
  final CoreEventBatcher batcher;
  final Rxn<CoreTrafficUpdate> trafficUpdate;
  final void Function(Map<String, dynamic>) onRoute;
  final void Function() onLoaded;
  final void Function(Object) onError;
  final void Function() onStop;
  final void Function(CoreException) onCrash;

  void dispatch(Map<String, dynamic> event, int session) {
    final type = event['type'];
    final rawData = event['data'];
    final data = rawData is Map<String, dynamic> ? rawData : coreMap(rawData);
    switch (type) {
      case 'log':
        batcher.enqueueLog(
          CoreLog(
            level: '${data['LogLevel'] ?? data['level'] ?? 'info'}',
            message:
                '${data['Payload'] ?? data['payload'] ?? data['message'] ?? event['data']}',
            time: DateTime.now(),
          ),
        );
      case 'request':
        batcher.enqueueRequest(data);
        trafficUpdate.value = CoreTrafficUpdate(
          session: session,
          connections: [parseConnection(data)],
        );
      case 'dns':
        batcher.enqueueDns(data);
      case 'delay':
        final name = data['name'];
        if (name is String) {
          batcher.enqueueDelay(name, coreInteger(data['value']));
        }
      case 'loaded':
        onLoaded();
      case 'routeChanged':
        onRoute(data);
      case 'requestTraffic':
        final updates = event['data'];
        if (updates is List) {
          final rawUpdates = updates.whereType<Map>();
          trafficUpdate.value = CoreTrafficUpdate(
            session: session,
            counters: [
              for (final raw in rawUpdates)
                ConnectionTrafficCounter(
                  '${raw['id'] ?? ''}',
                  coreInteger(raw['upload']),
                  coreInteger(raw['download']),
                ),
            ],
          );
          batcher.enqueueRequestTraffic(rawUpdates);
        }
      case 'geoUpdate':
        if (data['error'] is String && (data['error'] as String).isNotEmpty) {
          onError(data['error']);
        }
      case 'stopped':
        // An Android notification or tile changed the user's intent.
        onStop();
      case 'crash':
        final crashCode =
            event['code'] is String && (event['code'] as String).isNotEmpty
            ? event['code'] as String
            : 'process_exit';
        final failure = CoreException(
          crashCode,
          '${event['data'] ?? 'Core stopped unexpectedly'}',
        );
        onCrash(failure);
    }
  }
}
