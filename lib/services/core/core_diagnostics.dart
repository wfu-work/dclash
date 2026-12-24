/// Owns the Go RPC contract. Controllers use named parameters and don't have
/// to distinguish the two versions of the service check response.
class CoreDiagnostics {
  const CoreDiagnostics(this._invoke);
  final Future<dynamic> Function(String, [dynamic]) _invoke;

  Future<Map?> probeUrl(Uri url, String proxy, int timeout) async =>
      await _invoke('probe', {
            'url': url.toString(),
            'proxy-name': proxy,
            'timeout': timeout,
            'max-body': 0,
          })
          as Map?;

  Future<Map?> explainRoute(Uri url) async =>
      await _invoke('explainRoute', {'url': url.toString()}) as Map?;

  Future<List<Map<String, dynamic>>> checkServices(
    List<String> names, {
    required String proxy,
    required int timeout,
  }) async {
    final result = await _invoke('serviceCheck', {
      'proxy-name': proxy,
      'names': names,
      'timeout': timeout,
    });
    final items = result is Map ? result['items'] : result;
    if (items is! List) {
      throw const FormatException('Invalid service check response');
    }
    return items.whereType<Map>().map(Map<String, dynamic>.from).toList();
  }

  Future<Map<String, dynamic>> outboundIp() async => Map<String, dynamic>.from(
    await _invoke('outboundIp', {
          'proxy-name': '',
          'urls': ['https://api.ipify.org?format=json'],
          'timeout': 8000,
        })
        as Map,
  );
}
