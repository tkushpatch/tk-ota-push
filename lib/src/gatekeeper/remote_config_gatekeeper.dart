import '../models/ota_remote_config.dart';

/// Système de filtrage en 3 étapes ("Remote Config Gatekeeper" - Défi 6.2).
///
/// Garantit **0 appel inutile au serveur OTA** au lancement de l'application
/// tant que les 3 conditions cumulatives ne sont pas réunies :
/// 1. `installedReleaseVersion == remoteConfig.targetReleaseVersion`
/// 2. `remoteConfig.patchAvailable == true`
/// 3. `currentPatchNumber < remoteConfig.latestPatchNumber`
class RemoteConfigGatekeeper {
  const RemoteConfigGatekeeper();

  GatekeeperEvaluation evaluate({
    required String installedReleaseVersion,
    required int? currentPatchNumber,
    required OtaRemoteConfig remoteConfig,
  }) {
    final installed = installedReleaseVersion.trim();
    final target = remoteConfig.targetReleaseVersion.trim();
    final currentPatch = currentPatchNumber ?? 0;
    final latestPatch = remoteConfig.latestPatchNumber;

    // Condition 1 — Version Cible (target_release_version)
    if (installed.isEmpty || target.isEmpty || installed != target) {
      return GatekeeperEvaluation(
        verdict: GatekeeperVerdict.skippedVersionMismatch,
        shouldCallOtaServer: false,
        installedReleaseVersion: installed,
        targetReleaseVersion: target,
        currentPatchNumber: currentPatch,
        latestPatchNumber: latestPatch,
        reason:
            'Condition 1 non remplie : version installée ($installed) != version ciblée ($target) -> 0 appel réseau.',
      );
    }

    // Condition 2 — Disponibilité Validée (patch_available: true/false)
    if (!remoteConfig.patchAvailable) {
      return GatekeeperEvaluation(
        verdict: GatekeeperVerdict.skippedNoPatchAvailable,
        shouldCallOtaServer: false,
        installedReleaseVersion: installed,
        targetReleaseVersion: target,
        currentPatchNumber: currentPatch,
        latestPatchNumber: latestPatch,
        reason:
            'Condition 2 non remplie : patch_available == false pour $installed -> 0 appel réseau.',
      );
    }

    // Condition 3 — Comparaison du Numéro de Patch (current_patch_number < latest_patch_number)
    if (currentPatch >= latestPatch) {
      return GatekeeperEvaluation(
        verdict: GatekeeperVerdict.skippedAlreadyUpToDate,
        shouldCallOtaServer: false,
        installedReleaseVersion: installed,
        targetReleaseVersion: target,
        currentPatchNumber: currentPatch,
        latestPatchNumber: latestPatch,
        reason:
            'Condition 3 non remplie : patch local (#$currentPatch) >= dernier patch (#$latestPatch) -> 0 appel réseau.',
      );
    }

    return GatekeeperEvaluation(
      verdict: GatekeeperVerdict.allowed,
      shouldCallOtaServer: true,
      installedReleaseVersion: installed,
      targetReleaseVersion: target,
      currentPatchNumber: currentPatch,
      latestPatchNumber: latestPatch,
      reason:
          'Les 3 conditions sont réunies ($installed, patch #$currentPatch -> #$latestPatch) -> Appel serveur OTA autorisé.',
    );
  }
}
