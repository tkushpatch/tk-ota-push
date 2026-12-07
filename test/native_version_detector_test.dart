import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tk_ota_push/src/cli/native_version_detector.dart';

void main() {
  group('NativeVersionDetector (iOS & Android)', () {
    late Directory tmpDir;
    const detector = NativeVersionDetector();

    setUp(() async {
      tmpDir = await Directory.systemTemp.createTemp('tk_native_ver_test_');
    });

    tearDown(() async {
      if (tmpDir.existsSync()) {
        await tmpDir.delete(recursive: true);
      }
    });

    test('reads CFBundleShortVersionString + CFBundleVersion from iOS Runner.app/Info.plist', () {
      final appDir = Directory(p.join(tmpDir.path, 'Runner.app'))..createSync(recursive: true);
      File(p.join(appDir.path, 'Info.plist')).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleShortVersionString</key>
  <string>4.0.0</string>
  <key>CFBundleVersion</key>
  <string>88</string>
</dict>
</plist>
''');

      expect(detector.detectVersionFromIosApp(appDir), equals('4.0.0+88'));
    });

    test('reads flavor-specific MARKETING_VERSION & CURRENT_PROJECT_VERSION from project.pbxproj', () {
      final pbx = File(p.join(tmpDir.path, 'ios', 'Runner.xcodeproj', 'project.pbxproj'))
        ..createSync(recursive: true);
      pbx.writeAsStringSync('''
/* Begin XCBuildConfiguration section */
    AAA /* Release-cmLiveInternal */ = {
      isa = XCBuildConfiguration;
      buildSettings = {
        CURRENT_PROJECT_VERSION = 90;
        MARKETING_VERSION = 4.0.0;
        PRODUCT_BUNDLE_IDENTIFIER = com.sara.newSara.tk;
      };
      name = "Release-cmLiveInternal";
    };
    BBB /* Release-RunnerTests */ = {
      isa = XCBuildConfiguration;
      buildSettings = {
        CURRENT_PROJECT_VERSION = 1;
        MARKETING_VERSION = 1.0.0;
        TEST_HOST = "\$(BUILT_PRODUCTS_DIR)/Runner.app/Runner";
      };
      name = "Release-cmLiveInternal";
    };
    CCC /* Release */ = {
      isa = XCBuildConfiguration;
      buildSettings = {
        CURRENT_PROJECT_VERSION = "\$(FLUTTER_BUILD_NUMBER)";
        MARKETING_VERSION = "\$(FLUTTER_BUILD_NAME)";
      };
      name = Release;
    };
/* End XCBuildConfiguration section */
''');

      final resolved = detector.resolvePreBuildVersion(
        projectDir: tmpDir,
        pubspecVersion: '4.0.0+84',
        platform: 'ios',
        flavor: 'cmLiveInternal',
      );
      expect(resolved, equals('4.0.0+90'));

      // Default Release uses $(FLUTTER_BUILD_...) so falls back cleanly to pubspec.yaml
      final fallback = detector.resolvePreBuildVersion(
        projectDir: tmpDir,
        pubspecVersion: '4.0.0+84',
        platform: 'ios',
      );
      expect(fallback, equals('4.0.0+84'));
    });

    test('reads Android versionName + versionCode from output-metadata.json (flavor-aware)', () {
      final metaFile = File(p.join(
        tmpDir.path,
        'build',
        'app',
        'outputs',
        'apk',
        'cmLiveInternal',
        'release',
        'output-metadata.json',
      ))..createSync(recursive: true);
      metaFile.writeAsStringSync('''
{
  "version": 3,
  "elements": [
    {
      "type": "SINGLE",
      "versionCode": 92,
      "versionName": "4.0.1",
      "outputFile": "app-cmLiveInternal-release.apk"
    }
  ]
}
''');

      expect(
        detector.detectVersionFromAndroidBuild(tmpDir, flavor: 'cmLiveInternal'),
        equals('4.0.1+92'),
      );
    });

    test('falls back to merged AndroidManifest.xml (for AAB builds without output-metadata.json)', () {
      final manifest = File(p.join(
        tmpDir.path,
        'build',
        'app',
        'intermediates',
        'merged_manifests',
        'prodRelease',
        'AndroidManifest.xml',
      ))..createSync(recursive: true);
      manifest.writeAsStringSync('''
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="com.sara.newSara.tk"
    android:versionCode="95"
    android:versionName="4.1.0">
</manifest>
''');

      expect(
        detector.detectVersionFromAndroidBuild(tmpDir, flavor: 'prod'),
        equals('4.1.0+95'),
      );
    });

    test('AAB build ignores stale APK output-metadata.json and reads fresh merged AndroidManifest.xml', () {
      // Stale APK output-metadata.json from an earlier 4.0.0+88 build
      final staleMeta = File(p.join(
        tmpDir.path,
        'build',
        'app',
        'outputs',
        'apk',
        'cmProduction',
        'release',
        'output-metadata.json',
      ))..createSync(recursive: true);
      staleMeta.writeAsStringSync('''
{
  "version": 3,
  "elements": [
    {
      "type": "SINGLE",
      "versionCode": 88,
      "versionName": "4.0.0",
      "outputFile": "app-cmProduction-release.apk"
    }
  ]
}
''');

      // Fresh AAB merged manifest for 4.0.0+90
      final freshManifest = File(p.join(
        tmpDir.path,
        'build',
        'app',
        'intermediates',
        'merged_manifests',
        'cmProductionRelease',
        'AndroidManifest.xml',
      ))..createSync(recursive: true);
      freshManifest.writeAsStringSync('''
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="com.sara.newSara.tk"
    android:versionCode="90"
    android:versionName="4.0.0">
</manifest>
''');

      expect(
        detector.detectVersionFromAndroidBuild(
          tmpDir,
          flavor: 'cmProduction',
          artifact: 'aab',
        ),
        equals('4.0.0+90'),
      );
    });

    test('never falls back to another flavor or debug output-metadata.json', () {
      final otherFlavorDebug = File(p.join(
        tmpDir.path,
        'build',
        'app',
        'outputs',
        'apk',
        'cmExternalTest',
        'debug',
        'output-metadata.json',
      ))..createSync(recursive: true);
      otherFlavorDebug.writeAsStringSync('''
{
  "version": 3,
  "elements": [
    {
      "type": "SINGLE",
      "versionCode": 88,
      "versionName": "4.0.0",
      "outputFile": "app-cmExternalTest-debug.apk"
    }
  ]
}
''');

      final prodManifest = File(p.join(
        tmpDir.path,
        'build',
        'app',
        'intermediates',
        'merged_manifests',
        'cmProductionRelease',
        'processCmProductionReleaseManifest',
        'AndroidManifest.xml',
      ))..createSync(recursive: true);
      prodManifest.writeAsStringSync('''
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="com.sara.newSara.tk"
    android:versionCode="90"
    android:versionName="4.0.0">
</manifest>
''');

      // Even without artifact='aab', must ignore cmExternalTest/debug and read cmProductionRelease manifest
      expect(
        detector.detectVersionFromAndroidBuild(tmpDir, flavor: 'cmProduction'),
        equals('4.0.0+90'),
      );
    });

    test('reads Android build.gradle productFlavors override and honors CLI --build-number override', () {
      final gradle = File(p.join(tmpDir.path, 'android', 'app', 'build.gradle'))
        ..createSync(recursive: true);
      gradle.writeAsStringSync('''
android {
  defaultConfig {
    versionCode flutter.versionCode
    versionName flutter.versionName
  }
  productFlavors {
    cmLiveInternal {
      versionName "4.0.0"
      versionCode 91
    }
  }
}
''');

      expect(
        detector.resolvePreBuildVersion(
          projectDir: tmpDir,
          pubspecVersion: '4.0.0+84',
          platform: 'android',
          flavor: 'cmLiveInternal',
        ),
        equals('4.0.0+91'),
      );

      expect(
        detector.resolvePreBuildVersion(
          projectDir: tmpDir,
          pubspecVersion: '4.0.0+84',
          platform: 'android',
          flavor: 'cmLiveInternal',
          buildNumberOverride: '99',
        ),
        equals('4.0.0+99'),
      );
    });
  });
}
