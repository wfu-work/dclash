typedef AppErrorHandler = void Function(Object error);
typedef AppNoticeHandler = void Function(String message);
typedef AppConfirmHandler =
    Future<bool> Function({required String title, required String message});

/// Decoupled UI-feedback port so services can surface errors, notices, and
/// confirmation prompts without importing widgets or touching `Get.context`.
class AppFeedback {
  AppErrorHandler? _onError;
  AppNoticeHandler? _onNotice;
  AppConfirmHandler? _onConfirm;

  bool get attached =>
      _onError != null || _onNotice != null || _onConfirm != null;

  void attach({
    required AppErrorHandler onError,
    required AppNoticeHandler onNotice,
    required AppConfirmHandler onConfirm,
  }) {
    _onError = onError;
    _onNotice = onNotice;
    _onConfirm = onConfirm;
  }

  void detach() {
    _onError = null;
    _onNotice = null;
    _onConfirm = null;
  }

  void reportError(Object error) => _onError?.call(error);

  void reportNotice(String message) => _onNotice?.call(message);

  Future<bool?> confirm({required String title, required String message}) {
    final handler = _onConfirm;
    if (handler == null) return Future<bool?>.value(null);
    return handler(title: title, message: message);
  }
}
