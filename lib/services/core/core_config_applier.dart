import 'dart:io';

import 'package:path/path.dart' as p;

import '../../domains/clash_profile.dart';
import '../../platform/core_rpc.dart';
import '../../platform/core_runtime.dart';
import '../../storage/atomic_file.dart';
import '../config_builder.dart';
import '../profile_service.dart';
import 'core_proxy_selection_store.dart';

/// Both first launch and hot reload use the same effective config and restore
/// only explicit node selections. A rejected configuration never replaces the
/// last file accepted by the runtime.
class CoreConfigApplier {
  CoreConfigApplier(this.profiles, this.selections);

  final ProfileService profiles;
  final CoreProxySelectionStore selections;

  /// Returns false when an intent was superseded before the RPC. Once the
  /// runtime accepts a configuration, the next intent must reconcile from it.
  Future<bool> apply({
    required Directory home,
    required ClashProfile profile,
    required Map<String, dynamic> fields,
    required CoreRuntime runtime,
    required bool Function() isCurrent,
  }) async {
    final content = await ConfigBuilder.build(
      await profiles.readContent(profile),
      fields,
      script: profile.script,
      sharedScriptIds: profile.sharedScriptIds,
      profileRules: profile.standardRules,
      matchTarget: profile.matchTarget,
    );
    if (!isCurrent()) return false;
    final file = File(p.join(home.path, 'config.yaml'));
    final previous = await file.exists() ? await file.readAsBytes() : null;
    if (!isCurrent()) return false;
    await writePrivateText(file, content);
    var accepted = false;
    try {
      if (!isCurrent()) return false;
      final saved = selections.forProfile(profile.id);
      fields['selectedMap'] = saved;
      final result = await runtime.invoke('setupConfig', {
        'selected-map': saved,
        'test-url': fields['testUrl'] ?? 'https://www.gstatic.com/generate_204',
      });
      if (result is String && result.isNotEmpty) {
        throw CoreException('core_error', result);
      }
      accepted = true;
      return true;
    } finally {
      if (!accepted) {
        if (previous != null) {
          await writePrivateAtomic(file, previous);
        } else if (await file.exists()) {
          await file.delete();
        }
      }
    }
  }
}
