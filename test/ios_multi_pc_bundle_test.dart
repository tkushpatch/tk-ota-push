import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tk_ota_push/src/cli/api_client.dart';
import 'package:tk_ota_push/src/cli/publisher.dart';

void main() {
  group('Multi-PC iOS Link Bundle (pack, Zip-Slip guard, SHA-256 download)', () {
    late Directory tmpDir;

    setUp(() async {
      tmpDir = await Directory.systemTemp.createTemp('tk_ios_bundle_test_');
    });

    tearDown(() async {
      if (tmpDir.existsSync()) {
        await tmpDir.delete(recursive: true);
      }
    });

    test('buildIosLinkBundleZip packs App, diff_base, supplement and shorebird.yaml while excluding Runner.app binary', () {
      final cacheA = Directory(p.join(tmpDir.path, 'macA_cache'))..createSync(recursive: true);
      File(p.join(cacheA.path, 'App')).writeAsBytesSync([1, 2, 3, 4]);
      File(p.join(cacheA.path, 'diff_base')).writeAsBytesSync([5, 6, 7, 8]);
      File(p.join(cacheA.path, 'release_version.txt')).writeAsStringSync('4.0.0+91');
      final supp = Directory(p.join(cacheA.path, 'supplement'))..createSync(recursive: true);
      File(p.join(supp.path, 'App.aarch64.link')).writeAsBytesSync([9, 10]);
      // Runner.app contains heavy binary (must be excluded) + shorebird.yaml (must be kept)
      File(p.join(cacheA.path, 'Runner.app', 'Runner')).createSync(recursive: true);
      File(p.join(cacheA.path, 'Runner.app', 'Runner')).writeAsBytesSync(List.filled(1024, 99));
      final embeddedYaml = File(p.join(
        cacheA.path,
        'Runner.app',
        'Frameworks',
        'App.framework',
        'flutter_assets',
        'shorebird.yaml',
      ))..createSync(recursive: true);
      embeddedYaml.writeAsStringSync('app_id: "com.acme.ios"\n');

      final zipFile = File(p.join(tmpDir.path, 'bundle.zip'));
      Publisher.buildIosLinkBundleZip(cacheA, zipFile);
      expect(zipFile.existsSync(), isTrue);

      final cacheB = Directory(p.join(tmpDir.path, 'macB_cache'));
      Publisher.extractIosLinkBundleZip(zipFile.readAsBytesSync(), cacheB);

      expect(File(p.join(cacheB.path, 'App')).readAsBytesSync(), equals([1, 2, 3, 4]));
      expect(File(p.join(cacheB.path, 'diff_base')).readAsBytesSync(), equals([5, 6, 7, 8]));
      expect(File(p.join(cacheB.path, 'supplement', 'App.aarch64.link')).readAsBytesSync(), equals([9, 10]));
      expect(File(p.join(cacheB.path, 'shorebird.yaml')).readAsStringSync(), contains('com.acme.ios'));
      expect(File(p.join(cacheB.path, 'Runner.app', 'Runner')).existsSync(), isFalse);
    });

    test('extractIosLinkBundleZip blocks Zip-Slip path traversal entries', () {
      final archive = Archive();
      final payload = utf8.encode('evil');
      archive.addFile(ArchiveFile('../escape.txt', payload.length, payload));
      final dynamic encoded = ZipEncoder().encode(archive);
      final zipBytes = encoded as List<int>;

      final targetDir = Directory(p.join(tmpDir.path, 'safe_cache'));
      expect(
        () => Publisher.extractIosLinkBundleZip(zipBytes, targetDir),
        throwsA(isA<CliException>()),
      );
      expect(File(p.join(tmpDir.path, 'escape.txt')).existsSync(), isFalse);
    });

    test('downloadIosLinkBundle verifies X-Bundle-Sha256 and rejects corrupted payloads', () async {
      final validBytes = utf8.encode('PK\x03\x04valid-zip-content');
      final validSha = sha256.convert(validBytes).toString();

      final okClient = MockClient((req) async {
        expect(req.url.path, equals('/api/admin/v1/releases/rel-1/ios-link-bundle'));
        return http.Response.bytes(validBytes, 200, headers: {'x-bundle-sha256': validSha});
      });
      final apiOk = OtaApiClient('https://tkushpatch.app', client: okClient);
      final downloaded = await apiOk.downloadIosLinkBundle(releaseId: 'rel-1', tenantId: 'acme');
      expect(downloaded, equals(validBytes));

      final badClient = MockClient((req) async {
        return http.Response.bytes(validBytes, 200, headers: {'x-bundle-sha256': '0' * 64});
      });
      final apiBad = OtaApiClient('https://tkushpatch.app', client: badClient);
      expect(
        () => apiBad.downloadIosLinkBundle(releaseId: 'rel-1'),
        throwsA(isA<OtaApiException>().having((e) => e.statusCode, 'statusCode', 502)),
      );
    });
  });
}
