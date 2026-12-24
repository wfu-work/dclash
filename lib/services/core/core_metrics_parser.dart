import '../../domains/clash_connection.dart';

Map<String, dynamic> coreMap(dynamic value) =>
    value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

int coreInteger(dynamic value) =>
    value is num ? value.toInt() : int.tryParse('$value') ?? 0;

ClashConnection parseConnection(Map c) {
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
    startedAt: DateTime.tryParse('${c['start']}') ?? DateTime.now(),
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

List<ClashConnection> parseConnections(Map<String, dynamic> snapshot) =>
    (snapshot['connections'] as List? ?? [])
        .whereType<Map>()
        .take(10000)
        .map(parseConnection)
        .toList();
