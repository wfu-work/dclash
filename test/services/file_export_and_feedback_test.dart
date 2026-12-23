import 'dart:io';

import 'package:dclash_flutter/services/app_feedback.dart';
import 'package:dclash_flutter/services/file_export_service.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AppFeedback', () {
    test(
      'routes callbacks when attached and becomes no-op when detached',
      () async {
        final feedback = AppFeedback();
        expect(feedback.attached, isFalse);
        expect(
          await feedback.confirm(title: 'Import', message: 'Host'),
          isNull,
        );

        final errors = <Object>[];
        final notices = <String>[];
        feedback.attach(
          onError: errors.add,
          onNotice: notices.add,
          onConfirm: ({required title, required message}) async =>
              title == 'Import' && message == 'example.com',
        );
        expect(feedback.attached, isTrue);

        feedback.reportError(StateError('boom'));
        feedback.reportNotice('profile failed');
        expect(errors, hasLength(1));
        expect(notices, ['profile failed']);
        expect(
          await feedback.confirm(title: 'Import', message: 'example.com'),
          isTrue,
        );

        feedback.detach();
        expect(feedback.attached, isFalse);
        feedback.reportError(StateError('ignored'));
        expect(errors, hasLength(1));
      },
    );
  });

  group('FileExportService', () {
    test(
      'sanitizes filenames and handles cancel, desktop writes, and Android content URIs',
      () async {
        expect(FileExportService.sanitizeFileName('a/b:c*d?\x00'), 'a_b_c_d__');
        expect(FileExportService.sanitizeFileName('   '), 'export');

        final dir = await Directory.systemTemp.createTemp('dclash-export-');
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });

        final cancelled = FileExportService(
          savePicker:
              ({
                required dialogTitle,
                required fileName,
                type = FileType.any,
                allowedExtensions,
                bytes,
              }) async => null,
        );
        expect(
          await cancelled.saveText(
            dialogTitle: 'Export',
            fileName: 'a.log',
            content: 'hello',
          ),
          isFalse,
        );

        final target = File('${dir.path}/exported.log');
        final desktop = FileExportService(
          savePicker:
              ({
                required dialogTitle,
                required fileName,
                type = FileType.any,
                allowedExtensions,
                bytes,
              }) async => target.path,
        );
        expect(
          await desktop.saveText(
            dialogTitle: 'Export',
            fileName: 'exported.log',
            content: 'line1\nline2',
          ),
          isTrue,
        );
        expect(await target.readAsString(), 'line1\nline2');

        final android = FileExportService(
          savePicker:
              ({
                required dialogTitle,
                required fileName,
                type = FileType.any,
                allowedExtensions,
                bytes,
              }) async =>
                  'content://com.android.providers.downloads/document/1',
        );
        expect(
          await android.saveText(
            dialogTitle: 'Export',
            fileName: 'exported.log',
            content: 'saf-payload',
          ),
          isTrue,
        );
      },
    );
  });
}
