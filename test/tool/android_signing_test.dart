import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/android_artifact_naming.dart';

void main() {
  test(
    'Android release build enables R8 minification, shrinking, and signing',
    () {
      final gradle = File('android/app/build.gradle.kts').readAsStringSync();
      expect(gradle, contains('isMinifyEnabled = true'));
      expect(gradle, contains('isShrinkResources = true'));
      expect(gradle, contains('proguard-android-optimize.txt'));
      expect(gradle, contains('proguard-rules.pro'));
      expect(gradle, contains('enableV2Signing = true'));
      expect(gradle, contains('enableV3Signing = true'));
    },
  );

  test('ProGuard rules protect gomobile JNI callbacks and Gson models', () {
    final appRules = File('android/app/proguard-rules.pro').readAsStringSync();
    expect(appRules, contains('-keep class go.** { *; }'));
    expect(appRules, contains('com.cloudrift.dclash.core.mobile.TunHandler'));
    expect(
      appRules,
      contains('com.cloudrift.dclash.core.mobile.ResultHandler'),
    );
    expect(appRules, contains('com.cloudrift.dclash.models.**'));
    expect(appRules, contains('com.cloudrift.dclash.service.models.**'));
    expect(appRules, contains('com.cloudrift.dclash.common.**'));
    expect(appRules, contains('-renamesourcefileattribute SourceFile'));

    final coreRules = File(
      'android/core/consumer-rules.pro',
    ).readAsStringSync();
    expect(coreRules, contains('TunHandler'));
    expect(coreRules, contains('ResultHandler'));

    final commonGradle = File(
      'android/common/build.gradle.kts',
    ).readAsStringSync();
    expect(
      commonGradle,
      contains('consumerProguardFiles("consumer-rules.pro")'),
    );

    final serviceGradle = File(
      'android/service/build.gradle.kts',
    ).readAsStringSync();
    expect(
      serviceGradle,
      contains('consumerProguardFiles("consumer-rules.pro")'),
    );
  });

  test('gitignore excludes Android signing keys and key.properties', () {
    final gitignore = File('.gitignore').readAsStringSync();
    expect(gitignore, contains('*.jks'));
    expect(gitignore, contains('*.keystore'));
    expect(gitignore, contains('key.properties'));
    expect(gitignore, contains('android/keystore/'));
  });

  test('Android APK and AAB artifact names follow dclash release format', () {
    expect(
      formattedApkFileName(
        'app-arm64-v8a-release.apk',
        version: '0.1.0',
        buildMode: 'release',
      ),
      'dclash-0.1.0-android-arm64-v8a.apk',
    );
    expect(
      formattedApkFileName(
        'app-release.apk',
        version: '0.1.0+2',
        buildMode: 'release',
      ),
      'dclash-0.1.0+2-android-universal.apk',
    );
    expect(
      formattedApkFileName(
        'app-arm64-v8a-debug.apk',
        version: '0.1.0',
        buildMode: 'debug',
        preview: true,
      ),
      'dclash-0.1.0-android-arm64-v8a-preview-debug.apk',
    );
    expect(
      formattedBundleFileName(
        'app-release.aab',
        version: '0.1.0',
        buildMode: 'release',
      ),
      'dclash-0.1.0-android.aab',
    );
  });

  test(
    'renameBuiltAndroidArtifacts renames built APK and sha1 sidecar',
    () async {
      final temp = await Directory.systemTemp.createTemp('dclash_apk_name_');
      addTearDown(() => temp.delete(recursive: true));
      await File('${temp.path}/pubspec.yaml').writeAsString('version: 0.1.0\n');
      final apkDir = Directory('${temp.path}/build/app/outputs/flutter-apk')
        ..createSync(recursive: true);
      await File(
        '${apkDir.path}/app-arm64-v8a-release.apk',
      ).writeAsString('apk');
      await File(
        '${apkDir.path}/app-arm64-v8a-release.apk.sha1',
      ).writeAsString('sha1');

      final moved = await renameBuiltAndroidArtifacts('apk', const [
        '--release',
        '--split-per-abi',
      ], projectRoot: temp);

      expect(moved, hasLength(1));
      expect(
        moved.single.path,
        endsWith('/dclash-0.1.0-android-arm64-v8a.apk'),
      );
      expect(
        File(
          '${apkDir.path}/dclash-0.1.0-android-arm64-v8a.apk.sha1',
        ).existsSync(),
        isTrue,
      );
      expect(
        File('${apkDir.path}/app-arm64-v8a-release.apk').existsSync(),
        isFalse,
      );
    },
  );
}
