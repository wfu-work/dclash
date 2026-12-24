import '../settings_service.dart';
import 'core_config_reconciler.dart';

/// Desktop tray, dashboard and settings page share one serialized
/// save/apply/rollback operation. Never undo a newer write or restore.
class RuntimeSettings {
  RuntimeSettings(this.settings, this.apply);
  final SettingsService settings;
  final Future<void> Function() apply;
  Future<void> _pending = Future.value();

  bool handles(String key) => CoreConfigSnapshot.trackedKeys.contains(key);

  Future<void> set(String key, dynamic value) {
    final operation = _pending.then((_) async {
      final undo = await settings.setReversibly(key, value);
      if (undo == null) return;
      try {
        await apply();
      } catch (error) {
        try {
          await undo();
        } catch (rollback) {
          throw StateError('Apply failed: $error. Rollback failed: $rollback');
        }
        rethrow;
      }
    });
    _pending = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }
}
