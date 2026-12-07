import 'dart:io';

import 'package:archive/archive.dart';
import 'package:test/test.dart';
import 'package:tk_ota_push/src/cli/native_integrity.dart';

void main() {
  group('NativeIntegrityScanner Tests (Défi 10.3 / Défi 9)', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('ota_native_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    File createMockApk({
      required String dexContent,
      required String manifestContent,
      required String flutterSoContent,
      required String appSoContent,
    }) {
      final archive = Archive();

      void addFile(String name, String content) {
        final bytes = content.codeUnits;
        archive.addFile(ArchiveFile(name, bytes.length, bytes));
      }

      addFile('classes.dex', dexContent);
      addFile('classes2.dex', 'secondary dex content');
      addFile('AndroidManifest.xml', manifestContent);
      addFile('lib/arm64-v8a/libflutter.so', flutterSoContent);
      addFile('lib/arm64-v8a/libapp.so', appSoContent);
      addFile('assets/flutter_assets/AssetManifest.bin', 'asset tree-shaking variance');

      List<int>? asNullableBytes(List<int>? bytes) => bytes;
      final zipData = asNullableBytes(ZipEncoder().encode(archive)) ?? const <int>[];
      final file = File('${tempDir.path}/test_${DateTime.now().microsecondsSinceEpoch}.apk');
      file.writeAsBytesSync(zipData);
      return file;
    }

    test('Exclut rigoureusement libapp.so et calcule un hash déterministe', () {
      const scanner = NativeIntegrityScanner();

      final apk1 = createMockApk(
        dexContent: 'dex bytecode v1',
        manifestContent: '<manifest v1>',
        flutterSoContent: 'libflutter engine v1',
        appSoContent: 'DART APP CODE VERSION A',
      );

      final report1 = scanner.scanAndroidArchive(apk1);

      expect(report1.isNotEmpty, isTrue);
      expect(report1.entries.containsKey('classes.dex'), isTrue);
      expect(report1.entries.containsKey('classes2.dex'), isTrue);
      expect(report1.entries.containsKey('AndroidManifest.xml'), isTrue);
      expect(report1.entries.containsKey('lib/arm64-v8a/libflutter.so'), isTrue);
      // libapp.so (Dart) DOIT être exclu du hash natif
      expect(report1.entries.containsKey('lib/arm64-v8a/libapp.so'), isFalse);
      expect(report1.entries.containsKey('assets/flutter_assets/AssetManifest.bin'), isFalse);

      // Maintenant, compilons un Patch où UNIQUEMENT le code Dart (libapp.so) change
      final apkPatch = createMockApk(
        dexContent: 'dex bytecode v1',
        manifestContent: '<manifest v1>',
        flutterSoContent: 'libflutter engine v1',
        appSoContent: 'DART APP CODE COMPLETELY CHANGED BY OTA PATCH',
      );

      final reportPatch = scanner.scanAndroidArchive(apkPatch);

      // Les hashs natifs DOIVENT être 100% IDENTIQUES (Patch sûr sans --force !)
      expect(reportPatch.nativeCodeHash, equals(report1.nativeCodeHash));
      expect(reportPatch.entries['classes.dex'], equals(report1.entries['classes.dex']));
    });

    test('Détecte immédiatement une modification de classes.dex (code Java/Kotlin modifié)', () {
      const scanner = NativeIntegrityScanner();

      final apkBase = createMockApk(
        dexContent: 'original kotlin payment sdk',
        manifestContent: '<manifest>',
        flutterSoContent: 'engine',
        appSoContent: 'dart',
      );

      final apkModifiedDex = createMockApk(
        dexContent: 'modified kotlin payment sdk with new method',
        manifestContent: '<manifest>',
        flutterSoContent: 'engine',
        appSoContent: 'dart',
      );

      final reportBase = scanner.scanAndroidArchive(apkBase);
      final reportModified = scanner.scanAndroidArchive(apkModifiedDex);

      expect(reportModified.nativeCodeHash, isNot(equals(reportBase.nativeCodeHash)));
    });

    test('Détecte immédiatement une modification de AndroidManifest.xml (nouvelle permission)', () {
      const scanner = NativeIntegrityScanner();

      final apkBase = createMockApk(
        dexContent: 'dex',
        manifestContent: '<manifest><uses-permission android:name="INTERNET"/></manifest>',
        flutterSoContent: 'engine',
        appSoContent: 'dart',
      );

      final apkModifiedManifest = createMockApk(
        dexContent: 'dex',
        manifestContent: '<manifest><uses-permission android:name="CAMERA"/></manifest>',
        flutterSoContent: 'engine',
        appSoContent: 'dart',
      );

      final reportBase = scanner.scanAndroidArchive(apkBase);
      final reportModified = scanner.scanAndroidArchive(apkModifiedManifest);

      expect(reportModified.nativeCodeHash, isNot(equals(reportBase.nativeCodeHash)));
    });

    test('scanIosApp calcule le hash en excluant App.framework', () {
      const scanner = NativeIntegrityScanner();

      final iosAppDir = Directory('${tempDir.path}/Runner.app')..createSync();
      File('${iosAppDir.path}/Info.plist').writeAsStringSync('<plist version="1.0">');
      File('${iosAppDir.path}/Runner').writeAsStringSync('MACH-O BINARY');

      final fwDir = Directory('${iosAppDir.path}/Frameworks/CustomNative.framework')..createSync(recursive: true);
      File('${fwDir.path}/CustomNative').writeAsStringSync('CUSTOM FRAMEWORK');

      final appFwDir = Directory('${iosAppDir.path}/Frameworks/App.framework')..createSync(recursive: true);
      File('${appFwDir.path}/App').writeAsStringSync('DART SNAPSHOT (DOIT ETRE EXCLU)');

      final report = scanner.scanIosApp(iosAppDir);
      expect(report.isNotEmpty, isTrue);
      expect(report.entries.containsKey('Info.plist'), isTrue);
      expect(report.entries.containsKey('Runner'), isTrue);
      expect(report.entries.keys.any((k) => k.contains('CustomNative')), isTrue);
      expect(report.entries.keys.any((k) => k.contains('App.framework')), isFalse);
    });
  });
}
