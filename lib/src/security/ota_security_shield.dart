import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// Détails d'un événement de Rollback détecté au démarrage (Défi 13.1).
class OtaRollbackEvent {
  const OtaRollbackEvent({
    required this.releaseVersion,
    required this.previousPatchNumber,
    required this.restoredPatchNumber,
    required this.detectedAt,
  });

  /// Version de la Release Store active (ex: `1.0.0+1`).
  final String releaseVersion;

  /// Numéro du patch qui s'exécutait avant le rollback (ex: `2`).
  final int previousPatchNumber;

  /// Numéro du patch restauré après le rollback (`0` si retour à la Release de base, ou `1` si retour au Patch #1).
  final int restoredPatchNumber;

  /// Horodatage de la détection.
  final DateTime detectedAt;

  @override
  String toString() =>
      'OtaRollbackEvent(release: $releaseVersion, fromPatch: #$previousPatchNumber -> toPatch: #$restoredPatchNumber)';
}

/// Callback déclenché au démarrage lorsqu'un rollback est détecté (`current_patch < last_executed_patch`),
/// permettant à l'application hôte de purger ses caches locaux incompatibles (SQLite / Hive / SharedPreferences)
/// avant l'initialisation métier (Défi 13.1).
typedef RollbackDetectedHandler = Future<void> Function(OtaRollbackEvent event);

/// Port de stockage léger pour mémoriser `last_executed_patch` par version de Release (Défi 13.1).
abstract class OtaPatchStateStore {
  Future<int?> readLastExecutedPatch(String releaseVersion);
  Future<void> writeLastExecutedPatch(String releaseVersion, int patchNumber);
}

/// Implémentation en mémoire (par défaut / tests) du stockage de `last_executed_patch`.
class InMemoryOtaPatchStateStore implements OtaPatchStateStore {
  final Map<String, int> _store = {};

  @override
  Future<int?> readLastExecutedPatch(String releaseVersion) async =>
      _store[releaseVersion];

  @override
  Future<void> writeLastExecutedPatch(
      String releaseVersion, int patchNumber) async {
    _store[releaseVersion] = patchNumber;
  }
}

/// Implémentation persistante sur fichier JSON dans le répertoire privé de l'application mobile.
class FileOtaPatchStateStore implements OtaPatchStateStore {
  FileOtaPatchStateStore(this.stateFile);

  final File stateFile;

  Map<String, dynamic> _readAll() {
    if (!stateFile.existsSync()) return {};
    try {
      final decoded = jsonDecode(stateFile.readAsStringSync());
      return decoded is Map<String, dynamic> ? decoded : {};
    } catch (_) {
      return {};
    }
  }

  @override
  Future<int?> readLastExecutedPatch(String releaseVersion) async {
    final map = _readAll();
    final v = map[releaseVersion];
    return v is int ? v : null;
  }

  @override
  Future<void> writeLastExecutedPatch(
      String releaseVersion, int patchNumber) async {
    final map = _readAll();
    map[releaseVersion] = patchNumber;
    stateFile.parent.createSync(recursive: true);
    stateFile.writeAsStringSync(jsonEncode(map));
  }
}

/// Détecteur de Rollback au démarrage (Défi 13.1).
class OtaRollbackTracker {
  OtaRollbackTracker({OtaPatchStateStore? store})
      : _store = store ?? InMemoryOtaPatchStateStore();

  final OtaPatchStateStore _store;

  /// Compare le patch actuellement chargé par le moteur Rust (`currentPatchNumber`, `null` = `0`)
  /// avec le dernier patch exécuté (`last_executed_patch`).
  ///
  /// - Si `effectiveCurrent < lastExecuted`, un Rollback a eu lieu : met à jour le compteur et retourne un [OtaRollbackEvent].
  /// - Sinon, met à jour `last_executed_patch` à `effectiveCurrent` et retourne `null`.
  Future<OtaRollbackEvent?> evaluateAndRecord({
    required String releaseVersion,
    required int? currentPatchNumber,
  }) async {
    final effectiveCurrent = currentPatchNumber ?? 0;
    final previous = await _store.readLastExecutedPatch(releaseVersion);
    await _store.writeLastExecutedPatch(releaseVersion, effectiveCurrent);

    if (previous != null && effectiveCurrent < previous) {
      return OtaRollbackEvent(
        releaseVersion: releaseVersion,
        previousPatchNumber: previous,
        restoredPatchNumber: effectiveCurrent,
        detectedAt: DateTime.now().toUtc(),
      );
    }
    return null;
  }
}

/// Type de violation détectée par le Bouclier de Sécurité Mobile (Défis 8.3 & 8.6).
enum OtaSecurityViolationType {
  /// L'empreinte SHA-256 du certificat de signature de l'APK ne correspond pas au certificat officiel de la banque
  /// (APK pirate modifié et re-signé).
  apkSignatureMismatch,

  /// L'appareil présente des indicateurs de Root (Android) ou de Jailbreak (iOS).
  deviceRootedOrJailbroken,

  /// Le certificat TLS du serveur OTA ne correspond pas à l'empreinte SHA-256 épinglée (attaque MitM).
  tlsCertificatePinningMismatch,
}

/// Verdict retourné par l'inspecteur d'intégrité mobile avant toute opération OTA.
class OtaSecurityVerdict {
  const OtaSecurityVerdict({
    required this.isTrusted,
    this.violationType,
    this.reason,
    this.observedApkSignatureSha256,
  });

  const OtaSecurityVerdict.trusted({this.observedApkSignatureSha256})
      : isTrusted = true,
        violationType = null,
        reason = 'Appareil et signature applicative authentiques.';

  final bool isTrusted;
  final OtaSecurityViolationType? violationType;
  final String? reason;
  final String? observedApkSignatureSha256;
}

/// Callback invoqué lorsqu'une violation de sécurité mobile est détectée.
typedef SecurityViolationHandler = Future<void> Function(
    OtaSecurityVerdict verdict);

/// Politique de sécurité mobile configurée dans [TkOtaPush.init] (Défis 8.3.2, 8.6.2 & 8.6.3).
class OtaSecurityPolicy {
  const OtaSecurityPolicy({
    this.expectedApkSignaturesSha256 = const {},
    this.blockRootedOrJailbrokenDevices = false,
    this.pinnedServerCertSha256Fingerprints = const {},
  });

  /// Liste des empreintes SHA-256 officielles autorisées pour le certificat de signature de l'APK
  /// (ex: `{"A1:B2:C3:...", "a1b2c3..."}`).
  ///
  /// - Si un APK officiel est partagé hors-ligne via **Xender / ShareIt**, son certificat de signature
  ///   reste strictement identique à celui de la banque -> **100 % autorisé**.
  /// - Si un APK a été décompilé, modifié et re-signé par un pirate -> **bloqué immédiatement**.
  final Set<String> expectedApkSignaturesSha256;

  /// Si `true`, bloque le téléchargement et l'application de patchs sur les téléphones Rootés ou Jailbreakés.
  final bool blockRootedOrJailbrokenDevices;

  /// Empreintes SHA-256 des certificats TLS (X.509 DER) autorisés pour le serveur OTA (Certificate Pinning - Défi 8.3.2).
  final Set<String> pinnedServerCertSha256Fingerprints;

  /// Normalise une empreinte hexadécimale SHA-256 (supprime `:`, espaces et met en minuscules).
  static String normalizeSha256(String fingerprint) =>
      fingerprint.replaceAll(RegExp(r'[:\s-]'), '').toLowerCase();
}

/// Inspecteur d'intégrité de l'appareil et du certificat APK (Défi 8.6.2 & 8.6.3).
abstract class OtaDeviceIntegrityInspector {
  /// Retourne l'empreinte SHA-256 du certificat de signature de l'APK actuellement exécuté
  /// (`GET_SIGNING_CERTIFICATES` sur Android), ou `null` si non applicable (ex: iOS / environnement de test).
  Future<String?> readInstalledApkSignatureSha256();

  /// Retourne `true` si l'appareil présente des traces de Root (Android) ou de Jailbreak (iOS).
  Future<bool> isDeviceRootedOrJailbroken();

  /// Évalue la politique de sécurité mobile et retourne un [OtaSecurityVerdict].
  Future<OtaSecurityVerdict> evaluatePolicy(OtaSecurityPolicy policy) async {
    String? observedSig;
    if (policy.expectedApkSignaturesSha256.isNotEmpty) {
      observedSig = await readInstalledApkSignatureSha256();
      final normalizedExpected = policy.expectedApkSignaturesSha256
          .map(OtaSecurityPolicy.normalizeSha256)
          .toSet();
      final normalizedObserved = observedSig != null
          ? OtaSecurityPolicy.normalizeSha256(observedSig)
          : '';

      if (normalizedObserved.isEmpty ||
          !normalizedExpected.contains(normalizedObserved)) {
        return OtaSecurityVerdict(
          isTrusted: false,
          violationType: OtaSecurityViolationType.apkSignatureMismatch,
          observedApkSignatureSha256: observedSig,
          reason:
              'ALERTE ANTI-REPACKAGING : La signature SHA-256 de l\'APK installé (${observedSig ?? "absente"}) '
              'ne correspond pas au certificat officiel de la banque. '
              'Cet APK a été modifié par un tiers non autorisé.',
        );
      }
    }

    if (policy.blockRootedOrJailbrokenDevices) {
      final compromised = await isDeviceRootedOrJailbroken();
      if (compromised) {
        return OtaSecurityVerdict(
          isTrusted: false,
          violationType: OtaSecurityViolationType.deviceRootedOrJailbroken,
          observedApkSignatureSha256: observedSig,
          reason:
              'ALERTE INTÉGRITÉ APPAREIL : Root / Jailbreak détecté sur ce téléphone. '
              'Téléchargement OTA bloqué pour protéger l\'intégrité des binaires bancaires.',
        );
      }
    }

    return OtaSecurityVerdict.trusted(observedApkSignatureSha256: observedSig);
  }
}

/// Implémentation système par défaut de l'inspecteur d'intégrité mobile.
class DefaultOtaDeviceIntegrityInspector extends OtaDeviceIntegrityInspector {
  DefaultOtaDeviceIntegrityInspector({
    this.apkSignatureProvider,
    List<String>? customSuspiciousPaths,
  }) : _suspiciousPaths = customSuspiciousPaths ?? _defaultSuspiciousPaths;

  /// Permet d'injecter le lecteur natif `GET_SIGNING_CERTIFICATES` (MethodChannel Android).
  final Future<String?> Function()? apkSignatureProvider;
  final List<String> _suspiciousPaths;

  static const List<String> _defaultSuspiciousPaths = [
    // Indicateurs Root Android
    '/system/app/Superuser.apk',
    '/sbin/su',
    '/system/bin/su',
    '/system/xbin/su',
    '/data/local/xbin/su',
    '/data/local/bin/su',
    '/system/sd/xbin/su',
    '/sbin/magisk',
    // Indicateurs Jailbreak iOS
    '/Applications/Cydia.app',
    '/Library/MobileSubstrate/MobileSubstrate.dylib',
    '/private/var/lib/apt',
    '/private/var/stash',
  ];

  @override
  Future<String?> readInstalledApkSignatureSha256() async {
    if (apkSignatureProvider != null) {
      return apkSignatureProvider!();
    }
    return Platform.environment['OTA_APK_SIGNATURE_SHA256'];
  }

  @override
  Future<bool> isDeviceRootedOrJailbroken() async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      return false;
    }
    for (final path in _suspiciousPaths) {
      if (File(path).existsSync() || Directory(path).existsSync()) {
        return true;
      }
    }
    return false;
  }
}

/// Vérificateur de Certificate Pinning TLS SHA-256 (Défi 8.3.2).
class OtaCertificatePinner {
  OtaCertificatePinner({
    required Set<String> pinnedSha256Fingerprints,
    this.enforcedHosts = const {},
  }) : _normalizedPins = pinnedSha256Fingerprints
            .map(OtaSecurityPolicy.normalizeSha256)
            .where((s) => s.isNotEmpty)
            .toSet();

  final Set<String> _normalizedPins;

  /// Domaines sur lesquels le pinning est imposé (si vide, s'applique à tous les domaines).
  final Set<String> enforcedHosts;

  /// Calcule l'empreinte SHA-256 hexadécimale (lowercase) des octets DER d'un certificat X.509.
  static String computeDerSha256Hex(List<int> derBytes) =>
      sha256.convert(derBytes).toString().toLowerCase();

  /// Vérifie si les octets DER d'un certificat serveur correspondent à l'une des empreintes épinglées.
  bool verifyCertificateDer(List<int> derBytes, {String? host}) {
    if (_normalizedPins.isEmpty) return true;
    if (host != null &&
        enforcedHosts.isNotEmpty &&
        !enforcedHosts.contains(host.toLowerCase())) {
      return true;
    }
    final actualHash = computeDerSha256Hex(derBytes);
    return _normalizedPins.contains(actualHash);
  }

  /// Vérifie un objet [X509Certificate] Dart (`dart:io`).
  bool verifyX509Certificate(X509Certificate cert, {String? host}) =>
      verifyCertificateDer(cert.der, host: host);
}

/// `HttpOverrides` permettant d'imposer le Certificate Pinning TLS sur les appels HTTPS (Défi 8.3.2).
class OtaPinnedHttpOverrides extends HttpOverrides {
  OtaPinnedHttpOverrides(this.pinner);

  final OtaCertificatePinner pinner;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.badCertificateCallback =
        (X509Certificate cert, String host, int port) =>
            pinner.verifyX509Certificate(cert, host: host);
    return client;
  }
}
