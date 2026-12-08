import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tk_ota_push/src/cli/api_client.dart';
import 'package:tk_ota_push/src/cli/project.dart';
import 'package:tk_ota_push/src/cli/publisher.dart';

void main() {
  group('Post-build embedded shorebird.yaml app_id guard', () {
    late Directory tmpDir;

    setUp(() async {
      tmpDir = await Directory.systemTemp.createTemp('tk_embedded_appid_test_');
    });

    tearDown(() async {
      if (tmpDir.existsSync()) {
        await tmpDir.delete(recursive: true);
      }
    });

    Publisher makePublisher(String expectedAppId) {
      return Publisher(
        project: FlutterProject(tmpDir),
        api: OtaApiClient('https://tkushpatch.app', apiKey: 'test'),
        toolchain: Toolchain(
          flutter: 'flutter',
          dart: 'dart',
          engineRevision: 'test-rev',
          flutterDir: tmpDir.path,
        ),
        appId: expectedAppId,
        channel: 'stable',
        autoApprove: true,
        rollout: 100,
        out: stdout,
      );
    }

    File createZipWithShorebirdYaml(String filename, String entryPath, String yamlContent) {
      final archive = Archive();
      final bytes = utf8.encode(yamlContent);
      archive.addFile(ArchiveFile(entryPath, bytes.length, bytes));
      final dynamic encoded = ZipEncoder().encode(archive);
      final zipBytes = encoded as List<int>;
      final file = File(p.join(tmpDir.path, filename));
      file.writeAsBytesSync(zipBytes);
      return file;
    }

    test('Android AAB: passes when embedded app_id matches target appId', () {
      final aab = createZipWithShorebirdYaml(
        'app-cmProduction-release.aab',
        'base/assets/flutter_assets/shorebird.yaml',
        'app_id: "com.acme.customer"\nflavors:\n  cmProduction: "com.acme.customer"\n',
      );
      expect(() => makePublisher('com.acme.customer').verifyEmbeddedAndroidAppId(aab), returnsNormally);
    });

    test('Android AAB: blocks upload when embedded app_id mismatches target appId', () {
      final aab = createZipWithShorebirdYaml(
        'app-cmProduction-release.aab',
        'base/assets/flutter_assets/shorebird.yaml',
        'app_id: "com.acme.wrong"\n',
      );

      expect(
        () => makePublisher('com.acme.customer').verifyEmbeddedAndroidAppId(aab),
        throwsA(isA<CliException>().having(
          (e) => e.message,
          'message',
          allOf(contains('com.acme.wrong'), contains('com.acme.customer')),
        )),
      );
    });

    test('Android APK: blocks upload when embedded app_id mismatches target appId', () {
      final apk = createZipWithShorebirdYaml(
        'app-release.apk',
        'assets/flutter_assets/shorebird.yaml',
        'app_id: com.acme.other\n',
      );

      expect(() => makePublisher('com.acme.customer').verifyEmbeddedAndroidAppId(apk), throwsA(isA<CliException>()));
    });

    test('iOS Runner.app: passes on match and blocks upload on mismatch', () {
      final runner = Directory(p.join(tmpDir.path, 'Runner.app'));
      final yamlFile = File(p.join(
        runner.path,
        'Frameworks',
        'App.framework',
        'flutter_assets',
        'shorebird.yaml',
      ))..createSync(recursive: true);
      yamlFile.writeAsStringSync('app_id: "com.acme.ios"\n');

      expect(() => makePublisher('com.acme.ios').verifyEmbeddedIosAppId(runner), returnsNormally);

      expect(
        () => makePublisher('com.acme.other').verifyEmbeddedIosAppId(runner),
        throwsA(isA<CliException>().having(
          (e) => e.message,
          'message',
          allOf(contains('com.acme.ios'), contains('com.acme.other')),
        )),
      );
    });
  });
}
