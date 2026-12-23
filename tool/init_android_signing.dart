import 'dart:io';
import 'dart:math';

/// Generates an RSA-4096 PKCS12 Android release keystore and `android/key.properties`.
///
/// Both outputs are ignored by Git (`android/keystore/`, `*.jks`, `key.properties`).
/// Existing signing files are never overwritten unless `--force` is passed.
Future<void> main(List<String> arguments) async {
  var alias = 'dclash';
  var storePath = 'keystore/release.jks';
  var dname = 'CN=dclash, OU=Mobile, O=Cloudrift, L=Shanghai, S=Shanghai, C=CN';
  var validityDays = 10000;
  String? storePassword;
  String? keyPassword;
  var force = false;

  for (var i = 0; i < arguments.length; i++) {
    final arg = arguments[i];
    if (arg == '--force') {
      force = true;
    } else if (arg == '--help' || arg == '-h') {
      _printUsage();
      return;
    } else if (arg.startsWith('--alias=')) {
      alias = arg.substring('--alias='.length).trim();
    } else if (arg.startsWith('--store=')) {
      storePath = arg.substring('--store='.length).trim();
    } else if (arg.startsWith('--store-password=')) {
      storePassword = arg.substring('--store-password='.length);
    } else if (arg.startsWith('--key-password=')) {
      keyPassword = arg.substring('--key-password='.length);
    } else if (arg.startsWith('--dname=')) {
      dname = arg.substring('--dname='.length).trim();
    } else if (arg.startsWith('--validity=')) {
      final parsed = int.tryParse(arg.substring('--validity='.length).trim());
      if (parsed == null || parsed <= 0) {
        stderr.writeln('Invalid --validity value: $arg');
        exitCode = 64;
        return;
      }
      validityDays = parsed;
    } else {
      stderr.writeln('Unknown argument: $arg');
      _printUsage();
      exitCode = 64;
      return;
    }
  }

  if (alias.isEmpty || storePath.isEmpty) {
    stderr.writeln('Key alias and keystore path must be non-empty.');
    exitCode = 64;
    return;
  }

  final androidDir = Directory('android');
  if (!androidDir.existsSync()) {
    stderr.writeln(
      'Run this script from the repository root (missing android/).',
    );
    exitCode = 66;
    return;
  }

  final propertiesFile = File('${androidDir.path}/key.properties');
  final keystoreFile = _resolveUnderAndroid(androidDir, storePath);

  if (!force && (propertiesFile.existsSync() || keystoreFile.existsSync())) {
    stdout.writeln(
      'Android release signing is already initialized:\n'
      '  key.properties: ${propertiesFile.path} (${propertiesFile.existsSync() ? "exists" : "missing"})\n'
      '  keystore:       ${keystoreFile.path} (${keystoreFile.existsSync() ? "exists" : "missing"})\n'
      'Pass --force only if you intentionally want to replace the signing key.',
    );
    return;
  }

  final resolvedStorePassword = storePassword ?? _generatePassword(32);
  final resolvedKeyPassword = keyPassword ?? resolvedStorePassword;
  if (resolvedStorePassword.length < 6 || resolvedKeyPassword.length < 6) {
    stderr.writeln('Keystore and key passwords must be at least 6 characters.');
    exitCode = 64;
    return;
  }

  keystoreFile.parent.createSync(recursive: true);
  if (!Platform.isWindows) {
    await Process.run('chmod', ['700', keystoreFile.parent.path]);
  }
  if (force && keystoreFile.existsSync()) {
    keystoreFile.deleteSync();
  }

  final keytool = _findKeytool();
  final result = await Process.run(
    keytool,
    [
      '-genkeypair',
      '-v',
      '-storetype',
      'PKCS12',
      '-keystore',
      keystoreFile.path,
      '-alias',
      alias,
      '-keyalg',
      'RSA',
      '-keysize',
      '4096',
      '-sigalg',
      'SHA256withRSA',
      '-validity',
      '$validityDays',
      '-dname',
      dname,
      '-storepass:env',
      'DCLASH_ANDROID_STORE_PASS',
      '-keypass:env',
      'DCLASH_ANDROID_KEY_PASS',
    ],
    environment: {
      ...Platform.environment,
      'DCLASH_ANDROID_STORE_PASS': resolvedStorePassword,
      'DCLASH_ANDROID_KEY_PASS': resolvedKeyPassword,
    },
  );
  if (result.exitCode != 0) {
    stderr.writeln('keytool failed (exit ${result.exitCode}):');
    stderr.writeln(result.stdout);
    stderr.writeln(result.stderr);
    exitCode = result.exitCode;
    return;
  }

  final normalizedStoreProp = storePath.replaceAll(r'\', '/');
  final content = [
    '# Local Android release signing config (ignored by Git).',
    '# Back up the keystore and this file securely; losing them prevents app upgrades.',
    'storeFile=${_escapeProperty(normalizedStoreProp)}',
    'storePassword=${_escapeProperty(resolvedStorePassword)}',
    'keyAlias=${_escapeProperty(alias)}',
    'keyPassword=${_escapeProperty(resolvedKeyPassword)}',
    '',
  ].join('\n');
  propertiesFile.writeAsStringSync(content);

  if (!Platform.isWindows) {
    await Process.run('chmod', ['600', keystoreFile.path, propertiesFile.path]);
  }

  stdout.writeln(
    'Initialized Android release signing (RSA-4096 / PKCS12, valid $validityDays days):\n'
    '  keystore:       ${keystoreFile.path}\n'
    '  key.properties: ${propertiesFile.path}\n'
    '  alias:          $alias\n'
    'IMPORTANT: Back up ${keystoreFile.path} and ${propertiesFile.path} outside this repo.',
  );
}

File _resolveUnderAndroid(Directory androidDir, String storePath) {
  final file = File(storePath);
  if (file.isAbsolute) return file;
  return File('${androidDir.path}${Platform.pathSeparator}$storePath');
}

String _findKeytool() {
  final javaHome = Platform.environment['JAVA_HOME'];
  final executable = Platform.isWindows ? 'keytool.exe' : 'keytool';
  if (javaHome != null && javaHome.isNotEmpty) {
    final candidate = File(
      '$javaHome${Platform.pathSeparator}bin${Platform.pathSeparator}$executable',
    );
    if (candidate.existsSync()) return candidate.path;
  }
  return executable;
}

String _generatePassword(int length) {
  const alphabet =
      'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!@#%^-_=+';
  final rng = Random.secure();
  return List.generate(
    length,
    (_) => alphabet[rng.nextInt(alphabet.length)],
  ).join();
}

String _escapeProperty(String value) => value
    .replaceAll(r'\', r'\\')
    .replaceAll('\n', r'\n')
    .replaceAll('\r', r'\r');

void _printUsage() {
  stdout.writeln(
    'Usage: dart tool/init_android_signing.dart '
    '[--alias=dclash] [--store=keystore/release.jks] '
    '[--store-password=...] [--key-password=...] '
    '[--dname="CN=dclash,..."] [--validity=10000] [--force]',
  );
}
