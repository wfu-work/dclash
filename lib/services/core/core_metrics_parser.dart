import '../../domains/clash_connection.dart';

Map<String, dynamic> coreMap(dynamic value) =>
    value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

int coreInteger(dynamic value) =>
    value is num ? value.toInt() : int.tryParse('$value') ?? 0;

ClashConnection parseConnection(Map c, {DateTime? startedAt}) {
  final meta = c['metadata'];
  final metadata = meta is Map ? meta : const {};
  String firstValue(String first, String fallback) {
    final text = '${metadata[first] ?? ''}';
    return text.isNotEmpty ? text : '${metadata[fallback] ?? ''}';
  }

  return ClashConnection(
    id: '${c['id'] ?? ''}',
    host: firstValue('host', 'destinationIP'),
    network: '${metadata['network'] ?? ''}',
    source: '${metadata['sourceIP'] ?? ''}:${metadata['sourcePort'] ?? ''}',
    destination:
        '${metadata['destinationIP'] ?? ''}:${metadata['destinationPort'] ?? ''}',
    rule: '${c['rule'] ?? ''}',
    chains: (c['chains'] as List? ?? []).whereType<String>().toList(),
    upload: coreInteger(c['upload']),
    download: coreInteger(c['download']),
    startedAt:
        startedAt ?? DateTime.tryParse('${c['start']}') ?? DateTime.now(),
    process: firstValue('process', 'processPath'),
  );
}

int memoryBytes(Map<String, dynamic> stats) {
  final rss = coreInteger(stats['rss']);
  return rss > 0
      ? rss
      : coreInteger(stats['heapInuse']) +
            coreInteger(stats['stackInuse']) +
            coreInteger(stats['runtimeOther']);
}

/// Reuse parsed native timestamps across adjacent snapshots only. Never keep
/// the raw metadata, counters or a cache of every connection ever observed.
class ConnectionSnapshotParser {
  Map<String, DateTime> _starts = const {};

  void clear() => _starts = const {};

  List<ClashConnection> parse(Map<String, dynamic> snapshot) {
    final starts = <String, DateTime>{};
    final connections = <ClashConnection>[];
    final rows = snapshot['connections'];
    if (rows is List) {
      for (final row in rows.whereType<Map>().take(10000)) {
        final key = '${row['start']}';
        final time = _starts[key] ?? DateTime.tryParse(key);
        if (time != null && key.length <= 64) starts[key] = time;
        connections.add(
          parseConnection(row, startedAt: time ?? DateTime.now()),
        );
      }
    }
    _starts = starts;
    return connections;
  }
}
