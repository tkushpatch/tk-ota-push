# tk_ota_push

[![pub package](https://img.shields.io/pub/v/tk_ota_push.svg)](https://pub.dev/packages/tk_ota_push)
[![License: MIT](https://img.shields.io/badge/License-MIT-teal.svg)](https://opensource.org/licenses/MIT)
[![Platform](https://img.shields.io/badge/Platform-Android%20%7C%20iOS-blue.svg)](https://pub.dev/packages/tk_ota_push)
[![GitHub](https://img.shields.io/badge/GitHub-tkushpatch-181717?logo=github)](https://github.com/tkushpatch)

**Déployez des correctifs Dart sur vos applications Flutter (Android & iOS) en quelques secondes, sans repasser par la validation App Store ou Google Play.**

`tk_ota_push` (plateforme **TkushPatch**) réunit au même endroit :
1. **Une CLI de déploiement** (`tkushpatch` ou `tk-ota-push`) pour verrouiller vos releases Store et publier vos patchs signés.
2. **Un SDK Flutter optionnel** pour économiser la bande passante (Gatekeeper Remote Config), afficher le Code Support d'un appareil (`#6959347F`), bloquer les APK modifiés et gérer les rollbacks.

> **Serveur par défaut :** La CLI pointe automatiquement vers `https://tkushpatch.app` (ou votre propre instance configurée dans `shorebird.yaml`).

---

## Sommaire

1. [Démarrage rapide en 5 minutes (Votre 1er patch OTA)](#-démarrage-rapide-en-5-minutes)
2. [Intégrer le SDK dans votre app Flutter (selon votre besoin)](#-intégrer-le-sdk-dans-votre-app-flutter)
   - [Cas A : Aucun code Dart (`auto_update: true`)](#cas-a--mode-automatique-sans-écrire-de-code-dart)
   - [Cas B : Afficher le Code Support d'un appareil (`#6959347F`)](#cas-b--afficher-le-code-support-dun-appareil-qa--support)
   - [Cas C : Économiser la data & forcer les mises à jour critiques (`Gatekeeper`)](#cas-c--économiser-la-data-et-forcer-les-mises-à-jour-critiques)
   - [Cas D : Activer le bouclier de sécurité & gérer les rollbacks](#cas-d--activer-le-bouclier-de-sécurité--gérer-les-rollbacks)
   - [Cas E : Mettre à jour un fichier JSON / image sans recompiler (`OtaAssetManager`)](#cas-e--mettre-à-jour-des-fichiers-statiques-sans-patcher-le-code)
3. [Recettes CLI pour la production (exemples concrets)](#-recettes-cli-pour-la-production)
4. [Comment les paramètres sont résolus (Cascade Zero-Config)](#-comment-les-paramètres-sont-résolus)
5. [Référence complète des options CLI](#-référence-complète-des-options-cli)

---

## 🚀 Démarrage rapide en 5 minutes

Suivez ces **4 étapes** dans l'ordre pour envoyer votre premier patch sur un téléphone.

### Étape 1 — Installer la CLI et se connecter

Installez l'outil en ligne de commande une seule fois sur votre machine :

```bash
dart pub global activate tk_ota_push
```

Connectez votre terminal à votre espace (les commandes `tkushpatch` et `tk-ota-push` sont strictement identiques) :

```bash
tkushpatch login
```

* Sans argument, `login` ouvre automatiquement `https://tkushpatch.app/cli/login` dans votre navigateur.
* Vous avez votre propre serveur ? Passez `--web-url https://ota.mon-entreprise.com`.
* Vérifiez votre session à tout moment avec :

```bash
tkushpatch whoami
```

### Étape 2 — Configurer votre projet Flutter

1. Ajoutez la dépendance dans `pubspec.yaml` et déclarez `shorebird.yaml` comme asset :

```yaml
dependencies:
  flutter:
    sdk: flutter
  tk_ota_push: ^2.2.0

flutter:
  assets:
    - shorebird.yaml
```

2. Créez le fichier `shorebird.yaml` à la racine de votre projet Flutter (la console web vous génère ce fichier prêt à copier pour votre app) :

```yaml
tenant_id: sara-money
app_id: com.saramoney.app # Optionnel : auto-détecté depuis build.gradle / project.pbxproj
base_url: https://tkushpatch.app
channel: stable
patch_public_key: <VOTRE_CLE_PUBLIQUE_RSA_FOURNIE_PAR_LA_CONSOLE>
auto_update: true # Mettez false uniquement si vous pilotez les patchs via le Gatekeeper (Cas C)
patch_verification: strict
```

Installez les paquets :

```bash
flutter pub get
```

### Étape 3 — Publier la Release de référence (le jour de l'envoi sur le Store)

Chaque binaire envoyé sur Google Play ou l'App Store doit d'abord être enregistré comme **Release de référence**. Les futurs patchs seront calculés par différence binaire par rapport à cette Release :

```bash
# Android (APK ou AAB)
tkushpatch release -p android
```

> **Important :** Ne lancez `release` qu'au moment où vous publiez une nouvelle version (`version: 1.0.0+1` dans `pubspec.yaml`) sur le Store. Ne modifiez pas le code natif (Java/Kotlin/Swift/permissions) après cette étape, sinon il faudra publier une nouvelle Release sur le Store.

### Étape 4 — Modifier votre code Dart et déployer un Patch

Vous venez de corriger un bug dans un écran Flutter ou une règle de calcul Dart ? Publiez le patch sans toucher au numéro de version de `pubspec.yaml` :

```bash
tkushpatch patch -p android -m "Correction affichage solde client"
```

**Ce qui se passe sur le téléphone du client :**
1. L'utilisateur ouvre son application (vérifiez d'avoir installé l'APK généré à l'étape `release` ou celui du Store).
2. En arrière-plan, l'application télécharge le différentiel binaire signé (~50 à 150 Ko).
3. **Au redémarrage suivant de l'application**, le nouveau code Dart est actif instantanément.

---

## 📱 Intégrer le SDK dans votre app Flutter

Vous n'avez **pas besoin de tout configurer dès le premier jour**. Choisissez uniquement ce qui correspond à votre besoin.

### Cas A : Mode automatique (sans écrire de code Dart)

Si votre `shorebird.yaml` contient `auto_update: true`, le moteur natif vérifie et télécharge les nouveaux patchs tout seul à chaque ouverture de l'application. **Vous n'avez aucune ligne de code Dart à ajouter.**

---

### Cas B : Afficher le Code Support d'un appareil (QA & Support)

Chaque téléphone génère automatiquement un identifiant unique (`client_id`) et un **Code Support court à 8 caractères** (ex: `#6959347F`).

Ce code sert à :
* **Retrouver un utilisateur** dans la Console Web (`/support`) lorsqu'il appelle le support client.
* **Inscrire un téléphone de test** dans la liste blanche QA (`staging`) en 1 clic.

#### Lecture simple en 3 lignes

```dart
import 'package:tk_ota_push/tk_ota_push.dart';

Future<void> afficherIdentiteAppareil() async {
  final identity = await TkOtaPush.instance.readDeviceIdentity();
  debugPrint('Code Support : ${identity?.shortSupportCode}'); // ex: #6959347F
  debugPrint('UUID complet : ${identity?.clientId}');
  debugPrint('Patch actif  : #${identity?.currentPatchNumber ?? 0}');
}
```

#### Widget prêt à copier dans votre page « Paramètres / À propos »

```dart
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tk_ota_push/tk_ota_push.dart';

class OtaSupportDiagnosticTile extends StatelessWidget {
  const OtaSupportDiagnosticTile({super.key});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<OtaDeviceIdentity?>(
      future: TkOtaPush.instance.readDeviceIdentity(),
      builder: (context, snapshot) {
        final identity = snapshot.data;
        final shortCode = identity?.shortSupportCode ?? 'Non initialisé';
        final patchLabel = identity?.currentPatchNumber != null
            ? 'Patch #${identity!.currentPatchNumber}'
            : 'Version Store';

        return ListTile(
          leading: const Icon(Icons.phonelink_setup),
          title: Text('Code Support : $shortCode ($patchLabel)'),
          subtitle: Text(identity?.clientId ?? 'En attente du moteur OTA'),
          trailing: IconButton(
            icon: const Icon(Icons.copy),
            onPressed: identity == null
                ? null
                : () {
                    Clipboard.setData(ClipboardData(text: identity.clientId));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Code ${identity.shortSupportCode} copié')),
                    );
                  },
          ),
        );
      },
    );
  }
}
```

> **Astuce :** Pour basculer manuellement un téléphone QA sur le canal `staging`, appelez `TkOtaPush.instance.enableQaMode()` (et `disableQaMode()` pour revenir en `stable`).

---

### Cas C : Économiser la data et forcer les mises à jour critiques

Pour une application à fort trafic (banque, mobile money, e-commerce), interroger le serveur OTA à chaque ouverture peut générer des millions d'appels réseau inutiles.

En mettant **`auto_update: false`** dans `shorebird.yaml`, le SDK évalue d'abord localement (en **0 ms** et **0 appel réseau**) les 3 conditions depuis votre JSON **Firebase Remote Config** ou votre propre API :
1. `target_release_version` == version installée sur le téléphone (`1.0.0+3`).
2. `patch_available` == `true`.
3. `latest_patch_number` > numéro du patch déjà installé.

#### Exemple concret dans `main.dart`

```dart
import 'package:flutter/material.dart';
import 'package:tk_ota_push/tk_ota_push.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 1. Initialisation du SDK
  final ota = TkOtaPush.init(
    appReleaseVersion: '1.0.0+3',
    // Appelé uniquement si force_update == true dans votre Remote Config
    onCriticalUpdateRequired: (config, triggerImmediateDownload) async {
      debugPrint('Mise à jour urgente requise : ${config.releaseNotes}');
      // Déclenche le téléchargement immédiat (idéalement depuis une modale bloquante UI)
      await triggerImmediateDownload();
    },
  );

  // 2. Récupérez ce JSON depuis Firebase Remote Config ou votre API backend
  final configJson = {
    'target_release_version': '1.0.0+3',
    'patch_available': true,
    'latest_patch_number': 2,
    'force_update': false, // false = silencieux en arrière-plan | true = critique immédiat
    'release_notes': 'Correction du calcul des frais de transfert.',
  };

  // 3. Le Gatekeeper décide en 0 ms s'il faut contacter le serveur OTA
  final outcome = await ota.syncWithRemoteConfig(
    OtaRemoteConfig.fromJson(configJson),
  );

  debugPrint('Mode exécuté : ${outcome.executionMode}');
  debugPrint('Appel réseau : ${outcome.networkCallPerformed}');

  runApp(const MyApp());
}
```

#### Afficher une modale bloquante lors d'une mise à jour critique (`force_update: true`)

```dart
Future<void> showCriticalUpdateDialog(
  BuildContext context,
  OtaRemoteConfig config,
  Future<bool> Function() triggerImmediateDownload,
) {
  return showDialog(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      title: const Text('Mise à jour de sécurité requise'),
      content: Text(config.releaseNotes ?? 'Téléchargement de la mise à jour en cours...'),
      actions: [
        FilledButton(
          onPressed: () async {
            final ok = await triggerImmediateDownload();
            if (ok && ctx.mounted) {
              Navigator.of(ctx).pop();
            }
          },
          child: const Text('Mettre à jour maintenant'),
        ),
      ],
    ),
  );
}
```

---

### Cas D : Activer le bouclier de sécurité & gérer les rollbacks

Si votre application manipule des données sensibles (FinTech / Santé / Entreprise), vous pouvez configurer `OtaSecurityPolicy` et `onRollbackDetected` dans `TkOtaPush.init` :

```dart
final ota = TkOtaPush.init(
  appReleaseVersion: '1.0.0+3',
  requireWifiForSilentUpdate: true, // Ne télécharge les patchs silencieux qu'en Wi-Fi
  minBatteryPercentageForSilentUpdate: 20,
  securityPolicy: const OtaSecurityPolicy(
    // Bloque le téléchargement OTA sur appareils Rootés / Jailbreakés
    blockRootedOrJailbrokenDevices: true,
    // Anti-Repackaging : refuse tout patch si la signature de l'APK a été modifiée
    expectedApkSignaturesSha256: {
      '6b6929c8ff345cf008496328d7bff081a8ccfb89498bf9916ed668be3c3dedcf',
    },
    // Certificate Pinning TLS sur le serveur OTA
    pinnedServerCertSha256Fingerprints: {
      '42d889f8f4b6bf9d3abb767d3b5f215e0009e4d26cb7b958497e8b291e1b96dc',
    },
  ),
  // Appelé au démarrage si un patch défectueux a dû être annulé automatiquement
  onRollbackDetected: (event) async {
    debugPrint('Rollback détecté : #${event.previousPatchNumber} -> #${event.restoredPatchNumber}');
    // Exemple : purger un cache local SQLite / Hive incompatible
  },
  onSecurityViolation: (verdict) async {
    debugPrint('Blocage sécurité OTA : ${verdict.reason}');
  },
);
```

---

### Cas E : Mettre à jour des fichiers statiques sans patcher le code

Les patchs OTA remplacent votre code Dart compilé, mais ne modifient pas les fichiers du dossier `assets/` embarqués dans le binaire d'origine. Pour mettre à jour une traduction JSON, un fichier de configuration ou une bannière à distance avec vérification SHA-256 et cache hors-ligne :

```dart
import 'dart:io';
import 'package:tk_ota_push/tk_ota_push.dart';

Future<File> chargerTraductionAJour(Directory appCacheDir) async {
  final assetManager = OtaAssetManager(cacheDirectory: appCacheDir);

  const descriptor = OtaRemoteAssetDescriptor(
    assetKey: 'assets/i18n/fr.json',
    downloadUrl: 'https://tkushpatch.app/api/v1/assets/fr-v2.json',
    expectedSha256: '99e887f4f4b6bf9d3abb767d3b5f215e0009e4d26cb7b958497e8b291e1b96dc',
  );

  // Si déjà présent en cache avec le bon SHA-256 : 0 appel réseau.
  // Sinon : téléchargement, vérification SHA-256 et mise en cache locale.
  return assetManager.getOrDownloadAsset(descriptor);
}
```

---

## 🛠️ Recettes CLI pour la production

Toutes les commandes ci-dessous peuvent être lancées avec `tkushpatch` ou `tk-ota-push`.

### 1. Publier pour Google Play (`.aab`) ou Apple App Store (`.ipa`)

```bash
# Release Android App Bundle (.aab) pour Google Play
tkushpatch release -p android --artifact aab

# Release iOS (.ipa) pour App Store / TestFlight
tkushpatch release -p ios --artifact ipa --export-method app-store
```

### 2. Travailler avec des Flavors (`dev`, `staging`, `prod`) et des fichiers d'environnement

```bash
# Release iOS Ad-Hoc sur le flavor dev
tkushpatch release -p ios \
  --flavor dev \
  -t lib/main_dev.dart \
  --dart-define-from-file=env/dev.json \
  --artifact ipa \
  --export-method ad-hoc

# Patch Android sur le flavor prod
tkushpatch patch 2.1.0+105 -p android \
  --flavor prod \
  -t lib/main_prod.dart \
  --dart-define-from-file=env/prod.json \
  --artifact aab \
  -m "Correctif sécurité calcul IBAN"
```

*(Tout argument placé après `--` est transmis directement à Flutter, par exemple : `tkushpatch release -p android -- --no-tree-shake-icons`.)*

### 3. Déployer progressivement (Canary Rollout) ou par pays

```bash
# Envoyer le patch uniquement à 20 % des utilisateurs au Sénégal et en Côte d'Ivoire
tkushpatch patch -p android --rollout 20 --countries "SN,CI" -m "Déploiement progressif"

# Déployer à 100 % dans le monde entier
tkushpatch patch -p android --rollout 100 --countries "all" -m "Ouverture mondiale"
```

### 4. Validation à 4 yeux (`--staged` puis `promote`)

```bash
# 1. Le développeur pousse le patch sur staging sans l'activer en production
tkushpatch patch --channel staging --staged -m "Hotfix audit"

# 2. Un responsable approuve et promeut le patch vers la production
tkushpatch promote --patch-id <UUID_DU_PATCH> --to-channel stable
```

### 5. Dé-obfusquer un crash de production (`.symbols`)

L'obfuscation est activée par défaut lors des commandes `release` et `patch`. Pour analyser une stacktrace obfusquée reçue d'un appareil :

```bash
tkushpatch symbols --patch-id <UUID_DU_PATCH> -o patch.symbols
flutter symbolize -i crash.txt -d patch.symbols
```

---

## ⚡ Comment les paramètres sont résolus

Vous n'avez pas besoin de répéter vos options à chaque commande. La CLI applique cet ordre de priorité du plus prioritaire au moins prioritaire :

| Paramètre | 1. Flag CLI | 2. Dart Defines | 3. `shorebird.yaml` | 4. Variable d'Env | 5. Défaut / Auto-détection |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Serveur Web (`login`)** | `--web-url <url>` | — | `web_console_url` ou `base_url` | `OTA_WEB_CONSOLE_URL` / `OTA_SERVER_URL` | `https://tkushpatch.app` |
| **Serveur OTA** | `--server <url>` | — | `base_url` | `OTA_SERVER_URL` / `SHOREBIRD_BASE_URL` | Session CLI ou `https://tkushpatch.app` |
| **Tenant ID** | `--tenant-id <id>` | — | `tenant_id` | `OTA_TENANT_ID` | Session CLI ou `default` |
| **App ID** | `--app-id <id>` | `--dart-define APP_ID=...`<br>`--dart-define-from-file` | `environments.<env>`<br>`flavors.<flavor>`<br>`app_id` | `OTA_APP_ID` / `APP_ID` | **Détection native automatique :** `applicationId` (`build.gradle`/`.kts`) ou `PRODUCT_BUNDLE_IDENTIFIER` (`project.pbxproj`) |
| **Canal** | `-c, --channel <nom>` | — | `channel` | — | `stable` |
| **Version** | Argument positionnel | — | — | — | `version:` dans `pubspec.yaml` |

### Sécurité native intégrée (`NativeIntegrityScanner`)

Avant d'envoyer un patch, la CLI inspecte directement l'archive compilée (`classes*.dex`, `AndroidManifest.xml`, `lib/<arch>/*.so` hors `libapp.so`, et `Info.plist` sur iOS) :
* Les mises à jour purement Dart passent **sans nécessiter `--force`** (même si vous avez mis à jour un package purement Dart dans `pubspec.lock`).
* Si du code natif (Java/Kotlin/Swift/C++) ou des permissions ont changé, la CLI bloque la publication du patch pour éviter tout crash chez vos utilisateurs et vous demande de faire une nouvelle Release Store.
* **Transfert résilient & barres de progression (`>= 2.1.0`) :** chaque étape (`prepare`, build Android/iOS, `gen_snapshot`/`aot_tools`, upload) affiche sa progression en `%` et sa durée. Les artefacts sont compressés en `gzip` et envoyés automatiquement par **morceaux résumables de 4 MiB** (vérification `SHA-256`, 3 tentatives automatiques par morceau, finalisation asynchrone `202 Accepted`) pour résister aux connexions lentes sans jamais déclencher de timeout `HTTP 524` — avec repli transparent vers l'upload multipart classique si le serveur est antérieur.
* **Cache iOS propre (zéro pollution Git) :** le cache de référence iOS est stocké dans `.dart_tool/tk_ota_push/ios_release_cache/<version>` (ignoré par défaut par Git, avec `.gitignore` interne `*` et lecture transparente de l'ancien dossier `.ota_ios_release_cache`).
* **Détection iOS multi-flavors :** résolution automatique du `PRODUCT_BUNDLE_IDENTIFIER` par bloc `XCBuildConfiguration` dans `ios/Runner.xcodeproj/project.pbxproj`.
* **Force Update au Splash (100 % personnalisable) :** utilisez `OtaForceUpdateController` (`GET /api/v1/patches/policy` + garde-fou anti-bootloop) pour afficher **vos propres écrans et messages** (splash de vérification, téléchargement critique, redémarrage automatique Android via `onAndroidRestart`, écran de demande de fermeture iOS conforme App Store 2.5.1) :

```dart
final controller = OtaForceUpdateController(
  baseUrl: 'https://console.tkushpatch.app',
  appId: 'com.monentreprise.app',
  releaseVersion: '4.0.0+90',
  storageDir: await getApplicationSupportDirectory(), // persistance anti-bootloop
  onAndroidRestart: () async => Restart.restartApp(),  // auto-restart Android uniquement
);
await controller.start();
// Écoutez controller.stream (OtaSplashPhase: checking, downloading, restartRequired, error, ready)
// pour afficher VOTRE propre UI & vos propres messages à chaque étape.
```

---

## 📜 Référence complète des options CLI

| Commande | Option / Flag | Description |
| :--- | :--- | :--- |
| `login` | `--web-url <url>` | URL du portail Web (défaut : `shorebird.yaml` ou `https://tkushpatch.app`). |
| `login` | `--project <dir>` | Chemin du projet Flutter (défaut : `.`). |
| `release` / `patch` | `-p, --platform <android\|ios\|all>` | Plateforme ciblée (`all` par défaut). |
| `release` / `patch` | `-a, --arch <aarch64\|arm\|all>` | Architecture ciblée (`all` par défaut). |
| `release` / `patch` | `-e, --env <nom>` | Environnement applicatif cible (`dev`, `staging`, `prod`, `uat`). |
| `release` / `patch` | `--flavor <nom>` | Flavor Gradle / Xcode Scheme. |
| `release` / `patch` | `-t, --target <path>` | Point d'entrée Dart alternatif (ex: `lib/main_prod.dart`). |
| `release` / `patch` | `--dart-define <CLE=VAL>` | Variable Dart passée à la compilation (répétable). |
| `release` / `patch` | `--dart-define-from-file <path>` | Fichier `.json` ou `.env` de variables Dart (répétable). |
| `release` / `patch` | `--artifact <apk\|aab\|ipa\|ios>` | Type d'artefact généré (`apk` par défaut). |
| `release` / `patch` | `--export-method <methode>` | Méthode IPA iOS (`ad-hoc`, `app-store`, `enterprise`, `development`). |
| `release` / `patch` | `--export-options-plist <path>` | Chemin vers un `ExportOptions.plist` personnalisé. |
| `release` / `patch` | `--build-name <version>` | Surcharge dynamique du nom de version (`x.y.z`). |
| `release` / `patch` | `--build-number <num>` | Surcharge dynamique du numéro de build (`+b`). |
| `release` / `patch` | `--server <url>` | URL du serveur OTA. |
| `release` / `patch` | `--tenant-id <id>` | Identifiant du Tenant. |
| `release` / `patch` | `-c, --channel <nom>` | Canal cible (`stable`, `staging`, `beta`). |
| `release` / `patch` | `--app-id <id>` | Identifiant d'application explicite. |
| `release` / `patch` | `--project <dir>` | Dossier du projet Flutter (défaut : `.`). |
| `release` / `patch` | `--split-debug-info=<dir>` | Dossier des fichiers `.symbols`. |
| `release` / `patch` | `--obfuscate` / `--no-obfuscate` | Active ou désactive l'obfuscation Dart (activé par défaut). |
| `patch` | `--countries <codes>` | Codes pays ISO-2 séparés par des virgules (ex: `"CI,SN,CM"`) ou `"all"`. |
| `patch` | `--rollout <0-100>` | Pourcentage de déploiement Canary (défaut : `100`). |
| `patch` | `--staged` | Laisse le patch en attente de validation (`STAGED`) sans l'activer. |
| `patch` | `-f, --force` | Force la publication même en cas d'écart détecté. |
| `patch` | `-m, --message <texte>` | Description / changelog du patch. |
| `promote` | `--patch-id <uuid>` | UUID du patch source à promouvoir (obligatoire). |
| `promote` | `--to-channel <nom>` | Canal de destination (défaut : `stable`). |
| `symbols` | `--patch-id <uuid>` | UUID du patch dont on télécharge les symboles (obligatoire). |
| `symbols` | `-o, --output <path>` | Chemin du fichier `.symbols` de sortie. |
| Toutes | `--json` | Sortie brute JSON pour pipelines CI/CD. |

---

## 📄 Licence

Distribué sous licence MIT. Voir [LICENSE](./LICENSE).
