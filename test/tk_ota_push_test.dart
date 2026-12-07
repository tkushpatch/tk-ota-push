import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:shorebird_code_push/shorebird_code_push.dart';
import 'package:test/test.dart';
import 'package:tk_ota_push/src/cli/api_client.dart';
import 'package:tk_ota_push/src/cli/project.dart';
import 'package:tk_ota_push/tk_ota_push.dart';

class FakeShorebirdUpdater implements ShorebirdUpdater {
  FakeShorebirdUpdater({
    this.available = true,
    this.installedPatchNumber,
    this.nextStatus = UpdateStatus.outdated,
  });

  final bool available;
  int? installedPatchNumber;
  UpdateStatus nextStatus;

  int checkForUpdateCalls = 0;
  int updateCalls = 0;

  @override
  bool get isAvailable => available;

  @override
  Future<Patch?> readCurrentPatch() async {
    if (installedPatchNumber == null) return null;
    return Patch(number: installedPatchNumber!);
  }

  @override
  Future<Patch?> readNextPatch() async => readCurrentPatch();

  @override
  Future<UpdateStatus> checkForUpdate({UpdateTrack? track}) async {
    checkForUpdateCalls++;
    return nextStatus;
  }

  @override
  Future<void> update({UpdateTrack? track}) async {
    updateCalls++;
  }
}

class FakeDeviceIntegrityInspector extends OtaDeviceIntegrityInspector {
  FakeDeviceIntegrityInspector({
    this.installedApkSignatureSha256,
    this.rootedOrJailbroken = false,
  });

  String? installedApkSignatureSha256;
  bool rootedOrJailbroken;

  @override
  Future<String?> readInstalledApkSignatureSha256() async =>
      installedApkSignatureSha256;

  @override
  Future<bool> isDeviceRootedOrJailbroken() async => rootedOrJailbroken;
}

void main() {
  group('OtaApiClient.lookupRelease', () {
    test('retourne null si la Release est inconnue (404)', () async {
      final api = OtaApiClient('http://x',
          client: MockClient((_) async => http.Response('', 404)));
      expect(
        await api.lookupRelease(
            appId: 'a', version: '1.0.0+1', platform: 'ios', arch: 'aarch64'),
        isNull,
      );
    });

    test("retourne l'empreinte si la Release existe (200)", () async {
      final api = OtaApiClient('http://x',
          client: MockClient((req) async {
        expect(req.url.path, '/api/admin/v1/releases/lookup');
        expect(req.url.queryParameters['release_version'], '1.0.0+1');
        return http.Response(jsonEncode({'baseSha256Hash': 'abc'}), 200);
      }));
      final info = await api.lookupRelease(
          appId: 'a', version: '1.0.0+1', platform: 'ios', arch: 'aarch64');
      expect(info!.baseSha256Hash, 'abc');
    });
  });

  group('FlutterProject', () {
    late Directory dir;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('tk_ota_push_test');
      File(p.join(dir.path, 'pubspec.yaml'))
          .writeAsStringSync('name: demo\nversion: 1.0.0+1\n');
      File(p.join(dir.path, 'shorebird.yaml'))
          .writeAsStringSync('app_id: demo-app\npatch_public_key: old\n');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('lit version et app_id', () {
      final project = FlutterProject(dir);
      expect(project.version, '1.0.0+1');
      expect(project.appId, 'demo-app');
    });

    test('lit version, app_id, tenant_id, base_url et channel dans shorebird.yaml', () {
      File(p.join(dir.path, 'shorebird.yaml')).writeAsStringSync('''
tenant_id: sara-money
app_id: demo-app
base_url: https://ota.saramoney.cm
channel: beta
patch_public_key: old
''');
      final project = FlutterProject(dir);
      expect(project.version, '1.0.0+1');
      expect(project.appId, 'demo-app');
      expect(project.tenantId, 'sara-money');
      expect(project.baseUrl, 'https://ota.saramoney.cm');
      expect(project.channel, 'beta');
    });

    test('met à jour la version et la clé publique', () {
      final project = FlutterProject(dir)
        ..writeVersion('1.0.0+2')
        ..writePublicKey('NEWKEY');
      expect(project.version, '1.0.0+2');
      expect(project.shorebirdYaml.readAsStringSync(),
          contains('patch_public_key: NEWKEY'));
    });
  });

  group('RemoteConfigGatekeeper (Filtrage en 3 étapes - Défi 6.2)', () {
    test('Condition 1 : bloque (0 appel) si target_release_version != version installée', () async {
      final fakeUpdater = FakeShorebirdUpdater(installedPatchNumber: null);
      final sdk = TkOtaPush.init(
        updater: fakeUpdater,
        appReleaseVersion: '1.0.0+2',
        enableGatekeeper: true,
      );

      final outcome = await sdk.syncWithRemoteConfig(
        const OtaRemoteConfig(
          targetReleaseVersion: '1.0.0+3',
          patchAvailable: true,
          latestPatchNumber: 1,
        ),
      );

      expect(outcome.executionMode, OtaUpdateExecutionMode.blockedByGatekeeper);
      expect(outcome.networkCallPerformed, isFalse);
      expect(
        outcome.gatekeeperEvaluation?.verdict,
        GatekeeperVerdict.skippedVersionMismatch,
      );
      expect(fakeUpdater.checkForUpdateCalls, 0);
      expect(fakeUpdater.updateCalls, 0);
    });

    test('Condition 2 : bloque (0 appel) si patch_available == false', () async {
      final fakeUpdater = FakeShorebirdUpdater(installedPatchNumber: null);
      final sdk = TkOtaPush.init(
        updater: fakeUpdater,
        appReleaseVersion: '1.0.0+2',
        enableGatekeeper: true,
      );

      final outcome = await sdk.syncWithRemoteConfig(
        const OtaRemoteConfig(
          targetReleaseVersion: '1.0.0+2',
          patchAvailable: false,
          latestPatchNumber: 1,
        ),
      );

      expect(outcome.executionMode, OtaUpdateExecutionMode.blockedByGatekeeper);
      expect(outcome.networkCallPerformed, isFalse);
      expect(
        outcome.gatekeeperEvaluation?.verdict,
        GatekeeperVerdict.skippedNoPatchAvailable,
      );
      expect(fakeUpdater.checkForUpdateCalls, 0);
    });

    test('Condition 3 : bloque (0 appel) si current_patch_number >= latest_patch_number', () async {
      final fakeUpdater = FakeShorebirdUpdater(installedPatchNumber: 2);
      final sdk = TkOtaPush.init(
        updater: fakeUpdater,
        appReleaseVersion: '1.0.0+2',
        enableGatekeeper: true,
      );

      final outcome = await sdk.syncWithRemoteConfig(
        const OtaRemoteConfig(
          targetReleaseVersion: '1.0.0+2',
          patchAvailable: true,
          latestPatchNumber: 2,
        ),
      );

      expect(outcome.executionMode, OtaUpdateExecutionMode.blockedByGatekeeper);
      expect(outcome.networkCallPerformed, isFalse);
      expect(
        outcome.gatekeeperEvaluation?.verdict,
        GatekeeperVerdict.skippedAlreadyUpToDate,
      );
      expect(fakeUpdater.checkForUpdateCalls, 0);
    });

    test('Mode Silencieux (force_update: false) : télécharge en arrière-plan quand les 3 conditions sont réunies', () async {
      final fakeUpdater = FakeShorebirdUpdater(installedPatchNumber: 1);
      final sdk = TkOtaPush.init(
        updater: fakeUpdater,
        appReleaseVersion: '1.0.0+2',
        enableGatekeeper: true,
      );

      final outcome = await sdk.syncWithRemoteConfig(
        const OtaRemoteConfig(
          targetReleaseVersion: '1.0.0+2',
          patchAvailable: true,
          latestPatchNumber: 2,
          forceUpdate: false,
        ),
      );

      expect(outcome.executionMode, OtaUpdateExecutionMode.silentBackgroundUpdate);
      expect(outcome.networkCallPerformed, isTrue);
      expect(outcome.patchDownloaded, isTrue);
      expect(outcome.restartRequired, isFalse);
      expect(fakeUpdater.checkForUpdateCalls, 1);
      expect(fakeUpdater.updateCalls, 1);
    });

    test('Mode Silencieux avec Wi-Fi requis : planifie une tâche workmanager si en 3G/4G', () async {
      final fakeUpdater = FakeShorebirdUpdater(installedPatchNumber: null);
      final scheduler = InMemoryOtaBackgroundScheduler();
      final sdk = TkOtaPush.init(
        updater: fakeUpdater,
        appReleaseVersion: '1.0.0+2',
        requireWifiForSilentUpdate: true,
        environmentMonitor: const DefaultOtaEnvironmentMonitor(
          defaultConnectivity: OtaConnectivityType.mobile,
          defaultBatteryPercentage: 85,
        ),
        backgroundScheduler: scheduler,
      );

      final outcome = await sdk.syncWithRemoteConfig(
        const OtaRemoteConfig(
          targetReleaseVersion: '1.0.0+2',
          patchAvailable: true,
          latestPatchNumber: 1,
          forceUpdate: false,
        ),
      );

      expect(outcome.executionMode, OtaUpdateExecutionMode.deferredToBackgroundTask);
      expect(outcome.networkCallPerformed, isFalse);
      expect(scheduler.scheduledTasks, hasLength(1));
      expect(fakeUpdater.checkForUpdateCalls, 0);
    });

    test('Mode Critique Forcé (force_update: true) : invoque la modale bloquante et télécharge immédiatement', () async {
      final fakeUpdater = FakeShorebirdUpdater(installedPatchNumber: null);
      var modalDisplayed = false;

      final sdk = TkOtaPush.init(
        updater: fakeUpdater,
        appReleaseVersion: '1.0.0+2',
        requireWifiForSilentUpdate: true, // Ignoré en mode critique !
        environmentMonitor: const DefaultOtaEnvironmentMonitor(
          defaultConnectivity: OtaConnectivityType.mobile,
        ),
        onCriticalUpdateRequired: (config, triggerDownload) async {
          modalDisplayed = true;
          await triggerDownload();
        },
      );

      final outcome = await sdk.syncWithRemoteConfig(
        const OtaRemoteConfig(
          targetReleaseVersion: '1.0.0+2',
          patchAvailable: true,
          latestPatchNumber: 1,
          forceUpdate: true,
          releaseNotes: 'Correctif de sécurité critique Sara Money',
        ),
      );

      expect(modalDisplayed, isTrue);
      expect(outcome.executionMode, OtaUpdateExecutionMode.criticalForcedUpdate);
      expect(outcome.networkCallPerformed, isTrue);
      expect(outcome.patchDownloaded, isTrue);
      expect(outcome.restartRequired, isTrue);
      expect(fakeUpdater.checkForUpdateCalls, 1);
      expect(fakeUpdater.updateCalls, 1);
    });
  });

  group('Résilience Post-Rollback & Bouclier de Sécurité Mobile (TICKET-OTA-12 - Défis 13.1, 8.3 & 8.6)', () {
    test('Défi 13.1 : détecte un Rollback au démarrage (Patch #2 -> Patch #1) et invoque onRollbackDetected pour nettoyer le cache local', () async {
      final stateStore = InMemoryOtaPatchStateStore();
      final tracker = OtaRollbackTracker(store: stateStore);

      // 1. Premier démarrage avec le Patch #2 installé
      final fakeUpdater = FakeShorebirdUpdater(installedPatchNumber: 2);
      OtaRollbackEvent? capturedRollback;
      var localCachePurged = false;

      final sdk = TkOtaPush.init(
        updater: fakeUpdater,
        appReleaseVersion: '1.0.0+2',
        rollbackTracker: tracker,
        onRollbackDetected: (event) async {
          capturedRollback = event;
          localCachePurged = true;
        },
      );

      final firstBootEvent = await sdk.verifyStartupAndHandleRollback();
      expect(firstBootEvent, isNull);
      expect(localCachePurged, isFalse);

      // 2. Le Patch #2 crashe et est révoqué -> l'application redémarre sur le Patch #1 (ou 0)
      fakeUpdater.installedPatchNumber = 1;
      final secondBootEvent = await sdk.verifyStartupAndHandleRollback();

      expect(secondBootEvent, isNotNull);
      expect(capturedRollback, isNotNull);
      expect(capturedRollback!.previousPatchNumber, 2);
      expect(capturedRollback!.restoredPatchNumber, 1);
      expect(localCachePurged, isTrue);
    });

    test('Défi 8.6.3 (Anti-Repackaging) : autorise un APK officiel partagé par Xender mais bloque un faux APK modifié et re-signé', () async {
      const bankOfficialCertSha256 =
          'A1:B2:C3:D4:E5:F6:01:02:03:04:05:06:07:08:09:10:11:12:13:14:15:16:17:18:19:20:21:22:23:24:25:26';

      // Cas A : Vrai APK officiel de la banque partagé hors-ligne par Xender (même certificat de signature)
      final xenderInspector = FakeDeviceIntegrityInspector(
        installedApkSignatureSha256: bankOfficialCertSha256.toLowerCase().replaceAll(':', ''),
        rootedOrJailbroken: false,
      );
      final fakeUpdater = FakeShorebirdUpdater(installedPatchNumber: null);

      final sdkOfficialXender = TkOtaPush.init(
        updater: fakeUpdater,
        appReleaseVersion: '1.0.0+2',
        securityPolicy: const OtaSecurityPolicy(
          expectedApkSignaturesSha256: {bankOfficialCertSha256},
          blockRootedOrJailbrokenDevices: true,
        ),
        deviceIntegrityInspector: xenderInspector,
      );

      final outcomeAllowed = await sdkOfficialXender.syncWithRemoteConfig(
        const OtaRemoteConfig(
          targetReleaseVersion: '1.0.0+2',
          patchAvailable: true,
          latestPatchNumber: 1,
        ),
      );
      expect(outcomeAllowed.executionMode, OtaUpdateExecutionMode.silentBackgroundUpdate);
      expect(outcomeAllowed.patchDownloaded, isTrue);

      // Cas B : Faux APK pirate modifié et re-signé partagé sur WhatsApp
      final pirateInspector = FakeDeviceIntegrityInspector(
        installedApkSignatureSha256: 'DE:AD:BE:EF:00:00:11:22:33',
        rootedOrJailbroken: false,
      );
      OtaSecurityVerdict? capturedViolation;

      final sdkPirate = TkOtaPush.init(
        updater: FakeShorebirdUpdater(installedPatchNumber: null),
        appReleaseVersion: '1.0.0+2',
        securityPolicy: const OtaSecurityPolicy(
          expectedApkSignaturesSha256: {bankOfficialCertSha256},
        ),
        deviceIntegrityInspector: pirateInspector,
        onSecurityViolation: (verdict) async {
          capturedViolation = verdict;
        },
      );

      final outcomeBlocked = await sdkPirate.syncWithRemoteConfig(
        const OtaRemoteConfig(
          targetReleaseVersion: '1.0.0+2',
          patchAvailable: true,
          latestPatchNumber: 1,
        ),
      );
      expect(outcomeBlocked.executionMode, OtaUpdateExecutionMode.blockedBySecurityShield);
      expect(outcomeBlocked.networkCallPerformed, isFalse);
      expect(outcomeBlocked.patchDownloaded, isFalse);
      expect(capturedViolation, isNotNull);
      expect(capturedViolation!.violationType, OtaSecurityViolationType.apkSignatureMismatch);
    });

    test('Défi 8.6.2 & 8.3.2 : bloque un appareil Rooté/Jailbreaké et valide le Certificate Pinning TLS SHA-256', () async {
      final rootedInspector = FakeDeviceIntegrityInspector(
        rootedOrJailbroken: true,
      );
      final sdkRooted = TkOtaPush.init(
        updater: FakeShorebirdUpdater(installedPatchNumber: null),
        appReleaseVersion: '1.0.0+2',
        securityPolicy: const OtaSecurityPolicy(
          blockRootedOrJailbrokenDevices: true,
        ),
        deviceIntegrityInspector: rootedInspector,
      );

      final outcome = await sdkRooted.syncWithRemoteConfig(
        const OtaRemoteConfig(
          targetReleaseVersion: '1.0.0+2',
          patchAvailable: true,
          latestPatchNumber: 1,
        ),
      );
      expect(outcome.executionMode, OtaUpdateExecutionMode.blockedBySecurityShield);
      expect(
        outcome.securityVerdict?.violationType,
        OtaSecurityViolationType.deviceRootedOrJailbroken,
      );

      // Test Certificate Pinning TLS SHA-256 (Défi 8.3.2)
      final serverCertDer = utf8.encode('OFFICIAL_SARA_MONEY_TLS_1_3_CERT_DER_BYTES');
      final pinnedSha256 = OtaCertificatePinner.computeDerSha256Hex(serverCertDer);
      final pinner = OtaCertificatePinner(
        pinnedSha256Fingerprints: {pinnedSha256},
        enforcedHosts: {'ota.saramoney.com'},
      );

      expect(
        pinner.verifyCertificateDer(serverCertDer, host: 'ota.saramoney.com'),
        isTrue,
      );
      expect(
        pinner.verifyCertificateDer(utf8.encode('MITM_PROXY_FAKE_CERT'), host: 'ota.saramoney.com'),
        isFalse,
      );
    });
  });

  group('Garde-Fou d\'Intégrité des Assets & OtaAssetManager (TICKET-OTA-13 - Défi 10.1 & 10.2)', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('tk_ota_assets_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('Défi 10.1 : FlutterProject.computeAssetsManifestHash détecte tout ajout ou modification dans assets/', () {
      final assetsDir = Directory(p.join(tempDir.path, 'assets', 'images'))
        ..createSync(recursive: true);
      File(p.join(assetsDir.path, 'logo.png')).writeAsStringSync('PNG_LOGO_V1');

      File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: sara_money
version: 1.0.0+1
flutter:
  assets:
    - assets/images/
''');

      final project = FlutterProject(tempDir);
      final hashV1 = project.computeAssetsManifestHash();
      expect(hashV1, isNotEmpty);

      // Même contenu -> même hash déterministe
      expect(project.computeAssetsManifestHash(), equals(hashV1));

      // Ajout d'un nouvel asset promo.png -> le hash change immédiatement
      File(p.join(assetsDir.path, 'promo.png')).writeAsStringSync('NEW_PROMO_BANNER');
      final hashV2 = project.computeAssetsManifestHash();
      expect(hashV2, isNot(equals(hashV1)));
    });

    test('Défi 10.2 : OtaAssetManager télécharge, vérifie le SHA-256, met en cache et rejette un asset corrompu', () async {
      final assetBytes = utf8.encode('{"welcome": "Bienvenue sur Sara Money"}');
      final validSha256 = sha256.convert(assetBytes).toString();
      var networkCalls = 0;

      final mockClient = MockClient((req) async {
        networkCalls++;
        return http.Response.bytes(assetBytes, 200);
      });

      final assetManager = OtaAssetManager(
        cacheDirectory: Directory(p.join(tempDir.path, 'ota_asset_cache')),
        httpClient: mockClient,
      );

      final descriptor = OtaRemoteAssetDescriptor(
        assetKey: 'assets/i18n/fr_CM.json',
        downloadUrl: 'https://ota.saramoney.com/assets/fr_CM.json',
        expectedSha256: validSha256,
      );

      // 1er appel : télécharge sur le réseau et vérifie le SHA-256
      final cachedFile1 = await assetManager.getOrDownloadAsset(descriptor);
      expect(cachedFile1.existsSync(), isTrue);
      expect(cachedFile1.readAsStringSync(), contains('Bienvenue sur Sara Money'));
      expect(networkCalls, 1);

      // 2ème appel : lu directement depuis le cache local (0 appel réseau)
      final cachedFile2 = await assetManager.getOrDownloadAsset(descriptor);
      expect(cachedFile2.path, cachedFile1.path);
      expect(networkCalls, 1);

      // 3ème appel avec un SHA-256 attendu différent -> lève OtaAssetIntegrityException
      final corruptedDescriptor = OtaRemoteAssetDescriptor(
        assetKey: 'assets/i18n/tampered.json',
        downloadUrl: 'https://ota.saramoney.com/assets/tampered.json',
        expectedSha256: '0000000000000000000000000000000000000000000000000000000000000000',
      );
      expect(
        () => assetManager.getOrDownloadAsset(corruptedDescriptor),
        throwsA(isA<OtaAssetIntegrityException>()),
      );
    });
  });

  group('Identification d\'Appareil & Support N3 (readClientId / readShortSupportCode / readDeviceIdentity)', () {
    test('Lit correctement client_id depuis shorebird_updater/state.json et génère le Code Court #8CAR', () async {
      final tempDir = await Directory.systemTemp.createTemp('tk_ota_identity_');
      addTearDown(() => tempDir.delete(recursive: true));

      final updaterDir = Directory(p.join(tempDir.path, 'shorebird_updater'));
      await updaterDir.create(recursive: true);
      final stateFile = File(p.join(updaterDir.path, 'state.json'));
      await stateFile.writeAsString(jsonEncode({
        'client_id': '6959347f-ec8d-4b50-8562-a9562443ac3b',
        'release_version': '1.0.0+13',
        'queued_events': <dynamic>[],
      }));

      final fakeUpdater = FakeShorebirdUpdater(installedPatchNumber: 2);
      final sdk = TkOtaPush.init(
        updater: fakeUpdater,
        appReleaseVersion: '1.0.0+13',
      );

      final clientId = await sdk.readClientId(
        appSupportDirectoryPath: tempDir.path,
      );
      final shortCode = await sdk.readShortSupportCode(
        appSupportDirectoryPath: tempDir.path,
      );
      final identity = await sdk.readDeviceIdentity(
        appSupportDirectoryPath: tempDir.path,
      );

      expect(clientId, '6959347f-ec8d-4b50-8562-a9562443ac3b');
      expect(shortCode, '#6959347F');
      expect(identity, isNotNull);
      expect(identity!.clientId, '6959347f-ec8d-4b50-8562-a9562443ac3b');
      expect(identity.shortSupportCode, '#6959347F');
      expect(identity.releaseVersion, '1.0.0+13');
      expect(identity.currentPatchNumber, 2);
      expect(identity.track, 'stable');
    });
  });
}
