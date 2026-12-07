import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

/// Exception levée lorsque l'empreinte SHA-256 d'un asset téléchargé ne correspond pas à l'empreinte attendue.
class OtaAssetIntegrityException implements Exception {
  OtaAssetIntegrityException({
    required this.assetKey,
    required this.expectedSha256,
    required this.actualSha256,
  });

  final String assetKey;
  final String expectedSha256;
  final String actualSha256;

  @override
  String toString() =>
      'OtaAssetIntegrityException: Intégrité SHA-256 invalide pour l\'asset "$assetKey" '
      '(attendu: $expectedSha256, reçu: $actualSha256)';
}

/// Descripteur d'un asset statique distribué par OTA (image, traduction JSON, icône SVG, police — Défi 10.2).
class OtaRemoteAssetDescriptor {
  const OtaRemoteAssetDescriptor({
    required this.assetKey,
    required this.downloadUrl,
    required this.expectedSha256,
  });

  /// Clé logique de l'asset (ex: `assets/images/promo_tabaski.png` ou `assets/i18n/fr_CM.json`).
  final String assetKey;

  /// URL de téléchargement sur le serveur On-Premise.
  final String downloadUrl;

  /// Condensat SHA-256 hexadécimal (lowercase) attendu pour garantir l'authenticité du fichier.
  final String expectedSha256;
}

/// Gestionnaire d'Assets OTA pour le SDK Mobile `tk_ota_push` (Défi 10.2).
///
/// Comme le moteur C++/Rust de Shorebird patche `libapp.so` mais ne modifie pas le dossier
/// `flutter_assets/` de l'APK/IPA d'origine, [OtaAssetManager] permet à l'application mobile de :
/// 1. Télécharger à la demande les nouveaux fichiers d'assets (images, JSON, polices) depuis le serveur On-Premise.
/// 2. Vérifier cryptographiquement que leur empreinte `SHA-256` correspond exactement à `expectedSha256`.
/// 3. Les mettre en cache localement sur le téléphone pour un chargement hors-ligne en 0 ms aux ouvertures suivantes.
class OtaAssetManager {
  OtaAssetManager({
    required this.cacheDirectory,
    http.Client? httpClient,
  }) : _httpClient = httpClient ?? http.Client();

  final Directory cacheDirectory;
  final http.Client _httpClient;

  /// Résout le chemin local en cache pour un [descriptor].
  File cachedFileFor(OtaRemoteAssetDescriptor descriptor) {
    final safeKey = descriptor.assetKey.replaceAll(RegExp(r'[^a-zA-Z0-9._/-]'), '_');
    final cleanHash = descriptor.expectedSha256.trim().toLowerCase();
    return File(p.join(cacheDirectory.path, cleanHash, safeKey));
  }

  /// Retourne le fichier local vérifié par SHA-256 :
  /// - S'il est déjà présent dans le cache local avec le bon SHA-256 -> **0 appel réseau**.
  /// - Sinon, le télécharge depuis [descriptor.downloadUrl], vérifie son SHA-256 et l'enregistre en cache.
  Future<File> getOrDownloadAsset(
    OtaRemoteAssetDescriptor descriptor, {
    Map<String, String>? headers,
  }) async {
    final expected = descriptor.expectedSha256.trim().toLowerCase();
    final targetFile = cachedFileFor(descriptor);

    if (targetFile.existsSync()) {
      final cachedSha =
          sha256.convert(targetFile.readAsBytesSync()).toString().toLowerCase();
      if (cachedSha == expected) {
        return targetFile;
      }
      targetFile.deleteSync();
    }

    final response = await _httpClient.get(
      Uri.parse(descriptor.downloadUrl),
      headers: headers,
    );
    if (response.statusCode != 200) {
      throw HttpException(
        'Échec du téléchargement de l\'asset OTA "${descriptor.assetKey}" (HTTP ${response.statusCode})',
        uri: Uri.parse(descriptor.downloadUrl),
      );
    }

    final actualSha =
        sha256.convert(response.bodyBytes).toString().toLowerCase();
    if (actualSha != expected) {
      throw OtaAssetIntegrityException(
        assetKey: descriptor.assetKey,
        expectedSha256: expected,
        actualSha256: actualSha,
      );
    }

    targetFile.parent.createSync(recursive: true);
    targetFile.writeAsBytesSync(response.bodyBytes);
    return targetFile;
  }
}
