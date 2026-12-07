/// Configuration distante (Remote Config) pilotant le Gatekeeper en 3 étapes
/// et la politique d'installation OTA (Défi 6.2).
class OtaRemoteConfig {
  const OtaRemoteConfig({
    required this.targetReleaseVersion,
    required this.patchAvailable,
    required this.latestPatchNumber,
    this.forceUpdate = false,
    this.releaseNotes,
  });

  /// Condition 1 : Version cible de l'application (ex: `1.0.0+3`).
  final String targetReleaseVersion;

  /// Condition 2 : Indique si un patch a été validé et ouvert pour cette version.
  final bool patchAvailable;

  /// Condition 3 : Dernier numéro de patch publié pour cette version.
  final int latestPatchNumber;

  /// Politique d'installation :
  /// - `false` : Mise à jour silencieuse en arrière-plan (appliquée au prochain Cold Start).
  /// - `true`  : Mise à jour critique forcée (modale bloquante + téléchargement immédiat).
  final bool forceUpdate;

  /// Message optionnel affiché dans la modale en cas de mise à jour critique.
  final String? releaseNotes;

  factory OtaRemoteConfig.fromJson(Map<String, dynamic> json) {
    return OtaRemoteConfig(
      targetReleaseVersion:
          (json['target_release_version'] ?? json['targetReleaseVersion'] ?? '')
              .toString()
              .trim(),
      patchAvailable:
          (json['patch_available'] ?? json['patchAvailable']) == true,
      latestPatchNumber: _parseInt(
          json['latest_patch_number'] ?? json['latestPatchNumber'], 0),
      forceUpdate: (json['force_update'] ??
              json['forceUpdate'] ??
              json['force_critical_update']) ==
          true,
      releaseNotes:
          (json['release_notes'] ?? json['releaseNotes'])?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'target_release_version': targetReleaseVersion,
        'patch_available': patchAvailable,
        'latest_patch_number': latestPatchNumber,
        'force_update': forceUpdate,
        if (releaseNotes != null) 'release_notes': releaseNotes,
      };

  static int _parseInt(Object? value, int fallback) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? fallback;
    return fallback;
  }
}

/// Verdict du système de filtrage en 3 étapes (`RemoteConfigGatekeeper`).
enum GatekeeperVerdict {
  /// Les 3 conditions sont réunies : autorise l'appel vers `/api/v1/patches/check`.
  allowed,

  /// Condition 1 non remplie : `appReleaseVersion != targetReleaseVersion` (0 appel réseau).
  skippedVersionMismatch,

  /// Condition 2 non remplie : `patchAvailable == false` (0 appel réseau).
  skippedNoPatchAvailable,

  /// Condition 3 non remplie : `currentPatchNumber >= latestPatchNumber` (0 appel réseau).
  skippedAlreadyUpToDate,

  /// Le Gatekeeper a été explicitement désactivé à l'initialisation par l'intégrateur.
  bypassedGatekeeperDisabled,
}

/// Résultat détaillé de l'évaluation du Gatekeeper.
class GatekeeperEvaluation {
  const GatekeeperEvaluation({
    required this.verdict,
    required this.shouldCallOtaServer,
    required this.installedReleaseVersion,
    required this.targetReleaseVersion,
    required this.currentPatchNumber,
    required this.latestPatchNumber,
    required this.reason,
  });

  final GatekeeperVerdict verdict;
  final bool shouldCallOtaServer;
  final String installedReleaseVersion;
  final String targetReleaseVersion;
  final int currentPatchNumber;
  final int latestPatchNumber;
  final String reason;
}
