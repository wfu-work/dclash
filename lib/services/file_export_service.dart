import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../platform/file_dialogs.dart';
import '../storage/atomic_file.dart';

typedef FileSavePicker =
    Future<SaveTarget?> Function({
      required String dialogTitle,
      required String fileName,
      required Uint8List bytes,
      String? extension,
    });

/// Desktop exports use an atomic write with owner-private POSIX permissions.
class FileExportService {
  const FileExportService({this.savePicker = pickSaveTarget});

  final FileSavePicker savePicker;

  static String sanitizeFileName(String raw, {String fallback = 'export'}) {
    final cleaned = raw
        .replaceAll(RegExp(r'[\x00-\x1f\x7f<>:"/\\|?*]'), '_')
        .trim();
    return cleaned.isEmpty ? fallback : cleaned;
  }

  Future<bool> saveText({
    required String dialogTitle,
    required String fileName,
    required String content,
    String? extension,
  }) => saveBytes(
    dialogTitle: dialogTitle,
    fileName: fileName,
    bytes: utf8.encode(content),
    extension: extension,
  );

  Future<bool> saveBytes({
    required String dialogTitle,
    required String fileName,
    required List<int> bytes,
    String? extension,
  }) async =>
      await saveBytesToPath(
        dialogTitle: dialogTitle,
        fileName: fileName,
        bytes: bytes,
        extension: extension,
      ) !=
      null;

  Future<String?> saveBytesToPath({
    required String dialogTitle,
    required String fileName,
    required List<int> bytes,
    String? extension,
  }) async {
    final payload = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final target = await savePicker(
      dialogTitle: dialogTitle,
      fileName: fileName,
      extension: extension,
      bytes: payload,
    );
    if (target == null) return null;
    if (!target.written) {
      await writePrivateAtomic(File(target.location), payload);
    }
    return target.location;
  }
}
