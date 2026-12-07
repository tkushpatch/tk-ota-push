import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tk_ota_push/src/cli/api_client.dart';
import 'package:tk_ota_push/src/cli/progress.dart';
import 'package:tk_ota_push/src/cli/project.dart';
import 'package:tk_ota_push/src/cli/publisher.dart';

void main() {
  group('CLI Progress & iOS Cache Tests', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('tk_ota_progress_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('renderProgressBar and formatters produce readable output', () {
      expect(renderProgressBar(0.0, width: 10), equals('[░░░░░░░░░░]   0%'));
      expect(renderProgressBar(0.5, width: 10), equals('[█████░░░░░]  50%'));
      expect(renderProgressBar(1.0, width: 10), equals('[██████████] 100%'));
      expect(formatBytes(512), equals('512 B'));
      expect(formatBytes(2048), equals('2.0 KB'));
      expect(formatBytes(5 * 1024 * 1024), equals('5.0 MB'));
      expect(formatDuration(const Duration(milliseconds: 450)), equals('450ms'));
      expect(formatDuration(const Duration(milliseconds: 3400)), equals('3.4s'));
      expect(formatDuration(const Duration(seconds: 125)), equals('2m05s'));
    });

    test('CliProgressReporter emits milestones and respects quiet mode', () {
      final buf = StringBuffer();
      final reporter = CliProgressReporter(out: buf, isInteractive: false);
      final sw = Stopwatch()..start();

      reporter.startStep(1, 4, 'Sync RSA');
      reporter.updateTransfer('Upload', 25, 100, elapsedWatch: sw);
      reporter.updateTransfer('Upload', 50, 100, elapsedWatch: sw);
      reporter.updateTransfer('Upload', 100, 100, elapsedWatch: sw);
      reporter.finishTransfer('Upload', 100, const Duration(milliseconds: 500));
      reporter.completeStep(1, 4, const Duration(seconds: 1), detail: 'OK');

      final out = buf.toString();
      expect(out, contains('[1/4]'));
      expect(out, contains(' 25%'));
      expect(out, contains(' 50%'));
      expect(out, contains('100%'));
      expect(out, contains('✓ [1/4] Terminé'));

      final quietBuf = StringBuffer();
      final quietReporter = CliProgressReporter(out: quietBuf, quiet: true, isInteractive: false);
      quietReporter.startStep(1, 4, 'Sync RSA');
      quietReporter.completeStep(1, 4, const Duration(seconds: 1));
      expect(quietBuf.toString(), isEmpty);
    });

    test('OtaApiClient.submitPatch streams multipart and reports upload progress to 100%', () async {
      final payloadFile = File(p.join(tempDir.path, 'patch.vmcode'))
        ..writeAsBytesSync(List<int>.generate(150 * 1024, (i) => i % 251));

      var receivedContentLength = 0;
      final mockClient = MockClient((request) async {
        receivedContentLength = request.bodyBytes.length;
        return http.Response('{"patchNumber":1}', 200);
      });

      final api = OtaApiClient('https://tkushpatch.app', client: mockClient);
      final progressEvents = <int>[];
      var totalReported = 0;
      var completed = false;

      final body = await api.submitPatch(
        appId: 'com.example.app',
        version: '1.0.0+1',
        channel: 'stable',
        platform: 'ios',
        arch: 'aarch64',
        pubspecLockHash: 'abc123',
        rolloutPercentage: 100,
        autoApprove: true,
        file: payloadFile,
        onUploadProgress: (sent, total) {
          progressEvents.add(sent);
          totalReported = total;
        },
        onUploadComplete: () {
          completed = true;
        },
      );

      expect(body, contains('"patchNumber":1'));
      expect(completed, isTrue);
      expect(totalReported, greaterThan(0));
      expect(progressEvents.first, equals(0));
      expect(progressEvents.last, equals(totalReported));
      expect(receivedContentLength, equals(totalReported));
    });

    test('patchIos supports legacy .ota_ios_release_cache fallback when .dart_tool cache is absent', () async {
      File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('name: demo\nversion: 1.0.0+1\n');
      final legacyCache = Directory(p.join(tempDir.path, '.ota_ios_release_cache', '1.0.0+1'))
        ..createSync(recursive: true);
      File(p.join(legacyCache.path, 'App')).writeAsBytesSync([1, 2, 3]);
      File(p.join(legacyCache.path, 'diff_base')).writeAsBytesSync([4, 5, 6]);

      final mockClient = MockClient((req) async {
        // Return null release (404) after cache is found & hashed -> proves legacy cache was resolved
        return http.Response('Not Found', 404);
      });

      final project = FlutterProject(tempDir);
      final publisher = Publisher(
        project: project,
        api: OtaApiClient('https://tkushpatch.app', client: mockClient),
        toolchain: Toolchain(
          flutter: 'flutter',
          dart: 'dart',
          engineRevision: 'test-rev',
          flutterDir: tempDir.path,
        ),
        appId: 'com.example.app',
        channel: 'stable',
        autoApprove: true,
        rollout: 100,
        out: stdout,
      );

      // Ensure aot-tools.dill check does not hit network
      final fakeAotDir = Directory(p.join(
        Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? tempDir.path,
        '.shorebird',
        'bin',
        'cache',
        'artifacts',
        'aot-tools',
        'test-rev',
      ))..createSync(recursive: true);
      final fakeAot = File(p.join(fakeAotDir.path, 'aot-tools.dill'))..writeAsStringSync('stub');
      addTearDown(() {
        if (fakeAot.existsSync()) fakeAot.deleteSync();
        if (fakeAotDir.existsSync()) fakeAotDir.deleteSync(recursive: true);
      });

      await expectLater(
        () => publisher.patchIos('1.0.0+1'),
        throwsA(isA<CliException>().having(
          (e) => e.message,
          'message',
          contains("Aucune Release iOS '1.0.0+1' sur le serveur"),
        )),
      );
    });
  });
}
