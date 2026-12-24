import 'dart:async';

import 'package:get/get.dart';

import '../../platform/core_error.dart';
import '../../platform/core_lifecycle.dart';

/// Bounded exponential-backoff recovery controller for unexpected core exits.
class CoreRecoveryController {
  CoreRecoveryController({
    required this.canSchedule,
    required this.isRunning,
    required this.requestStart,
    required this.requestStop,
    required this.markFailed,
    required this.onError,
    this.baseDelay = const Duration(seconds: 1),
    this.stablePeriod = const Duration(seconds: 30),
    this.maxAttempts = 3,
  });

  final bool Function() canSchedule;
  final bool Function() isRunning;
  final Future<void> Function() requestStart;
  final Future<void> Function() requestStop;
  final void Function() markFailed;
  final void Function(Object error) onError;
  final Duration baseDelay;
  final Duration stablePeriod;
  final int maxAttempts;

  final recovering = false.obs;
  final recoveryExhausted = false.obs;
  final recoveryAttempt = 0.obs;

  Timer? _timer;
  Timer? _stableTimer;
  int _generation = 0;

  static bool isNonRecoverable(Object error) =>
      requiresUserAction(classifyCoreError(error));

  static bool requiresUserAction(CoreErrorCategory? category) {
    switch (category) {
      case CoreErrorCategory.portConflict:
      case CoreErrorCategory.configuration:
      case CoreErrorCategory.permission:
      case CoreErrorCategory.systemProxy:
      case CoreErrorCategory.tun:
      case CoreErrorCategory.profile:
      case CoreErrorCategory.maintenance:
      case CoreErrorCategory.unsupported:
        return true;
      case null:
      case CoreErrorCategory.process:
      case CoreErrorCategory.timeout:
      case CoreErrorCategory.connection:
      case CoreErrorCategory.unknown:
        return false;
    }
  }

  /// Both early startup failures and runtime crashes must finish cleanup
  /// before retrying. A user intent issued during cleanup owns the result.
  Future<void> handleFailure(
    CoreLifecycle lifecycle,
    Object error, {
    required bool duringStart,
  }) async {
    final retry = lifecycle.desired && !isNonRecoverable(error);
    if (duringStart) {
      // Startup already reported the failure and tore down its resources.
      if (!retry || recovering.value) return;
    } else {
      onError(error);
      markFailed();
    }
    final cleanup = lifecycle.request(false);
    final revision = lifecycle.revision;
    try {
      await cleanup;
    } catch (failure) {
      if (lifecycle.revision == revision) onError(failure);
      return;
    }
    if (lifecycle.revision != revision || lifecycle.desired) return;
    markFailed();
    if (retry) schedule();
  }

  void schedule() {
    if (!canSchedule()) return;
    if (recoveryAttempt.value >= maxAttempts) {
      recovering.value = false;
      recoveryExhausted.value = true;
      final generation = _generation;
      unawaited(
        requestStop()
            .then<void>((_) {
              if (generation == _generation) markFailed();
            })
            .catchError(onError),
      );
      return;
    }
    final attempt = recoveryAttempt.value + 1;
    recoveryAttempt.value = attempt;
    recovering.value = true;
    recoveryExhausted.value = false;
    final generation = ++_generation;
    final multiplier = 1 << (attempt - 1);
    _timer?.cancel();
    _timer = Timer(
      baseDelay * multiplier,
      () => unawaited(_run(generation, attempt)),
    );
  }

  Future<void> _run(int generation, int attempt) async {
    if (generation != _generation || !canSchedule()) return;
    _timer = null;
    try {
      await requestStart();
      if (generation == _generation) recovering.value = false;
    } catch (error) {
      if (generation != _generation) return;
      onError(error);
      if (isNonRecoverable(error) || attempt >= maxAttempts) {
        await _stopAfterFailure(generation);
      } else {
        // The failed start leaves the lifecycle intent active. Return to the
        // stopped state before scheduling the next bounded retry.
        try {
          await requestStop();
        } catch (cleanup) {
          onError(cleanup);
          await _stopAfterFailure(generation);
          return;
        }
        if (generation == _generation) {
          markFailed();
          schedule();
        }
      }
    }
  }

  Future<void> _stopAfterFailure(int generation) async {
    if (generation != _generation) return;
    recovering.value = false;
    recoveryExhausted.value = true;
    try {
      await requestStop();
    } catch (error) {
      onError(error);
    }
    if (generation == _generation) markFailed();
  }

  void markHealthyStart() {
    recovering.value = false;
    recoveryExhausted.value = false;
    _stableTimer?.cancel();
    _stableTimer = Timer(stablePeriod, () {
      if (isRunning() && !recovering.value) recoveryAttempt.value = 0;
    });
  }

  void cancel({required bool resetAttempt}) {
    _generation++;
    _timer?.cancel();
    _timer = null;
    recovering.value = false;
    recoveryExhausted.value = false;
    if (resetAttempt) recoveryAttempt.value = 0;
  }

  void dispose() {
    cancel(resetAttempt: true);
    _stableTimer?.cancel();
    _stableTimer = null;
  }
}
