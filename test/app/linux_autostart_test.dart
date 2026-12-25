import 'dart:io';

import 'package:dclash_flutter/platform/startup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  const oldEntry =
      '[Desktop Entry]\nType=Application\nName=dclash\n'
      'Exec="/opt/my app/Cloudrift"\nTerminal=false\n'
      'X-GNOME-Autostart-enabled=true\n';
  late Directory temp;
  late File entry;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('dclash-startup-');
    entry = File(p.join(temp.path, 'app.desktop'));
  });
  tearDown(() => temp.delete(recursive: true));

  Future<void> migrate() => DesktopStartup.migrateLinuxAutostart(
    entry: entry,
    executable: '/opt/my app/dclash',
  );

  test(
    'Linux in-place upgrade updates the generated executable path once',
    () async {
      await entry.writeAsString(oldEntry);
      await migrate();
      await migrate();
      expect(
        await entry.readAsString(),
        oldEntry.replaceFirst('Cloudrift', 'dclash'),
      );
    },
  );

  test(
    'Linux upgrade leaves absent, customized and unrelated entries alone',
    () async {
      await migrate();
      expect(await entry.exists(), isFalse);
      for (final contents in [
        oldEntry.replaceFirst('true', 'false'),
        oldEntry.replaceFirst('/opt/', '/home/'),
      ]) {
        await entry.writeAsString(contents);
        await migrate();
        expect(await entry.readAsString(), contents);
      }
    },
  );
}
