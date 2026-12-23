import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../storage/atomic_file.dart';

typedef FileSavePicker =
    Future<String?> Function({
      required String dialogTitle,
      required String fileName,
      FileType type,
      List<String>? allowedExtensions,
      Uint8List? bytes,
    });

/// Unified export helper for text and binary documents.
///
/// Sanitizes filenames, skips redundant writes for Android SAF `content:` URIs
/// (where the picker already wrote [bytes]), and persists desktop exports
/// atomically with owner-private (`0600`) permissions.
class FileExportService {
  const FileExportService({FileSavePicker? savePicker})
    : _savePicker = savePicker ?? _defaultSavePicker;

  final FileSavePicker _savePicker;

  static Future<String?> _defaultSavePicker({
    required String dialogTitle,
    required String fileName,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
  }) => FilePicker.platform.saveFile(
    dialogTitle: dialogTitle,
    fileName: fileName,
    type: type,
    allowedExtensions: allowedExtensions,
    bytes: bytes,
  );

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
  }) async {
    final payload = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final path = await _savePicker(
      dialogTitle: dialogTitle,
      fileName: fileName,
      type: extension == null ? FileType.any : FileType.custom,
      allowedExtensions: extension == null ? null : [extension],
      bytes: payload,
    );
    if (path == null) return false;
    if (!path.startsWith('content:')) {
      await writePrivateAtomic(File(path), payload);
    }
    return true;
  }
}
