class ProxyNode {
  const ProxyNode({
    required this.name,
    required this.type,
    this.delay,
    this.alive = true,
  });
  final String name, type;
  final int? delay;
  final bool alive;

  @override
  bool operator ==(Object other) =>
      other is ProxyNode &&
      other.name == name &&
      other.type == type &&
      other.delay == delay &&
      other.alive == alive;

  @override
  int get hashCode => Object.hash(name, type, delay, alive);
}

class ProxyGroup {
  const ProxyGroup({
    required this.name,
    required this.type,
    required this.selected,
    required this.nodes,
  });
  final String name, type, selected;
  final List<ProxyNode> nodes;
  bool get selectable => type.toLowerCase() == 'selector';

  @override
  bool operator ==(Object other) =>
      other is ProxyGroup &&
      other.name == name &&
      other.type == type &&
      other.selected == selected &&
      _nodeListEquals(other.nodes, nodes);

  @override
  int get hashCode => Object.hash(name, type, selected, Object.hashAll(nodes));
}

bool _nodeListEquals(List<ProxyNode> a, List<ProxyNode> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
