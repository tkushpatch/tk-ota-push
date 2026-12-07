import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tk_ota_push/tk_ota_push.dart';

void main() {
  group('OtaForceUpdateController (Splash Gate + Anti-Bootloop)', () {
    late Directory tmpDir;

    setUp(() async {
      tmpDir = await Directory.systemTemp.createTemp('tk_force_update_test_');
    });

    tearDown(() async {
      if (tmpDir.existsSync()) {
        await tmpDir.delete(recursive: true);
      }
    });

    test('transitions checking -> ready immediately when patch is not force_critical_update', () async {
      final mockClient = MockClient((req) async {
        expect(req.url.path, '/api/v1/patches/policy');
        expect(req.url.queryParameters['app_id'], 'com.sara.newSara.tk');
        return http.Response(
          jsonEncode({
            'patch_available': true,
            'patch_number': 2,
            'force_critical_update': false,
            'require_wifi': false,
            'channel': 'stable',
          }),
          200,
        );
      });

      var downloadCalled = false;
      final controller = OtaForceUpdateController(
        baseUrl: 'https://console.tkushpatch.app',
        appId: 'com.sara.newSara.tk',
        releaseVersion: '4.0.0+90',
        httpClient: mockClient,
        currentPatchNumberProvider: () async => 1,
        downloadUpdate: () async => downloadCalled = true,
        storageDir: tmpDir,
      );

      final finalState = await controller.start();
      expect(finalState.phase, OtaSplashPhase.ready);
      expect(downloadCalled, isFalse);
      controller.dispose();
    });

    test('Android: downloads critical patch and triggers onAndroidRestart automatically', () async {
      final mockClient = MockClient((req) async {
        return http.Response(
          jsonEncode({
            'patch_available': true,
            'patch_number': 3,
            'force_critical_update': true,
            'require_wifi': false,
            'channel': 'stable',
          }),
          200,
        );
      });

      final phases = <OtaSplashPhase>[];
      var downloaded = false;
      var restarted = false;

      final controller = OtaForceUpdateController(
        baseUrl: 'https://console.tkushpatch.app',
        appId: 'com.sara.newSara.tk',
        releaseVersion: '4.0.0+90',
        httpClient: mockClient,
        isAndroidOverride: true,
        currentPatchNumberProvider: () async => 1,
        downloadUpdate: () async => downloaded = true,
        onAndroidRestart: () async => restarted = true,
        storageDir: tmpDir,
      );
      controller.stream.listen((s) => phases.add(s.phase));

      final finalState = await controller.start();
      expect(downloaded, isTrue);
      expect(restarted, isTrue);
      expect(finalState.phase, OtaSplashPhase.restartRequired);
      expect(finalState.targetPatchNumber, 3);
      expect(finalState.isAndroid, isTrue);
      expect(phases, containsAllInOrder([
        OtaSplashPhase.checking,
        OtaSplashPhase.downloading,
        OtaSplashPhase.restartRequired,
      ]));
      controller.dispose();
    });

    test('iOS: downloads critical patch and stops at restartRequired (never calls onAndroidRestart)', () async {
      final mockClient = MockClient((req) async {
        return http.Response(
          jsonEncode({
            'patch_available': true,
            'patch_number': 4,
            'force_critical_update': true,
            'require_wifi': false,
            'channel': 'stable',
          }),
          200,
        );
      });

      var androidRestartCalled = false;
      final controller = OtaForceUpdateController(
        baseUrl: 'https://console.tkushpatch.app',
        appId: 'com.sara.newSara.tk',
        releaseVersion: '4.0.0+90',
        httpClient: mockClient,
        isAndroidOverride: false,
        currentPatchNumberProvider: () async => 2,
        downloadUpdate: () async {},
        onAndroidRestart: () async => androidRestartCalled = true,
        storageDir: tmpDir,
      );

      final finalState = await controller.start();
      expect(finalState.phase, OtaSplashPhase.restartRequired);
      expect(finalState.isIos, isTrue);
      expect(androidRestartCalled, isFalse);
      controller.dispose();
    });

    test('anti-bootloop guard: after maxBootloopAttempts (2), lets app start normally (ready)', () async {
      final mockClient = MockClient((req) async {
        return http.Response(
          jsonEncode({
            'patch_available': true,
            'patch_number': 5,
            'force_critical_update': true,
            'require_wifi': false,
            'channel': 'stable',
          }),
          200,
        );
      });

      var downloadCount = 0;
      OtaForceUpdateController makeCtrl() => OtaForceUpdateController(
            baseUrl: 'https://console.tkushpatch.app',
            appId: 'com.sara.newSara.tk',
            releaseVersion: '4.0.0+90',
            httpClient: mockClient,
            isAndroidOverride: false,
            maxBootloopAttempts: 2,
            currentPatchNumberProvider: () async => 1,
            downloadUpdate: () async => downloadCount++,
            storageDir: tmpDir,
          );

      // Attempt 1 & 2 -> downloading -> restartRequired
      final s1 = await makeCtrl().start();
      expect(s1.phase, OtaSplashPhase.restartRequired);
      final s2 = await makeCtrl().start();
      expect(s2.phase, OtaSplashPhase.restartRequired);
      expect(downloadCount, 2);

      // Attempt 3 -> bootloop guard triggers -> ready without downloading!
      final s3 = await makeCtrl().start();
      expect(s3.phase, OtaSplashPhase.ready);
      expect(downloadCount, 2);
    });

    test('fail-open on network failure during policy check so offline users are never bricked', () async {
      final mockClient = MockClient((req) async => throw const SocketException('Offline'));

      final controller = OtaForceUpdateController(
        baseUrl: 'https://console.tkushpatch.app',
        appId: 'com.sara.newSara.tk',
        releaseVersion: '4.0.0+90',
        httpClient: mockClient,
        storageDir: tmpDir,
      );

      final finalState = await controller.start();
      expect(finalState.phase, OtaSplashPhase.ready);
      controller.dispose();
    });

    test('transient download failures + retry do NOT burn anti-bootloop attempts', () async {
      final mockClient = MockClient((req) async {
        return http.Response(
          jsonEncode({
            'patch_available': true,
            'patch_number': 6,
            'force_critical_update': true,
            'require_wifi': false,
            'channel': 'stable',
          }),
          200,
        );
      });

      var calls = 0;
      final controller = OtaForceUpdateController(
        baseUrl: 'https://console.tkushpatch.app',
        appId: 'com.sara.newSara.tk',
        releaseVersion: '4.0.0+90',
        httpClient: mockClient,
        isAndroidOverride: false,
        maxBootloopAttempts: 2,
        currentPatchNumberProvider: () async => 1,
        downloadUpdate: () async {
          calls++;
          if (calls <= 3) throw const SocketException('Temporary drop');
        },
        storageDir: tmpDir,
      );

      // 3 transient download failures -> still stays on error (never bypasses critical update!)
      expect((await controller.start()).phase, OtaSplashPhase.error);
      expect((await controller.retry()).phase, OtaSplashPhase.error);
      expect((await controller.retry()).phase, OtaSplashPhase.error);
      // 4th attempt succeeds -> restartRequired
      expect((await controller.retry()).phase, OtaSplashPhase.restartRequired);
      controller.dispose();
    });
  });
}
