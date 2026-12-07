import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:shorebird_code_push/shorebird_code_push.dart';

import 'environment/ota_environment.dart';
import 'gatekeeper/remote_config_gatekeeper.dart';
import 'models/ota_remote_config.dart';
import 'security/ota_security_shield.dart';

/// Identité OTA complète d'un téléphone mobile pour le Diagnostic Support N3 et l'enrôlement Canary QA.
class OtaDeviceIdentity {
  const OtaDeviceIdentity({
    required this.clientId,
    required this.shortSupportCode,
    required this.releaseVersion,
    required this.track,
    this.currentPatchNumber,
  });

  /// UUID v4 unique généré et persisté sur le disque du téléphone par le moteur natif Rust (`state.json`).
  final String clientId;

  /// Code court à 8 caractères (ex: `#6959347F`) facile à dicter au Support N3 ou à saisir dans la Console Web.
  final String shortSupportCode;

  /// Version de base installée depuis le Store (ex: `1.0.0+13`).
  final String releaseVersion;

  /// Canal OTA actuellement écouté (`stable` ou `staging`).
  final String track;

  /// Numéro du patch actuellement actif (`null` si aucun patch n'est appliqué).
  final int? currentPatchNumber;

  Map<String, dynamic> toJson() => {
        'client_id': clientId,
        'short_support_code': shortSupportCode,
        'release_version': releaseVersion,
        'track': track,
        'current_patch_number': currentPatchNumber,
      };
}

/// Mode d'exécution appliqué par le SDK lors d'une synchronisation OTA.
enum OtaUpdateExecutionMode {
  /// Aucun appel au serveur OTA n'a été effectué (bloqué par le Gatekeeper).
  blockedByGatekeeper,

  /// Bloqué par le Bouclier de Sécurité Mobile (APK repackagé / signature invalide ou appareil Rooté/Jailbreaké).
  blockedBySecurityShield,

  /// Mise à jour silencieuse différée en tâche de fond (`workmanager`) en attente de Wi-Fi ou batterie.
  deferredToBackgroundTask,

  /// Mise à jour silencieuse exécutée en arrière-plan (sera appliquée au prochain démarrage).
  silentBackgroundUpdate,

  /// Mise à jour critique forcée (`force_update: true`) avec déclenchement de modale bloquante.
  criticalForcedUpdate,
}

/// Résultat complet d'un cycle d'évaluation et de mise à jour (`syncWithRemoteConfig`).
class OtaSyncOutcome {
  const OtaSyncOutcome({
    required this.executionMode,
    required this.networkCallPerformed,
    required this.patchDownloaded,
    required this.restartRequired,
    this.gatekeeperEvaluation,
    this.securityVerdict,
    this.rollbackEvent,
    this.message,
  });

  final OtaUpdateExecutionMode executionMode;
  final bool networkCallPerformed;
  final bool patchDownloaded;
  final bool restartRequired;
  final GatekeeperEvaluation? gatekeeperEvaluation;
  final OtaSecurityVerdict? securityVerdict;
  final OtaRollbackEvent? rollbackEvent;
  final String? message;
}

/// Callback invoqué lorsqu'une mise à jour critique forcée (`force_update: true`)
/// nécessite l'affichage d'une modale bloquante dans l'application hôte.
typedef CriticalUpdateHandler = Future<void> Function(
  OtaRemoteConfig config,
  Future<bool> Function() triggerImmediateDownload,
);

/// Alias rétrocompatible avec les anciennes références `SaraOta` et `EntrepriseOta`.
typedef SaraOta = TkOtaPush;
typedef EntrepriseOta = TkOtaPush;

/// SDK mobile `tk_ota_push` au-dessus de l'Updater Rust embarqué (Défis 6.2, 8.3, 8.6 & 13.1).
///
/// Intègre :
/// 1. Le **Remote Config Gatekeeper** en 3 étapes (zéro appel inutile au lancement).
/// 2. La **Détection de Rollback au Démarrage** (`last_executed_patch` + hook `onRollbackDetected` pour nettoyer le cache local).
/// 3. Le **Bouclier de Sécurité Mobile** (Vérification SHA-256 du certificat APK Anti-Repackaging Xender/WhatsApp, Détection Root/Jailbreak, Certificate Pinning TLS).
/// 4. La vérification des conditions réseau/batterie (`connectivity_plus` / `workmanager`).
/// 5. Le pilotage des mises à jour **Silencieuses** (`force_update: false`) vs **Critiques Forcées** (`force_update: true`).
class TkOtaPush {
  TkOtaPush({
    ShorebirdUpdater? updater,
    this.appReleaseVersion = '',
    this.enableGatekeeper = true,
    this.requireWifiForSilentUpdate = false,
    this.minBatteryPercentageForSilentUpdate = 20,
    OtaEnvironmentMonitor? environmentMonitor,
    OtaBackgroundScheduler? backgroundScheduler,
    OtaSecurityPolicy? securityPolicy,
    OtaDeviceIntegrityInspector? deviceIntegrityInspector,
    OtaRollbackTracker? rollbackTracker,
    this.onCriticalUpdateRequired,
    this.onRollbackDetected,
    this.onSecurityViolation,
  })  : _updater = updater ?? ShorebirdUpdater(),
        _environmentMonitor =
            environmentMonitor ?? const DefaultOtaEnvironmentMonitor(),
        _backgroundScheduler =
            backgroundScheduler ?? InMemoryOtaBackgroundScheduler(),
        securityPolicy = securityPolicy ?? const OtaSecurityPolicy(),
        _deviceIntegrityInspector =
            deviceIntegrityInspector ?? DefaultOtaDeviceIntegrityInspector(),
        _rollbackTracker = rollbackTracker ?? OtaRollbackTracker();

  static TkOtaPush? _instance;

  /// Instance partagée initialisée via [TkOtaPush.init].
  static TkOtaPush get instance => _instance ??= TkOtaPush();

  /// Initialise le SDK `tk_ota_push` avec ou sans le système de filtrage Gatekeeper,
  /// la détection de rollback et le bouclier de sécurité mobile.
  static TkOtaPush init({
    ShorebirdUpdater? updater,
    required String appReleaseVersion,
    bool enableGatekeeper = true,
    bool requireWifiForSilentUpdate = false,
    int minBatteryPercentageForSilentUpdate = 20,
    OtaEnvironmentMonitor? environmentMonitor,
    OtaBackgroundScheduler? backgroundScheduler,
    OtaSecurityPolicy? securityPolicy,
    OtaDeviceIntegrityInspector? deviceIntegrityInspector,
    OtaRollbackTracker? rollbackTracker,
    CriticalUpdateHandler? onCriticalUpdateRequired,
    RollbackDetectedHandler? onRollbackDetected,
    SecurityViolationHandler? onSecurityViolation,
  }) {
    final sdk = TkOtaPush(
      updater: updater,
      appReleaseVersion: appReleaseVersion,
      enableGatekeeper: enableGatekeeper,
      requireWifiForSilentUpdate: requireWifiForSilentUpdate,
      minBatteryPercentageForSilentUpdate: minBatteryPercentageForSilentUpdate,
      environmentMonitor: environmentMonitor,
      backgroundScheduler: backgroundScheduler,
      securityPolicy: securityPolicy,
      deviceIntegrityInspector: deviceIntegrityInspector,
      rollbackTracker: rollbackTracker,
      onCriticalUpdateRequired: onCriticalUpdateRequired,
      onRollbackDetected: onRollbackDetected,
      onSecurityViolation: onSecurityViolation,
    );
    _instance = sdk;
    return sdk;
  }

  final ShorebirdUpdater _updater;
  final String appReleaseVersion;
  final bool enableGatekeeper;
  final bool requireWifiForSilentUpdate;
  final int minBatteryPercentageForSilentUpdate;
  final OtaEnvironmentMonitor _environmentMonitor;
  final OtaBackgroundScheduler _backgroundScheduler;
  final OtaSecurityPolicy securityPolicy;
  final OtaDeviceIntegrityInspector _deviceIntegrityInspector;
  final OtaRollbackTracker _rollbackTracker;
  final CriticalUpdateHandler? onCriticalUpdateRequired;
  final RollbackDetectedHandler? onRollbackDetected;
  final SecurityViolationHandler? onSecurityViolation;
  final RemoteConfigGatekeeper _gatekeeper = const RemoteConfigGatekeeper();

  UpdateTrack _track = UpdateTrack.stable;

  /// Canal actuellement écouté (`stable` par défaut, `staging` en mode QA).
  UpdateTrack get track => _track;

  /// Vrai si l'Updater natif Rust est disponible (build release avec le moteur patché).
  bool get isAvailable => _updater.isAvailable;

  /// Bascule l'appareil sur le canal interne `staging` (menu secret QA).
  void enableQaMode() => _track = UpdateTrack.staging;

  /// Revient sur le canal public `stable`.
  void disableQaMode() => _track = UpdateTrack.stable;

  /// Numéro du patch actuellement exécuté (`null` si aucun patch n'est installé).
  Future<int?> currentPatchNumber() async =>
      (await _updater.readCurrentPatch())?.number;

  /// Lit l'UUID unique du téléphone (`client_id`) généré et persisté par le moteur natif Rust
  /// dans `shorebird_updater/state.json` (ou `patches_state.json`).
  ///
  /// - Aucune dépendance externe requise : détecte automatiquement le bac à sable Android (`/data/user/0/<pkg>/files`)
  ///   et iOS (`Library/Application Support` / `Documents`).
  /// - Vous pouvez également passer [appSupportDirectoryPath] (ex: `(await getApplicationSupportDirectory()).path`).
  Future<String?> readClientId({String? appSupportDirectoryPath}) async {
    final candidateDirs = <String>[
      if (appSupportDirectoryPath != null &&
          appSupportDirectoryPath.trim().isNotEmpty)
        appSupportDirectoryPath.trim(),
    ];

    try {
      // Détection automatique du répertoire applicatif privé Android / iOS à partir du dossier temporaire système
      final tempDir = Directory.systemTemp;
      final sandboxRoot = tempDir.parent.path;
      candidateDirs.addAll([
        p.join(sandboxRoot, 'files'), // Android: /data/user/0/<pkg>/files
        p.join(sandboxRoot, 'Library', 'Application Support'), // iOS: <Sandbox>/Library/Application Support
        p.join(sandboxRoot, 'Documents'), // iOS fallback
        tempDir.path,
      ]);
    } catch (_) {
      // Ignoré si l'accès au système de fichiers est restreint
    }

    const fileNames = <String>[
      'state.json',
      'patches_state.json',
    ];

    for (final baseDir in candidateDirs) {
      for (final subDir in <String>['shorebird_updater', '']) {
        for (final fileName in fileNames) {
          final filePath = subDir.isEmpty
              ? p.join(baseDir, fileName)
              : p.join(baseDir, subDir, fileName);
          try {
            final file = File(filePath);
            if (!await file.exists()) continue;
            final content = await file.readAsString();
            final decoded = jsonDecode(content);
            if (decoded is Map<String, dynamic>) {
              final rawId = decoded['client_id']?.toString().trim();
              if (rawId != null && rawId.isNotEmpty) {
                return rawId;
              }
            }
          } catch (_) {
            continue;
          }
        }
      }
    }
    return null;
  }

  /// Retourne le **Code Court Support N3** à 8 caractères (ex: `#6959347F`) dérivé du `client_id` UUID du téléphone.
  ///
  /// Ce code court est directement reconnu par la barre de recherche de la Console Web (`/support`)
  /// pour diagnostiquer l'appareil ou l'enrôler en Whitelist Canary QA sans dicter les 36 caractères de l'UUID.
  Future<String?> readShortSupportCode({String? appSupportDirectoryPath}) async {
    final clientId = await readClientId(
      appSupportDirectoryPath: appSupportDirectoryPath,
    );
    if (clientId == null || clientId.isEmpty) return null;
    final clean = clientId.replaceAll('-', '').toUpperCase();
    final prefix = clean.length >= 8 ? clean.substring(0, 8) : clean;
    return '#$prefix';
  }

  /// Retourne l'identité complète de l'appareil ([OtaDeviceIdentity]) incluant son `clientId` UUID,
  /// son `shortSupportCode` (`#6959347F`), sa `releaseVersion`, son `track` et son `currentPatchNumber`.
  Future<OtaDeviceIdentity?> readDeviceIdentity({
    String? appSupportDirectoryPath,
  }) async {
    final clientId = await readClientId(
      appSupportDirectoryPath: appSupportDirectoryPath,
    );
    if (clientId == null || clientId.isEmpty) return null;
    final clean = clientId.replaceAll('-', '').toUpperCase();
    final shortCode =
        '#${clean.length >= 8 ? clean.substring(0, 8) : clean}';
    final patchNum = await currentPatchNumber();
    return OtaDeviceIdentity(
      clientId: clientId,
      shortSupportCode: shortCode,
      releaseVersion: appReleaseVersion,
      track: _track.name,
      currentPatchNumber: patchNum,
    );
  }

  /// Vérifie la présence d'un patch sur le canal courant (`/api/v1/patches/check`).
  Future<UpdateStatus> checkForUpdate() =>
      _updater.checkForUpdate(track: _track);

  /// Télécharge le patch ; il sera appliqué au prochain démarrage à froid.
  Future<void> update() => _updater.update(track: _track);

  /// Vérifie puis télécharge directement si un patch est disponible.
  Future<bool> checkAndUpdate() async {
    if (!isAvailable) return false;
    final status = await checkForUpdate();
    if (status != UpdateStatus.outdated) return false;
    await update();
    return true;
  }

  /// Vérifie au démarrage si un Rollback a eu lieu (`current_patch < last_executed_patch` — Défi 13.1).
  /// Si oui, invoque immédiatement [onRollbackDetected] pour nettoyer le cache local avant l'initialisation métier.
  Future<OtaRollbackEvent?> verifyStartupAndHandleRollback({
    String? overrideAppReleaseVersion,
  }) async {
    final installedVersion =
        (overrideAppReleaseVersion ?? appReleaseVersion).trim();
    final localPatchNumber = await currentPatchNumber();
    final event = await _rollbackTracker.evaluateAndRecord(
      releaseVersion: installedVersion,
      currentPatchNumber: localPatchNumber,
    );
    if (event != null && onRollbackDetected != null) {
      await onRollbackDetected!(event);
    }
    return event;
  }

  /// Évalue le Bouclier de Sécurité Mobile, la détection de Rollback et le Remote Config via le Gatekeeper en 3 étapes,
  /// puis applique la politique de mise à jour (Silencieuse en arrière-plan ou Critique Forcée).
  Future<OtaSyncOutcome> syncWithRemoteConfig(
    OtaRemoteConfig remoteConfig, {
    String? overrideAppReleaseVersion,
  }) async {
    final installedVersion =
        (overrideAppReleaseVersion ?? appReleaseVersion).trim();

    // Étape 0a : Détection de Rollback au démarrage & nettoyage préventif du cache local (Défi 13.1)
    final rollbackEvent = await verifyStartupAndHandleRollback(
      overrideAppReleaseVersion: installedVersion,
    );

    // Étape 0b : Bouclier de Sécurité Mobile (Anti-Repackaging Certificat APK SHA-256 & Détection Root/Jailbreak - Défi 8.6)
    final securityVerdict =
        await _deviceIntegrityInspector.evaluatePolicy(securityPolicy);
    if (!securityVerdict.isTrusted) {
      if (onSecurityViolation != null) {
        await onSecurityViolation!(securityVerdict);
      }
      return OtaSyncOutcome(
        executionMode: OtaUpdateExecutionMode.blockedBySecurityShield,
        networkCallPerformed: false,
        patchDownloaded: false,
        restartRequired: false,
        securityVerdict: securityVerdict,
        rollbackEvent: rollbackEvent,
        message: securityVerdict.reason,
      );
    }

    final localPatchNumber = await currentPatchNumber();

    GatekeeperEvaluation? evaluation;
    if (enableGatekeeper) {
      evaluation = _gatekeeper.evaluate(
        installedReleaseVersion: installedVersion,
        currentPatchNumber: localPatchNumber,
        remoteConfig: remoteConfig,
      );

      // Si l'une des 3 conditions échoue -> 0 appel réseau vers le serveur OTA !
      if (!evaluation.shouldCallOtaServer) {
        return OtaSyncOutcome(
          executionMode: OtaUpdateExecutionMode.blockedByGatekeeper,
          networkCallPerformed: false,
          patchDownloaded: false,
          restartRequired: false,
          gatekeeperEvaluation: evaluation,
          securityVerdict: securityVerdict,
          rollbackEvent: rollbackEvent,
          message: evaluation.reason,
        );
      }
    } else {
      evaluation = GatekeeperEvaluation(
        verdict: GatekeeperVerdict.bypassedGatekeeperDisabled,
        shouldCallOtaServer: true,
        installedReleaseVersion: installedVersion,
        targetReleaseVersion: remoteConfig.targetReleaseVersion,
        currentPatchNumber: localPatchNumber ?? 0,
        latestPatchNumber: remoteConfig.latestPatchNumber,
        reason: 'Gatekeeper désactivé par configuration -> Appel direct au serveur.',
      );
    }

    // Politique 1 : Mise à jour critique forcée (force_update: true)
    if (remoteConfig.forceUpdate) {
      var downloaded = false;
      Future<bool> downloadCallback() async {
        downloaded = await checkAndUpdate();
        return downloaded;
      }

      if (onCriticalUpdateRequired != null) {
        await onCriticalUpdateRequired!(remoteConfig, downloadCallback);
      } else {
        await downloadCallback();
      }

      return OtaSyncOutcome(
        executionMode: OtaUpdateExecutionMode.criticalForcedUpdate,
        networkCallPerformed: true,
        patchDownloaded: downloaded,
        restartRequired: downloaded,
        gatekeeperEvaluation: evaluation,
        securityVerdict: securityVerdict,
        rollbackEvent: rollbackEvent,
        message: downloaded
            ? 'Mise à jour critique #${remoteConfig.latestPatchNumber} téléchargée. Redémarrage immédiat requis.'
            : 'Vérification critique effectuée.',
      );
    }

    // Politique 2 : Mise à jour silencieuse (force_update: false)
    final conditions = await _environmentMonitor.checkConditions();
    final wifiOk = !requireWifiForSilentUpdate || conditions.isUnmeteredWifi;
    final batteryOk = conditions.isCharging ||
        conditions.batteryPercentage >= minBatteryPercentageForSilentUpdate;

    if (!conditions.isOnline || !wifiOk || !batteryOk) {
      await _backgroundScheduler.scheduleSilentUpdateTask(
        taskUniqueName:
            'tk_ota_silent_patch_${remoteConfig.targetReleaseVersion}_${remoteConfig.latestPatchNumber}',
        requireWifi: requireWifiForSilentUpdate,
        requireBatteryNotLow: true,
      );
      return OtaSyncOutcome(
        executionMode: OtaUpdateExecutionMode.deferredToBackgroundTask,
        networkCallPerformed: false,
        patchDownloaded: false,
        restartRequired: false,
        gatekeeperEvaluation: evaluation,
        securityVerdict: securityVerdict,
        rollbackEvent: rollbackEvent,
        message:
            'Mise à jour silencieuse planifiée en arrière-plan (workmanager) : en attente des conditions Wi-Fi / Batterie.',
      );
    }

    final downloaded = await checkAndUpdate();
    return OtaSyncOutcome(
      executionMode: OtaUpdateExecutionMode.silentBackgroundUpdate,
      networkCallPerformed: true,
      patchDownloaded: downloaded,
      restartRequired: false,
      gatekeeperEvaluation: evaluation,
      securityVerdict: securityVerdict,
      rollbackEvent: rollbackEvent,
      message: downloaded
          ? 'Patch #${remoteConfig.latestPatchNumber} téléchargé silencieusement en arrière-plan. Il sera appliqué au prochain démarrage.'
          : 'Aucun nouveau binaire à télécharger.',
    );
  }
}
