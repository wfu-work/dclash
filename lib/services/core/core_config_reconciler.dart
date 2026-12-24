enum CoreConfigChangeTier {
  /// No core-affecting setting or profile revision changed.
  none,

  /// Can be applied live via lightweight runtime operations without rewriting
  /// `config.yaml`, calling `setupConfig`, or restarting the core process.
  liveRuntime,

  /// Can be applied by rebuilding `config.yaml` and invoking `setupConfig` on
  /// the existing runtime without restarting or re-elevating the process.
  hotReload,

  /// Requires tearing down and restarting the core process or Android VPN.
  fullRestart,
}

class CoreConfigSnapshot {
  const CoreConfigSnapshot({
    required this.fields,
    this.profileId,
    this.profileRevision = 0,
  });

  factory CoreConfigSnapshot.fromFields(
    Map<String, dynamic> fields, {
    String? profileId,
    int profileRevision = 0,
  }) => CoreConfigSnapshot(
    fields: {
      for (final key in trackedKeys)
        key: fields[key] is List
            ? List<String>.unmodifiable((fields[key] as List).cast<String>())
            : fields[key],
    },
    profileId: profileId,
    profileRevision: profileRevision,
  );

  static const trackedKeys = <String>[
    'mode',
    'mixedPort',
    'systemProxy',
    'tunEnabled',
    'allowLan',
    'ipv6',
    'logLevel',
    'stack',
    'dnsOverride',
    'tunOverride',
    'snifferOverride',
    'ntpOverride',
    'addedRules',
    'hosts',
    'controllerEnabled',
    'controllerPort',
    'bypassDomains',
    'accessControlEnabled',
    'accessControlMode',
    'accessControlPackages',
    'allowBypass',
    'unifiedDelay',
    'tcpConcurrent',
    'testUrl',
    'testTimeout',
    'scripts',
  ];

  final Map<String, dynamic> fields;
  final String? profileId;
  final int profileRevision;

  CoreConfigSnapshot withField(String key, dynamic value) =>
      CoreConfigSnapshot.fromFields(
        {...fields, key: value},
        profileId: profileId,
        profileRevision: profileRevision,
      );

  bool sameSettings(Map<String, dynamic> other) => trackedKeys.every(
    (key) => CoreConfigReconciler._sameValue(fields[key], other[key]),
  );
}

class CoreConfigPlan {
  const CoreConfigPlan({
    required this.tier,
    this.changedKeys = const <String>{},
    this.updateMode = false,
    this.updateSystemProxy = false,
    this.profileChanged = false,
  });

  final CoreConfigChangeTier tier;
  final Set<String> changedKeys;
  final bool updateMode;
  final bool updateSystemProxy;
  final bool profileChanged;
}

abstract final class CoreConfigReconciler {
  static const _alwaysRestartKeys = {'tunEnabled', 'stack', 'mixedPort'};

  static const _androidOnlyRestartKeys = {
    'systemProxy',
    'bypassDomains',
    'ipv6',
    'accessControlEnabled',
    'accessControlMode',
    'accessControlPackages',
    'allowBypass',
  };

  static const _hotReloadKeys = {
    'dnsOverride',
    'tunOverride',
    'snifferOverride',
    'ntpOverride',
    'addedRules',
    'hosts',
    'logLevel',
    'controllerEnabled',
    'controllerPort',
    'scripts',
    'allowLan',
    'unifiedDelay',
    'tcpConcurrent',
  };

  static CoreConfigPlan plan(
    CoreConfigSnapshot? applied,
    CoreConfigSnapshot desired, {
    required bool isAndroid,
    bool forceProfileApply = false,
  }) {
    if (applied == null) {
      return const CoreConfigPlan(
        tier: CoreConfigChangeTier.fullRestart,
        profileChanged: true,
      );
    }

    final changedKeys = <String>{};
    for (final key in CoreConfigSnapshot.trackedKeys) {
      if (!_sameValue(applied.fields[key], desired.fields[key])) {
        changedKeys.add(key);
      }
    }

    final profileChanged = applied.profileId != desired.profileId;
    final requiresRestart =
        profileChanged ||
        changedKeys.any(_alwaysRestartKeys.contains) ||
        (isAndroid && changedKeys.any(_androidOnlyRestartKeys.contains));
    if (requiresRestart) {
      return CoreConfigPlan(
        tier: CoreConfigChangeTier.fullRestart,
        changedKeys: Set<String>.unmodifiable(changedKeys),
        profileChanged: profileChanged,
      );
    }

    final updateSystemProxy =
        !isAndroid &&
        (changedKeys.contains('systemProxy') ||
            (changedKeys.contains('bypassDomains') &&
                desired.fields['systemProxy'] == true));
    final updateMode = changedKeys.contains('mode');
    final needsHotReload =
        forceProfileApply ||
        applied.profileRevision != desired.profileRevision ||
        changedKeys.any(
          (key) =>
              _hotReloadKeys.contains(key) || (!isAndroid && key == 'ipv6'),
        );

    if (needsHotReload) {
      return CoreConfigPlan(
        tier: CoreConfigChangeTier.hotReload,
        changedKeys: Set<String>.unmodifiable(changedKeys),
        updateSystemProxy: updateSystemProxy,
      );
    }

    if (changedKeys.isNotEmpty) {
      return CoreConfigPlan(
        tier: CoreConfigChangeTier.liveRuntime,
        changedKeys: Set<String>.unmodifiable(changedKeys),
        updateMode: updateMode,
        updateSystemProxy: updateSystemProxy,
      );
    }

    return const CoreConfigPlan(tier: CoreConfigChangeTier.none);
  }

  static bool _sameValue(Object? a, Object? b) {
    if (identical(a, b)) return true;
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (a[i] != b[i]) return false;
      }
      return true;
    }
    return a == b;
  }
}
