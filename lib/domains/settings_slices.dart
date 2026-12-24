/// Immutable, typed slices over [SettingsService] so callers can read domain
/// preferences without stringly-typed map indexing and untrusted casts.
class AppearanceSettings {
  const AppearanceSettings({
    required this.themeMode,
    required this.accent,
    required this.pureBlack,
    required this.motionPreference,
    required this.fontFamily,
    required this.locale,
  });

  factory AppearanceSettings.fromMap(Map<String, dynamic> fields) =>
      AppearanceSettings(
        themeMode: fields['themeMode'] as String? ?? 'system',
        accent: fields['accent'] as String? ?? 'blue',
        pureBlack: fields['pureBlack'] == true,
        motionPreference: fields['motionPreference'] as String? ?? 'system',
        fontFamily: fields['fontFamily'] as String? ?? 'system',
        locale: fields['locale'] as String? ?? 'zh_CN',
      );

  final String themeMode;
  final String accent;
  final bool pureBlack;
  final String motionPreference;
  final String fontFamily;
  final String locale;

  @override
  bool operator ==(Object other) =>
      other is AppearanceSettings &&
      other.themeMode == themeMode &&
      other.accent == accent &&
      other.pureBlack == pureBlack &&
      other.motionPreference == motionPreference &&
      other.fontFamily == fontFamily &&
      other.locale == locale;

  @override
  int get hashCode => Object.hash(
    themeMode,
    accent,
    pureBlack,
    motionPreference,
    fontFamily,
    locale,
  );
}

class NetworkSettings {
  const NetworkSettings({
    required this.mode,
    required this.mixedPort,
    required this.systemProxy,
    required this.tunEnabled,
    required this.allowLan,
    required this.ipv6,
    required this.logLevel,
    required this.stack,
    required this.dnsOverride,
    required this.tunOverride,
    required this.snifferOverride,
    required this.ntpOverride,
    required this.addedRules,
    required this.hosts,
    required this.controllerEnabled,
    required this.controllerPort,
    required this.bypassDomains,
    required this.accessControlEnabled,
    required this.accessControlMode,
    required this.accessControlPackages,
    required this.allowBypass,
    required this.unifiedDelay,
    required this.tcpConcurrent,
    required this.testUrl,
    required this.testTimeout,
  });

  factory NetworkSettings.fromMap(Map<String, dynamic> fields) =>
      NetworkSettings(
        mode: fields['mode'] as String? ?? 'rule',
        mixedPort: (fields['mixedPort'] as num?)?.toInt() ?? 7890,
        systemProxy: fields['systemProxy'] == true,
        tunEnabled: fields['tunEnabled'] == true,
        allowLan: fields['allowLan'] == true,
        ipv6: fields['ipv6'] == true,
        logLevel: fields['logLevel'] as String? ?? 'info',
        stack: fields['stack'] as String? ?? 'mixed',
        dnsOverride: fields['dnsOverride'] as String? ?? '',
        tunOverride: fields['tunOverride'] as String? ?? '',
        snifferOverride: fields['snifferOverride'] as String? ?? '',
        ntpOverride: fields['ntpOverride'] as String? ?? '',
        addedRules: fields['addedRules'] as String? ?? '',
        hosts: fields['hosts'] as String? ?? '',
        controllerEnabled: fields['controllerEnabled'] == true,
        controllerPort: (fields['controllerPort'] as num?)?.toInt() ?? 19090,
        bypassDomains: List<String>.unmodifiable(
          (fields['bypassDomains'] as List? ?? const <String>[])
              .whereType<String>(),
        ),
        accessControlEnabled: fields['accessControlEnabled'] == true,
        accessControlMode:
            fields['accessControlMode'] as String? ?? 'rejectSelected',
        accessControlPackages: List<String>.unmodifiable(
          (fields['accessControlPackages'] as List? ?? const <String>[])
              .whereType<String>(),
        ),
        allowBypass: fields['allowBypass'] != false,
        unifiedDelay: fields['unifiedDelay'] != false,
        tcpConcurrent: fields['tcpConcurrent'] != false,
        testUrl:
            fields['testUrl'] as String? ??
            'https://www.gstatic.com/generate_204',
        testTimeout: (fields['testTimeout'] as num?)?.toInt() ?? 5000,
      );

  final String mode;
  final int mixedPort;
  final bool systemProxy;
  final bool tunEnabled;
  final bool allowLan;
  final bool ipv6;
  final String logLevel;
  final String stack;
  final String dnsOverride;
  final String tunOverride;
  final String snifferOverride;
  final String ntpOverride;
  final String addedRules;
  final String hosts;
  final bool controllerEnabled;
  final int controllerPort;
  final List<String> bypassDomains;
  final bool accessControlEnabled;
  final String accessControlMode;
  final List<String> accessControlPackages;
  final bool allowBypass;
  final bool unifiedDelay;
  final bool tcpConcurrent;
  final String testUrl;
  final int testTimeout;

  @override
  bool operator ==(Object other) =>
      other is NetworkSettings &&
      other.mode == mode &&
      other.mixedPort == mixedPort &&
      other.systemProxy == systemProxy &&
      other.tunEnabled == tunEnabled &&
      other.allowLan == allowLan &&
      other.ipv6 == ipv6 &&
      other.logLevel == logLevel &&
      other.stack == stack &&
      other.dnsOverride == dnsOverride &&
      other.tunOverride == tunOverride &&
      other.snifferOverride == snifferOverride &&
      other.ntpOverride == ntpOverride &&
      other.addedRules == addedRules &&
      other.hosts == hosts &&
      other.controllerEnabled == controllerEnabled &&
      other.controllerPort == controllerPort &&
      _listEquals(other.bypassDomains, bypassDomains) &&
      other.accessControlEnabled == accessControlEnabled &&
      other.accessControlMode == accessControlMode &&
      _listEquals(other.accessControlPackages, accessControlPackages) &&
      other.allowBypass == allowBypass &&
      other.unifiedDelay == unifiedDelay &&
      other.tcpConcurrent == tcpConcurrent &&
      other.testUrl == testUrl &&
      other.testTimeout == testTimeout;

  @override
  int get hashCode => Object.hashAll([
    mode,
    mixedPort,
    systemProxy,
    tunEnabled,
    allowLan,
    ipv6,
    logLevel,
    stack,
    dnsOverride,
    tunOverride,
    snifferOverride,
    ntpOverride,
    addedRules,
    hosts,
    controllerEnabled,
    controllerPort,
    Object.hashAll(bypassDomains),
    accessControlEnabled,
    accessControlMode,
    Object.hashAll(accessControlPackages),
    allowBypass,
    unifiedDelay,
    tcpConcurrent,
    testUrl,
    testTimeout,
  ]);
}

class ObservabilitySettings {
  const ObservabilitySettings({
    required this.historyRetentionDays,
    required this.recordTraffic,
    required this.recordTimeline,
    required this.recordNodeQuality,
    required this.recordHealthHistory,
    required this.pollIntervalSeconds,
    required this.backgroundIntervalSeconds,
    required this.reduceBackgroundRefresh,
  });

  factory ObservabilitySettings.fromMap(Map<String, dynamic> fields) =>
      ObservabilitySettings(
        historyRetentionDays:
            (fields['historyRetentionDays'] as num?)?.toInt() ?? 30,
        recordTraffic: fields['recordTraffic'] != false,
        recordTimeline: fields['recordTimeline'] != false,
        recordNodeQuality: fields['recordNodeQuality'] != false,
        recordHealthHistory: fields['recordHealthHistory'] != false,
        pollIntervalSeconds:
            (fields['pollIntervalSeconds'] as num?)?.toInt() ?? 1,
        backgroundIntervalSeconds:
            (fields['backgroundIntervalSeconds'] as num?)?.toInt() ?? 5,
        reduceBackgroundRefresh: fields['reduceBackgroundRefresh'] != false,
      );

  final int historyRetentionDays;
  final bool recordTraffic;
  final bool recordTimeline;
  final bool recordNodeQuality;
  final bool recordHealthHistory;
  final int pollIntervalSeconds;
  final int backgroundIntervalSeconds;
  final bool reduceBackgroundRefresh;

  @override
  bool operator ==(Object other) =>
      other is ObservabilitySettings &&
      other.historyRetentionDays == historyRetentionDays &&
      other.recordTraffic == recordTraffic &&
      other.recordTimeline == recordTimeline &&
      other.recordNodeQuality == recordNodeQuality &&
      other.recordHealthHistory == recordHealthHistory &&
      other.pollIntervalSeconds == pollIntervalSeconds &&
      other.backgroundIntervalSeconds == backgroundIntervalSeconds &&
      other.reduceBackgroundRefresh == reduceBackgroundRefresh;

  @override
  int get hashCode => Object.hash(
    historyRetentionDays,
    recordTraffic,
    recordTimeline,
    recordNodeQuality,
    recordHealthHistory,
    pollIntervalSeconds,
    backgroundIntervalSeconds,
    reduceBackgroundRefresh,
  );
}

bool _listEquals(List<String> a, List<String> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// View preferences are independent of the active core configuration.
typedef ProxyViewSettings = ({
  String sort,
  String layout,
  bool hideUnavailable,
});

ProxyViewSettings proxyViewSettings(Map<String, dynamic> values) => (
  sort: values['proxySort'] as String,
  layout: values['proxyLayout'] as String,
  hideUnavailable: values['hideUnavailable'] as bool,
);

typedef TraySettings = ({
  String themeMode,
  String accent,
  String mode,
  bool systemProxy,
  bool tunEnabled,
  bool allowLan,
  bool minimizeToTray,
  bool launchAtLogin,
});

TraySettings traySettings(Map<String, dynamic> values) => (
  themeMode: values['themeMode'] as String,
  accent: values['accent'] as String,
  mode: values['mode'] as String,
  systemProxy: values['systemProxy'] as bool,
  tunEnabled: values['tunEnabled'] as bool,
  allowLan: values['allowLan'] as bool,
  minimizeToTray: values['minimizeToTray'] as bool,
  launchAtLogin: values['launchAtLogin'] as bool,
);

typedef ShortcutSettings = ({
  bool enabled,
  String window,
  String connection,
  String mode,
});

ShortcutSettings shortcutSettings(Map<String, dynamic> values) => (
  enabled: values['shortcutsEnabled'] as bool,
  window: values['shortcutWindow'] as String,
  connection: values['shortcutConnection'] as String,
  mode: values['shortcutMode'] as String,
);
