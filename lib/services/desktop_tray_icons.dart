import 'dart:typed_data';
import 'dart:ui' as ui;

import '../configs/theme/app_icon_paths.dart';
import '../configs/theme/app_icons.dart';

/// One atlas readback per process. Native menus tint the masks at draw time,
/// including when a menu is opened after a system appearance change.
abstract final class DesktopTrayIcons {
  static final masks = _render();

  static Future<Map<String, Uint8List>> _render() async {
    const icons = {
      'cloud': AppIcons.cloud,
      'power': AppIcons.power,
      'show': AppIcons.eye,
      'hide': AppIcons.eyeOff,
      'route': AppIcons.route,
      'server': AppIcons.server,
      'globe': AppIcons.globe,
      'shield': AppIcons.shield,
      'network': AppIcons.connections,
      'minimize': AppIcons.minusCircle,
      'startup': AppIcons.playCircle,
      'theme': AppIcons.palette,
      'quit': AppIcons.close,
    };
    const size = 48;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder)..scale(size / 24);
    for (final icon in icons.values) {
      AppIconPaths.resolve(icon)!.paint(canvas, ui.Paint(), 1.65);
      canvas.translate(0, 24);
    }
    final picture = recorder.endRecording();
    try {
      final image = await picture.toImage(size, size * icons.length);
      try {
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        if (bytes == null) return const {};
        var offset = 3;
        final masks = <String, Uint8List>{};
        for (final name in icons.keys) {
          final alpha = Uint8List(size * size);
          for (var i = 0; i < alpha.length; i++, offset += 4) {
            alpha[i] = bytes.getUint8(offset);
          }
          masks[name] = alpha;
        }
        return masks;
      } finally {
        image.dispose();
      }
    } finally {
      picture.dispose();
    }
  }
}
