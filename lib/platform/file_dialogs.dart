import 'dart:io';
import 'dart:typed_data';

import 'package:android_file_picker/android_file_picker.dart';
import 'package:file_picker_platform_interface/file_picker_platform_interface.dart';
import 'package:file_selector/file_selector.dart';

/// Android's document provider writes the bytes itself. Some providers return
/// only a document path, so the URI scheme cannot identify who owns the write.
typedef SaveTarget = ({String location, bool written});

Future<String?> pickLocalFile(List<String> extensions) async {
  if (Platform.isAndroid) {
    // Ask for a cached file. Callers check its size before reading into memory.
    final file = await FilePickerAndroid().pickFile(
      type: FileType.custom,
      allowedExtensions: extensions,
    );
    if (file == null) return null;
    final path = file.path;
    if (path == null || path.isEmpty) {
      throw const FileSystemException('The selected file cannot be read.');
    }
    return path;
  }
  final file = await openFile(acceptedTypeGroups: _types(extensions));
  return file?.path;
}

Future<SaveTarget?> pickSaveTarget({
  required String dialogTitle,
  required String fileName,
  required Uint8List bytes,
  String? extension,
}) async {
  if (Platform.isAndroid) {
    final uri = await FilePickerAndroid().saveFile(
      dialogTitle: dialogTitle,
      fileName: fileName,
      bytes: bytes,
      mimeType: switch (extension) {
        'zip' => 'application/zip',
        'txt' || 'log' => 'text/plain',
        'json' => 'application/json',
        _ => 'application/octet-stream',
      },
    );
    return uri == null ? null : (location: uri.toString(), written: true);
  }
  // Only ask for a path on desktop so no bytes are written before chmod.
  final target = await getSaveLocation(
    suggestedName: fileName,
    acceptedTypeGroups: extension == null ? const [] : _types([extension]),
  );
  return target == null ? null : (location: target.path, written: false);
}

List<XTypeGroup> _types(List<String> extensions) => [
  XTypeGroup(label: extensions.join(', '), extensions: extensions),
];
