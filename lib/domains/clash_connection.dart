class ClashConnection {
  const ClashConnection({
    required this.id,
    required this.host,
    required this.network,
    required this.source,
    required this.destination,
    required this.rule,
    required this.chains,
    required this.upload,
    required this.download,
    required this.startedAt,
    this.process = '',
  });
  final String id, host, network, source, destination, rule, process;
  final List<String> chains;
  final int upload, download;
  final DateTime startedAt;

  @override
  bool operator ==(Object other) =>
      other is ClashConnection &&
      other.id == id &&
      other.host == host &&
      other.network == network &&
      other.source == source &&
      other.destination == destination &&
      other.rule == rule &&
      other.process == process &&
      other.upload == upload &&
      other.download == download &&
      other.startedAt == startedAt &&
      _listEquals(other.chains, chains);

  @override
  int get hashCode => Object.hash(
    id,
    host,
    network,
    source,
    destination,
    rule,
    process,
    upload,
    download,
    startedAt,
    Object.hashAll(chains),
  );
}

class CoreLog {
  const CoreLog({
    required this.level,
    required this.message,
    required this.time,
  });
  final String level, message;
  final DateTime time;

  @override
  bool operator ==(Object other) =>
      other is CoreLog &&
      other.level == level &&
      other.message == message &&
      other.time == time;

  @override
  int get hashCode => Object.hash(level, message, time);
}

bool _listEquals(List<String> a, List<String> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
