import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tk_ota_push/src/cli/project.dart';
import 'package:tk_ota_push/src/version.dart';

void main() {
  group('Native App ID & Multi-Flavor Detection Tests', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('ota_native_id_test_');
      // Crée un pubspec.yaml minimal pour que FlutterProject soit valide
      File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: my_test_app
version: 1.0.0+1
''');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('Detects Android applicationId from build.gradle.kts', () {
      final androidAppDir = Directory(p.join(tempDir.path, 'android', 'app'))..createSync(recursive: true);
      File(p.join(androidAppDir.path, 'build.gradle.kts')).writeAsStringSync('''
plugins {
    id("com.android.application")
}
android {
    namespace = "com.entreprise.ktsapp"
    defaultConfig {
        applicationId = "com.entreprise.ktsapp"
        minSdk = 24
    }
}
''');

      final project = FlutterProject(tempDir);
      final detected = project.detectNativeAppId(platform: 'android');
      expect(detected, equals('com.entreprise.ktsapp'));
    });

    test('Detects Android applicationId and flavor suffix from build.gradle (Groovy)', () {
      final androidAppDir = Directory(p.join(tempDir.path, 'android', 'app'))..createSync(recursive: true);
      File(p.join(androidAppDir.path, 'build.gradle')).writeAsStringSync('''
android {
    defaultConfig {
        applicationId "com.saramoney.retail"
    }
    flavorDimensions "env"
    productFlavors {
        dev {
            dimension "env"
            applicationIdSuffix ".dev"
        }
        prod {
            dimension "env"
        }
    }
}
''');

      final project = FlutterProject(tempDir);

      // Sans flavor : prend la base
      expect(project.detectNativeAppId(platform: 'android'), equals('com.saramoney.retail'));

      // Avec flavor 'dev' : concatène le suffixe
      expect(project.detectNativeAppId(platform: 'android', flavor: 'dev'), equals('com.saramoney.retail.dev'));

      // Avec flavor 'prod' : pas de suffixe, prend la base
      expect(project.detectNativeAppId(platform: 'android', flavor: 'prod'), equals('com.saramoney.retail'));
    });

    test('Detects Android applicationId from specific flavor block override', () {
      final androidAppDir = Directory(p.join(tempDir.path, 'android', 'app'))..createSync(recursive: true);
      File(p.join(androidAppDir.path, 'build.gradle')).writeAsStringSync('''
android {
    defaultConfig {
        applicationId "com.entreprise.main"
    }
    productFlavors {
        staging {
            applicationId "com.entreprise.staging.custom"
        }
    }
}
''');

      final project = FlutterProject(tempDir);
      expect(
        project.detectNativeAppId(platform: 'android', flavor: 'staging'),
        equals('com.entreprise.staging.custom'),
      );
    });

    test('Detects iOS PRODUCT_BUNDLE_IDENTIFIER from project.pbxproj', () {
      final xcodeDir = Directory(p.join(tempDir.path, 'ios', 'Runner.xcodeproj'))..createSync(recursive: true);
      File(p.join(xcodeDir.path, 'project.pbxproj')).writeAsStringSync('''
// !\$*UTF8*\$!
{
    buildSettings = {
        PRODUCT_BUNDLE_IDENTIFIER = com.saramoney.iosapp;
    };
    buildSettings = {
        PRODUCT_BUNDLE_IDENTIFIER = com.saramoney.iosapp.RunnerTests;
    };
}
''');

      final project = FlutterProject(tempDir);
      expect(project.detectNativeAppId(platform: 'ios'), equals('com.saramoney.iosapp'));
    });

    test('Resolves app_id from shorebird.yaml flavors mapping with highest priority', () {
      File(p.join(tempDir.path, 'shorebird.yaml')).writeAsStringSync('''
app_id: "com.fallback.id"
flavors:
  dev: "com.custom.dev.uuid"
  prod: "com.custom.prod.uuid"
''');

      final project = FlutterProject(tempDir);

      expect(project.appIdForFlavor('dev'), equals('com.custom.dev.uuid'));
      expect(project.appIdForFlavor('prod'), equals('com.custom.prod.uuid'));
      expect(project.appIdForFlavor('unknown'), equals('com.fallback.id'));
      expect(project.appIdForFlavor(null), equals('com.fallback.id'));
    });

    test('Full Cascade Resolution: Explicit Flag > shorebird.yaml flavor > native auto-detection', () {
      // 1. Config native Android
      final androidAppDir = Directory(p.join(tempDir.path, 'android', 'app'))..createSync(recursive: true);
      File(p.join(androidAppDir.path, 'build.gradle.kts')).writeAsStringSync('''
android {
    defaultConfig {
        applicationId = "com.native.detected"
    }
}
''');

      final project = FlutterProject(tempDir);

      // Sans shorebird.yaml et sans flag explicite -> Détection native automatique
      expect(
        project.resolveEffectiveAppId(platform: 'android'),
        equals('com.native.detected'),
      );

      // Avec shorebird.yaml contenant des flavors
      File(p.join(tempDir.path, 'shorebird.yaml')).writeAsStringSync('''
app_id: "com.shorebird.default"
flavors:
  staging: "com.shorebird.staging"
''');

      expect(
        project.resolveEffectiveAppId(platform: 'android', flavor: 'staging'),
        equals('com.shorebird.staging'),
      );

      // Avec flag explicite -> Surcharge absolue
      expect(
        project.resolveEffectiveAppId(
          platform: 'android',
          flavor: 'staging',
          explicitAppId: 'com.override.explicit',
        ),
        equals('com.override.explicit'),
      );
    });

    test('Extracts app_id from --dart-define (APP_ID or SHOREBIRD_APP_ID)', () {
      final project = FlutterProject(tempDir);
      final id = project.resolveEffectiveAppId(
        dartDefines: ['API_URL=https://...', 'APP_ID=com.dartdefine.appid'],
      );
      expect(id, equals('com.dartdefine.appid'));
    });

    test('Extracts app_id from --dart-define-from-file (JSON)', () {
      final envFile = File(p.join(tempDir.path, 'env_config.json'))..writeAsStringSync('''
{
  "API_URL": "https://dev.api",
  "APP_ID": "com.jsonfile.appid"
}
''');
      final project = FlutterProject(tempDir);
      final id = project.resolveEffectiveAppId(
        dartDefineFiles: [envFile.path],
      );
      expect(id, equals('com.jsonfile.appid'));
    });

    test('Deduces environment from target (lib/main_dev.dart) and reads shorebird.yaml environments section', () {
      File(p.join(tempDir.path, 'shorebird.yaml')).writeAsStringSync('''
app_id: "com.prod.default"
environments:
  dev: "com.env.dev.custom"
  staging: "com.env.staging.custom"
''');
      final project = FlutterProject(tempDir);

      // Ciblage lib/main_dev.dart sans passer --flavor
      final id = project.resolveEffectiveAppId(
        target: 'lib/main_dev.dart',
      );
      expect(id, equals('com.env.dev.custom'));
    });

    test('Detects app_id from project env/dev.json automatically when env is dev', () {
      final envDir = Directory(p.join(tempDir.path, 'env'))..createSync(recursive: true);
      File(p.join(envDir.path, 'dev.json')).writeAsStringSync('''
{
  "app_id": "com.projectenv.dev"
}
''');
      final project = FlutterProject(tempDir);
      final id = project.resolveEffectiveAppId(
        environment: 'dev',
      );
      expect(id, equals('com.projectenv.dev'));
    });

    test('Detects Android applicationId and suffix from buildTypes (e.g. staging)', () {
      final androidAppDir = Directory(p.join(tempDir.path, 'android', 'app'))..createSync(recursive: true);
      File(p.join(androidAppDir.path, 'build.gradle')).writeAsStringSync('''
android {
    defaultConfig {
        applicationId "com.saramoney.main"
    }
    buildTypes {
        staging {
            applicationIdSuffix ".staging"
        }
    }
}
''');

      final project = FlutterProject(tempDir);
      final id = project.resolveEffectiveAppId(
        platform: 'android',
        environment: 'staging',
      );
      expect(id, equals('com.saramoney.main.staging'));
    });

    test('Simple app: Absolutely NO app_id in shorebird.yaml or source - reads directly from build.gradle', () {
      // shorebird.yaml sans aucun app_id
      File(p.join(tempDir.path, 'shorebird.yaml')).writeAsStringSync('''
base_url: "http://localhost:8080"
channel: "stable"
''');

      final androidAppDir = Directory(p.join(tempDir.path, 'android', 'app'))..createSync(recursive: true);
      File(p.join(androidAppDir.path, 'build.gradle')).writeAsStringSync('''
android {
    defaultConfig {
        applicationId "com.simple.standardapp"
    }
}
''');

      final project = FlutterProject(tempDir);

      // Aucune option, aucun env, aucun flavor, aucun app_id dans shorebird.yaml
      final appId = project.resolveEffectiveAppId(platform: 'android');
      expect(appId, equals('com.simple.standardapp'));
    });

    test('ensureShorebirdYamlAppId writes effective app_id if missing', () {
      final project = FlutterProject(tempDir);
      final shorebirdFile = File(p.join(tempDir.path, 'shorebird.yaml'));

      expect(shorebirdFile.existsSync(), isFalse);
      project.ensureShorebirdYamlAppId('com.auto.injected');
      expect(shorebirdFile.existsSync(), isTrue);
      expect(shorebirdFile.readAsStringSync(), contains('app_id: "com.auto.injected"'));
    });

    test('ensureShorebirdYamlAppId synchronizes root app_id when switching flavors while preserving flavors map', () {
      final project = FlutterProject(tempDir);
      final shorebirdFile = File(p.join(tempDir.path, 'shorebird.yaml'));
      shorebirdFile.writeAsStringSync('''
app_id: com.sara.old
tenant_id: sara-money
flavors:
  cmLiveInternal: com.sara.newSara.tk
  ciProd: com.sara.ci.prod
''');

      project.ensureShorebirdYamlAppId('com.sara.newSara.tk');
      final content = shorebirdFile.readAsStringSync();
      expect(content, contains('app_id: "com.sara.newSara.tk"'));
      expect(content, isNot(contains('com.sara.old')));
      expect(content, contains('cmLiveInternal: com.sara.newSara.tk'));
      expect(content, contains('ciProd: com.sara.ci.prod'));
      expect(content, contains('tenant_id: sara-money'));
    });

    test('Detects iOS PRODUCT_BUNDLE_IDENTIFIER via XCBuildConfiguration name when flavor is not in bundle ID', () {
      final iosProjDir = Directory(p.join(tempDir.path, 'ios', 'Runner.xcodeproj'))
        ..createSync(recursive: true);
      File(p.join(iosProjDir.path, 'project.pbxproj')).writeAsStringSync('''
/* Begin XCBuildConfiguration section */
\t\tAAA111 /* Release-cmProd */ = {
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.sara.prod;
\t\t\t};
\t\t\tname = "Release-cmProd";
\t\t};
\t\tBBB222 /* Release-cmLiveInternal */ = {
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.sara.newSara.tk;
\t\t\t};
\t\t\tname = "Release-cmLiveInternal";
\t\t};
\t\tCCC333 /* Release-cmLiveInternal Tests */ = {
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {
\t\t\t\tBUNDLE_LOADER = "\$(TEST_HOST)";
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.sara.newSara.tk.RunnerTests;
\t\t\t\tTEST_HOST = "\$(BUILT_PRODUCTS_DIR)/Runner.app/Runner";
\t\t\t};
\t\t\tname = "Release-cmLiveInternal";
\t\t};
/* End XCBuildConfiguration section */
''');

      final project = FlutterProject(tempDir);
      final detected = project.resolveEffectiveAppId(
        platform: 'ios',
        flavor: 'cmLiveInternal',
      );
      expect(detected, equals('com.sara.newSara.tk'));
    });

    test('kTkOtaPushVersion matches pubspec.yaml version', () {
      final pubspec = File(p.join(Directory.current.path, 'pubspec.yaml')).readAsStringSync();
      final match = RegExp(r'^version:\s*([^\s]+)', multiLine: true).firstMatch(pubspec);
      expect(match?.group(1), equals(kTkOtaPushVersion));
    });
  });
}
