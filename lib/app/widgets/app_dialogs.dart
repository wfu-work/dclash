import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../platform/port_conflict.dart';
import 'app_message.dart';
import 'app_motion.dart';

abstract final class AppDialogs {
  static Future<T?> _showAnimatedDialog<T>({
    required BuildContext context,
    required WidgetBuilder builder,
  }) {
    final motion = AppMotion.of(context);
    if (motion.reduced) {
      return showDialog<T>(context: context, builder: builder);
    }
    return showGeneralDialog<T>(
      context: context,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.black54,
      transitionDuration: AppMotionTokens.popupEnter,
      pageBuilder: (dialogContext, _, _) => builder(dialogContext),
      transitionBuilder: (dialogContext, animation, _, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: AppMotionTokens.enterCurve,
          reverseCurve: AppMotionTokens.exitCurve,
        );
        return FadeTransition(
          opacity: curved,
          child: Transform.translate(
            offset: Offset(0, AppMotionTokens.slidePopupY * (1 - curved.value)),
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.97, end: 1.0).animate(curved),
              child: child,
            ),
          ),
        );
      },
    );
  }

  static Future<String?> prompt(
    BuildContext context, {
    required String title,
    String initialValue = '',
    bool multiline = false,
    bool obscureText = false,
    String? hint,
  }) async {
    final controller = TextEditingController(text: initialValue);
    try {
      return await _showAnimatedDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: multiline ? 640 : 420,
            child: TextField(
              controller: controller,
              autofocus: true,
              obscureText: obscureText,
              enableSuggestions: !obscureText,
              autocorrect: !obscureText,
              minLines: multiline ? 10 : 1,
              maxLines: multiline ? 20 : 1,
              style: multiline
                  ? const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13)
                  : null,
              decoration: InputDecoration(hintText: hint),
              onSubmitted: multiline
                  ? null
                  : (value) => Navigator.pop(context, value),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text('cancel'.tr),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, controller.text),
              child: Text('save'.tr),
            ),
          ],
        ),
      );
    } finally {
      // The route owns its text field until its closing animation completes.
      await Future<void>.delayed(
        const Duration(milliseconds: 400),
        controller.dispose,
      );
    }
  }

  static Future<bool> confirm(
    BuildContext context, {
    required String title,
    required String message,
  }) async =>
      await _showAnimatedDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text('cancel'.tr),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text('confirm'.tr),
            ),
          ],
        ),
      ) ??
      false;
}

void showAppError(BuildContext context, Object error) {
  if (error is PortConflictException) {
    final conflict = error.conflict;
    final occupant = conflict.formattedOccupant;
    final message = occupant != null
        ? 'portConflictMessageWithProcess'.trParams({
            'process': occupant,
            'port': '${conflict.port}',
          })
        : 'portConflictMessageGeneric'.trParams({'port': '${conflict.port}'});
    AppMessage.error(context, message);
    return;
  }
  AppMessage.error(context, error);
}
