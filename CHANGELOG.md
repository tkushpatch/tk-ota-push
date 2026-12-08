## 2.3.1

* **Compatibilité borne basse `archive >=3.4.0 <5.0.0` (score `pub.dev` 160/160) :**
  * Gestion null-safe de `ZipEncoder().encode(archive)` compatible à la fois avec `archive 3.4.0` (`List<int>?`) et `archive 4.x` (`List<int>`) sans aucun warning sous `dart pub downgrade` ni `dart pub upgrade`.

## 2.3.0

* **Patching iOS Multi-PC (synchronisation automatique du bundle de liaison iOS via S3) :**
  * Lors de `tkushpatch release -p ios`, la CLI archive automatiquement un ZIP minimal et immuable (`App`, `diff_base`, `release_version.txt`, `supplement/*`, `shorebird.yaml` — sans `Runner.app`) via upload résumable par morceaux (`IOS_LINK_BUNDLE`) sur votre serveur TkushPatch.
  * Lors de `tkushpatch patch -p ios` sur n'importe quel autre Mac de l'équipe, si le cache local `.dart_tool/tk_ota_push/ios_release_cache/<version>/` est absent, la CLI télécharge automatiquement le bundle depuis le serveur, vérifie son empreinte `SHA-256` (fail-closed) et l'extrait de façon sécurisée (anti Zip-Slip, anti ZIP-bomb, liste blanche stricte).
* **Garde-fou post-compilation `app_id` embarqué (Android `.aab`/`.apk` & iOS `Runner.app`) :**
  * Vérification systématique après `flutter build` que l'`app_id` réellement embarqué dans le `shorebird.yaml` du binaire compilé correspond exactement à l'`app_id` cible envoyé au serveur, bloquant l'upload en cas d'écart.

## 2.2.1

* **Correctif détection de version native Android (`--artifact aab` & multi-flavors) :**
  * Lors d'un build Android App Bundle (`--artifact aab`), `NativeVersionDetector.detectVersionFromAndroidBuild()` ignore désormais les fichiers `output-metadata.json` (qui appartiennent uniquement aux anciens builds APK) et lit directement la version réelle depuis `merged_manifests` / `packaged_manifests` / `merged_manifest` (`AndroidManifest.xml`).
  * Exclusion stricte des artefacts `debug` et interdiction de retomber sur un autre flavor dans `_pickBestBuildFile()`, empêchant qu'un ancien build debug d'un autre flavor ne remplace la version du flavor compilé.
  * Nettoyage de `build/app/outputs/flutter-apk` en plus de `build/app/outputs/apk` lors des builds APK.

## 2.2.0

* **Force Update au Splash 100 % personnalisable (`OtaForceUpdateController`) :**
  * Contrôleur headless (`OtaSplashPhase`: `checking`, `downloading`, `restartRequired`, `error`, `ready`) permettant à l'intégrateur de designer librement ses propres écrans et messages (y compris l'écran de demande de fermeture iOS conforme App Store 2.5.1 et le redémarrage automatique Android via `onAndroidRestart`).
  * Consultation rapide de `GET /api/v1/patches/policy` (timeout configurable 3s, fail-open hors-ligne), support multi-canaux (`UpdateTrack`), verrou anti-ré-entrance, fail-open sur builds debug sans moteur Shorebird, et **garde-fou anti-bootloop persistant** (incrémenté uniquement après téléchargement réussi).
* **Synchronisation automatique de `app_id:` multi-flavors (`shorebird.yaml`) :**
  * `ensureShorebirdYamlAppId()` met automatiquement à jour la ligne racine `app_id:` dans `shorebird.yaml` avant chaque build selon le flavor/plateforme actif (tout en conservant intact le bloc `flavors:`), garantissant que le moteur natif embarqué pointe toujours sur la bonne app dans la console.

## 2.1.0

* **Upload par morceaux résumable (4 MiB) + compression `gzip` + finalisation asynchrone (`202 Accepted`) :**
  * Compression `gzip` à la volée du binaire principal (`out.vmcode`, `libapp.so`, `diff_base`) et du fichier `.symbols`.
  * Découpage automatique des uploads de Releases et Patchs (iOS et Android) en morceaux de 4 MiB avec vérification d'intégrité `SHA-256`, 3 tentatives automatiques par morceau en cas d'erreur réseau/5xx, et finalisation asynchrone sur le serveur (`POST /uploads/{id}/complete` + polling `GET /uploads/{id}/status`).
  * Élimine définitivement les timeouts `HTTP 524` (limite Cloudflare 100s) sur les connexions montantes lentes tout en conservant 100 % du trafic protégé derrière Cloudflare.
  * Repli automatique transparent vers l'upload multipart classique si le serveur renvoie `404` sur `/api/admin/v1/uploads/init`.
* **Détection native automatique de la version compilée (iOS & Android) :**
  * Lecture automatique de la version réelle embarquée dans `Runner.app/Info.plist` (`CFBundleShortVersionString` + `CFBundleVersion`) et `ios/Runner.xcodeproj/project.pbxproj` (iOS), ainsi que `output-metadata.json`, `AndroidManifest.xml` fusionné et `build.gradle(.kts)` (Android, avec support multi-flavors et `--build-name`/`--build-number`).
  * Élimine définitivement tout décalage entre `pubspec.yaml` et la version réelle compilée par Xcode/Gradle (sans obligation de passer la version en argument).

## 2.0.8

* **Streaming TCP réel & compression `.symbols` (anti-reset / anti-524) :**
  * Utilisation directe de `dart:io` `HttpClient.addStream` avec backpressure TCP réel dans `OtaApiClient` (remplace `StreamedRequest` qui saturait le buffer et provoquait `Connection reset by peer` ainsi qu'une barre à `100%` instantanée sans débit réel).
  * Compression `gzip` à la volée du fichier `.symbols` avant l'upload (~70–80 % de taille en moins sur iOS/Android).

## 2.0.7

* **Barres de progression en `%` & chronométrage sur toutes les étapes :**
  * Affichage structuré `[k/N]` avec barre de progression globale et durée sur chaque étape (`prepare`, build Android/iOS, extraction `dump_blobs` / `gen_snapshot` / `aot_tools link`, verrouillage/publication).
  * Barre de progression en temps réel (`%`, Mo transférés, débit `KB/s`/`MB/s`) lors du téléchargement d'`aot-tools.dill` et de l'upload multipart (`registerRelease` / `submitPatch`), suivie d'un spinner animé pendant le calcul serveur (`BIDIFF10 + Vault + S3`).
  * Mode `--json` préservé strictement silencieux pour les scripts CI/CD.
* **Cache iOS propre (zéro pollution Git) :**
  * Déplacement du cache de référence iOS de `.ota_ios_release_cache/<version>` vers `.dart_tool/tk_ota_push/ios_release_cache/<version>` (avec `.gitignore` `*` automatique) et repli transparent en lecture sur l'ancien dossier pour les releases existantes.
* **Détection iOS multi-flavors (`_detectIosBundleId`) :**
  * Lecture des blocs `XCBuildConfiguration` dans `ios/Runner.xcodeproj/project.pbxproj` pour associer chaque configuration (`Release-<flavor>`, `Profile-<flavor>`, `Debug-<flavor>`, `<flavor>`) à son `PRODUCT_BUNDLE_IDENTIFIER` réel même lorsque le nom du flavor n'apparaît pas dans le Bundle ID, tout en ignorant les targets de tests (`TEST_HOST` / `BUNDLE_LOADER`).
* **Synchronisation `cli_version` & expiration session CLI :**
  * Introduction de `kTkOtaPushVersion` (`lib/src/version.dart`) synchronisée avec `pubspec.yaml` (vérifiée par test unitaire) et transmise dans `tkushpatch login` avec le timestamp exact d'expiration (`expires_at`).

## 2.0.5

* **Site Officiel & Documentation `tkushpatch.app` :**
  * Mise à jour des liens `homepage` (`https://tkushpatch.app`) et `documentation` (`https://docs.tkushpatch.app`) dans `pubspec.yaml` pour relier la fiche `pub.dev` au portail officiel et à la Console Web (`https://console.tkushpatch.app`).

## 2.0.4

* **Domaine Officiel `tkushpatch.app` :**
  * Migration du serveur OTA et de la Console Web par défaut de `https://tks-cloud.duckdns.org` vers le domaine officiel `https://tkushpatch.app` (et `https://docs.tkushpatch.app` pour la documentation).

## 2.0.3

* **Onboarding Post-Login & Harmonisation Visuelle TkushPatch :**
  * Redirection automatique après validation du terminal (`tkushpatch login`) vers `/catalog?onboarding=1` afin d'ouvrir l'assistant interactif de configuration en 4 étapes (`app_id` / `base_url`, téléchargement de `shorebird.yaml`, configuration `pubspec.yaml`, commandes `release` & `patch`).
  * Harmonisation de la page HTML locale de callback (`127.0.0.1/callback`) avec la charte sombre TkushPatch (`#070B13`, `#0B0F19`, `#0B443A`, `#38BFA8`).

## 2.0.2

* **Correction `login` & `refresh` derrière le Reverse Proxy de Production (`404 /api/cli/token/exchange`) :**
  * `AuthManager` interroge désormais en priorité `/api/admin/v1/auth/cli/exchange` (et `/api/admin/v1/auth/cli/refresh`) exposé par le backend en production, avec repli automatique en cas de `404` sur `/api/cli/token/exchange` (mode BFF Next.js local) et `/api/auth/cli/exchange`.
  * Résolution automatique des chemins relatifs `token_refresh_url` et transmission du champ `username` requis lors du renouvellement de jeton.
  * Ajout côté `ota-server` (`OtaAuthController`) des alias `/api/cli/token/exchange` et `/api/cli/token/refresh` pour rétrocompatibilité avec les anciennes versions de la CLI.

## 2.0.1

* **Serveur Déployé par Défaut sur la CLI (`login`, `release`, `patch`, `promote`, `symbols`) :**
  * Sans configuration explicite (`--web-url`, `--server` ou `shorebird.yaml`), la CLI utilise désormais par défaut l'URL du serveur déployé `https://tks-cloud.duckdns.org` (au lieu de `localhost`), tout en conservant la priorité de `web_console_url` / `base_url` dans `shorebird.yaml` et des variables d'environnement.
* **Refonte Complète de la Documentation (`README.md`) :**
  * Réorganisation progressive orientée démarrage rapide (5 minutes), exemples concrets par cas d'usage (`auto_update: true`, Code Support `#6959347F`, Gatekeeper Remote Config, Sécurité & Rollback, `OtaAssetManager`), recettes CLI copier-collables et correction des signatures d'exemples Dart (`OtaSecurityPolicy`, `OtaRollbackEvent.restoredPatchNumber`, `OtaAssetManager.getOrDownloadAsset`).
* **Élargissement des Contraintes de Dépendances (Zéro Conflit Flutter) :**
  * Élargissement des bornes de dépendances dans `pubspec.yaml` (`archive: >=3.4.0 <5.0.0`, `args: ">=2.4.0 <3.0.0"`, `http: ">=1.1.0 <2.0.0"`, `path: ">=1.8.0 <2.0.0"`, `yaml: ">=3.1.0 <4.0.0"`, `crypto: ">=3.0.0 <4.0.0"`) tout en conservant `sdk: ">=3.5.4 <4.0.0"`.
  * Élimination des conflits de résolution `pub get` avec les packages populaires utilisant `archive ^3.x` / `<4.1.0` (`pdf`, `lottie`, `flutter_launcher_icons`, `image`, etc.) sans nécessiter de `dependency_overrides`.
  * Compatibilité vérifiée sur les bornes basses (`dart pub downgrade`) et hautes.
* **Non-Régression & CI :**
  * Mise à jour de `example/pubspec.yaml` combinant `tk_ota_push` avec `pdf: ^3.2.0`, `lottie`, `firebase_remote_config` et `flutter_launcher_icons` sans `dependency_overrides`.
  * Ajout du workflow GitHub Actions `.github/workflows/ci.yml` validant les bornes basses/hautes et la résolution Flutter.

## 2.0.0

* **TkushPatch v2 - Plateforme Souveraine de Code Push OTA & Flotte Mobile :**
  * **Rebranding Officiel TkushPatch** : Double exécutable CLI (`tkushpatch` et `tk-ota-push`) et portail de documentation en ligne officiel (`https://docs.tks-cloud.duckdns.org`).
  * **Auto-découverte de Flotte & Support Client N3** :
    * Méthodes `readClientId()`, `readShortSupportCode()` et `readDeviceIdentity()` pour une identification instantanée sans dépendance externe.
    * Génération déterministe du **Code Court Support N3** à 8 caractères (`#8CAR`, ex: `#6959347F`), directement interrogeable dans la Console Web.
    * Enrôlement 1-clic en liste blanche QA Canary et acquittement intelligent d'alerte Rollback.
  * **Support Multi-ABI Complet & Multi-Plateforme** :
    * Prise en charge native d'Android (`aarch64`, `arm`, `x86_64`) et d'iOS (`aarch64`).
    * Gestion unifiée sous le concept de *Release Logique* avec négociation automatique lors du contrôle de patch.
  * **Garde-fous de Sécurité & Intégrité** :
    * Double validation **Maker-Checker** (règle des 4-yeux) pour les environnements de production d'entreprise.
    * `NativeIntegrityScanner` binaire sur DEX/Manifest/Frameworks évitant tout déploiement accidentel incompatible.
    * Rollback automatique d'urgence (Kill-Switch) avec repli transparent sur la version socle saine.

## 1.1.0

* **Identification d'Appareil & Support N3 (`readClientId`, `readShortSupportCode`, `readDeviceIdentity`) :**
  * Lecture directe et sans dépendance externe de l'UUID unique du téléphone (`client_id`) persisté par le moteur Rust dans `shorebird_updater/state.json`.
  * Génération automatique du **Code Court Support N3** à 8 caractères (ex: `#6959347F`), directement interrogeable dans la Console Web (`/support`) pour le diagnostic individuel ou l'enrôlement Canary QA.
  * Ajout du modèle `OtaDeviceIdentity` regroupant `clientId`, `shortSupportCode`, `releaseVersion`, `track` et `currentPatchNumber`.
  * Documentation complète dans `README.md` avec widget Flutter prêt à l'emploi (`OtaSupportDiagnosticTile`).

## 1.0.0

* **Version Majeure de Production (Production Readiness Milestone) :**
  * Validation de bout en bout sur matériels physiques réels (Android Xiaomi Redmi & Apple iPhone 12 Pro sous iOS 18).
  * Zéro erreur de hash (`Update rejected: hash mismatch`), cycle complet de publication et installation vérifié en direct avec télémétrie PostgreSQL à 100% de succès.
* **Support Enterprise Complet des Artefacts Modernes Stores (AAB & IPA) :**
  * **Android App Bundle (`.aab`)** : Extraction déterministe directe des binaires strippés `libapp.so` depuis `base/lib/<arch>/` de l'AAB compilé. Prêt pour soumission sur Google Play Console et installable en local via `bundletool`.
  * **iOS App Store Package (`.ipa`) & Archive Xcode** : Résolution prioritaire et déterministe de `Runner.app` dans `build/ios/archive/Runner.xcarchive`, éliminant toute collision avec les anciens builds `iphoneos`.
  * **Purge Pré-Compilation Automatique** : Nettoyage systématique des répertoires cibles (`build/ios/archive`, `build/ios/ipa`, `build/ios/iphoneos`, `build/app/outputs`) avant chaque build pour garantir l'immutabilité et la propreté de chaque version.
* **Toolchain de Liaison iOS Shorebird (DWARF & Obfuscation) :**
  * Transmission stricte et automatique des arguments de débogage fractionnés (`--dwarf-stack-traces`, `--resolve-dwarf-paths`, `--save-debugging-info`, `--strip`) à `genSnapshotIos` et à `aot_tools link` (via `'--'`).
  * Élimination des conflits de flags `dwarf_stack_traces vs no-dwarf_stack_traces` lors de l'assemblage du patch.
* **Détection Déterministe d'Intégrité Native (`NativeIntegrityScanner`) :**
  * Remplacement des vérifications fragiles basées sur `pubspec.lock` par l'inspection binaire directe du bytecode ART Android (`classes*.dex`), du manifeste binaire (`AndroidManifest.xml`), des bibliothèques C++ et de l'`Info.plist` iOS.
* **Documentation Officielle :**
  * Ajout du guide complet : `GUIDE_PUBLICATION_IOS_APP_STORE_ET_CYCLE_VIE_OTA.md` (conformité Apple Guideline 3.3.2, export-method, CI/CD et gestion du cycle de vie des patchs).
  * Mise à jour de l'architecture de détection native avec la section sur la résolution d'archive iOS.

## 0.5.1

* **Extraction Déterministe Directe depuis l'Archive APK / AAB (Fix Critique `hash mismatch`) :**
  * Extraction directe du binaire `libapp.so` depuis le package scellé final (`app-release.apk` ou `.aab`) via `ZipDecoder` (`archive/archive.dart`).
  * Élimination définitive de l'erreur `Update rejected: hash mismatch` causée par les fichiers intermédiaires non-strippés de Gradle (`build/app/generated/jniLibs/...`).
  * Repli prioritaire strict sur `stripped_native_libs` en cas d'archives multi-fichiers, garantissant que le SHA-256 scellé sur le serveur OTA correspond au bit près à l'empreinte exécutée sur le processeur physique du smartphone.
* **Résolution Dynamique d'Adresses IP Réseau Serveur (Wi-Fi Local) :**
  * Réécriture automatique à la volée des URLs pré-signées de patchs par le serveur OTA (`ShorebirdUpdaterController`) en fonction de l'adresse réseau entrante (`Host` / `X-Forwarded-Host`), éliminant tout blocage de téléchargement sur réseau local ou Wi-Fi d'entreprise.
* **Robustesse Exécutable & Scripts Wrapper CLI :**
  * Élimination des erreurs de syntaxe shell sur les répertoires contenant des espaces.
  * Invalidation systématique des anciens caches de compilation Dart (`.snapshot`) au profit d'une exécution directe et instantanée des dernières sources du CLI.

## 0.5.0

* **Détection Déterministe d'Intégrité Native (`classes.dex` & `AndroidManifest.xml` - Défi 10.3 / Défi 9) :**
  * Élimination complète des faux-positifs liés à `pubspec.lock` (qui bloquaient les patchs sur de simples montées de versions mineures de dépendances Dart pures).
  * Introduction du `NativeIntegrityScanner` : inspection binaire directe des artefacts compilés (APK, AAB et répertoires d'application iOS `.app`).
  * Calcul SHA-256 déterministe et trié du bytecode ART Android (`classes*.dex`), du manifeste binaire (`AndroidManifest.xml`) et des librairies partagées C/C++ (`lib/<arch>/*.so`), avec exclusion stricte de `libapp.so` (snapshot Dart patchable).
  * Support d'inspection iOS équivalent : vérification de `Info.plist`, du binaire d'exécution natif et des frameworks embarqués (hors `App.framework`).
  * Expérience développeur fluide : publication immédiate des patchs 100% Dart sans nécessiter le drapeau `--force` (parité parfaite avec le comportement officiel de Shorebird).
  * Arrêt d'urgence de sécurité si du bytecode natif Java/Kotlin ou des permissions système ont été modifiés, imposant une nouvelle Release Store pour éviter tout crash en production.
* **Intégration du Protocole de Sécurité Control Plane :**
  * Transmission du paramètre `native_code_hash` dans les requêtes multipart vers `/api/admin/v1/releases` et `/api/admin/v1/patches`.
  * Support de la vérification de conformité native et logs d'intégrité proactifs côté serveur.
* **Nouvelle Dépendance Binaire :**
  * Ajout du package `archive: ^4.6.0` pour l'analyse in-memory autonome des archives compressées sans dépendre des utilitaires `unzip` système de la machine hôte.

## 0.4.0

* **Support Complet des Flavors & Builds Avancés Flutter :**
  * Prise en charge native de `--flavor <flavor>` pour cibler les configurations multi-environnements Android (Product Flavors Gradle) et iOS (Xcode Schemes : `dev`, `staging`, `prod`).
  * Option `-t, --target <path>` pour spécifier des points d'entrée Dart alternatifs (ex: `lib/main_dev.dart`, `lib/main_prod.dart`).
  * Support des variables Dart compilées `--dart-define <KEY=VAL>` (options multiples cumulables).
  * Support des fichiers de variables d'environnement `--dart-define-from-file=<path>` (`.json`, `.env`).
* **Support des Artefacts Modernes Stores (AAB & IPA) :**
  * Option `--artifact <apk|aab|ipa|ios>` : compilation native via `flutter build appbundle` (Google Play Store) ou `flutter build ipa` (Apple App Store / TestFlight).
  * Options d'exportation IPA iOS dédiées : `--export-method <ad-hoc|app-store|enterprise|development>` et `--export-options-plist <path>`.
  * Support de `--build-name` et `--build-number` pour surcharger dynamiquement le versionnement sans modifier `pubspec.yaml`.
  * Arguments pass-through (`-- <args>`) pour relayer tout argument Flutter arbitraire à la chaîne de compilation (`--no-tree-shake-icons`, `--verbose`, etc.).
* **Résolution & Alignement Toolchain Shorebird (Fix Incompatibilité SDK) :**
  * Injection automatique de `FLUTTER_ROOT` et priorité de `PATH` vers la toolchain Flutter Shorebird pour éliminer tout conflit d'incompatibilité de SDK (`semantics.dart:3680 / hitTestTransform` vs ancien Flutter système).
  * Synchronisation déterministe des packages (`flutter pub get`) avec le moteur Shorebird avant tout build.
  * Recalcul automatique post-build des empreintes de sécurité (`pubspec.lock` et `AssetManifest`) pour garantir l'intégrité parfaite du garde-fou anti-crash.
  * Support robuste des chemins d'accès contenant des espaces dans les scripts exécutables de la CLI.
* **Résolution Dynamique Résiliente des Artefacts :**
  * Scanner multi-flavor pour `libapp.so` Android : matching automatique des chemins d'assemblage (`merged_native_libs/<flavor>Release/out/lib/<abi>/libapp.so` ou fallback stripped).
  * Résolution des archives `.xcarchive` et des bundles `.app` iOS (recherche automatique dans `build/ios/archive/` et `build/ios/iphoneos/`).
* **Zéro Impact Découplé :** Découplage strict entre la chaîne de compilation Flutter avancée et le moteur natif de vérification cryptographique (SHA-256 + RSA 2048 Vault).

## 0.3.0

* **Zero-Config CLI & Résolution en Cascade :** La CLI `tk-ota-push` déduit désormais automatiquement tous ses paramètres (`base_url`, `tenant_id`, `app_id`, `channel`) depuis le fichier `shorebird.yaml` ou la session active.
* **Découplage Multi-Tenant (`tenant_id` vs `app_id`) :** Support natif du cloisonnement multi-tenant organisationnel (`tenant_id`) distinct des identifiants d'applications (`app_id`).
* **Simplification des Commandes CLI :** Suppression de l'obligation de saisir `--server` et `--tenant-id` lors de `tk-ota-push release`, `patch`, `promote` et `symbols`.
* **Propagation de `base_url` :** Harmonisation du point d'ancrage réseau entre la CLI, le runtime mobile C++/Rust Shorebird updater (`flutter_assets/shorebird.yaml`) et le serveur Spring Boot.
* **Cascade de Résolution Configurable :** Ordre de priorité déterministe : Flag CLI > `shorebird.yaml` > Session CLI locale (`~/.tk_ota_push`) > Variables d'environnement (`OTA_SERVER_URL`, `OTA_TENANT_ID`) > Valeurs par défaut.
* **Support `--project` généralisé :** Ajout de l'option `--project` sur `promote` et `symbols` pour résoudre automatiquement la configuration du projet cible.

## 0.2.1

* Documentation exhaustive avec schémas d'architecture Mermaid, explication détaillée du Remote Config Gatekeeper en 3 étapes.
* Ajout d'une application exemple complète (`example/lib/main.dart`) avec tableau de bord UI, simulation de modale bloquante critique et sélecteur de canal QA.
* Guides visuels des reçus de publication de la CLI (`tk-ota-push release`, `patch`, `promote`, `login`).
* Documentation approfondie du Bouclier de Sécurité Mobile (`OtaSecurityPolicy`), de la résilience post-rollback et du gestionnaire d'assets dynamiques.

## 0.2.0

* Ajout du SDK mobile complet avec `RemoteConfigGatekeeper` en 3 étapes.
* Prise en charge des politiques de mise à jour Silencieuse (`workmanager`) et Critique Bloquante.
* Contrôle intelligent de la connectivité réseau (Wi-Fi) et du niveau de batterie.
* Intégration de la CLI multiplateforme en pur Dart (`bin/tk_ota_push.dart`).
* Support des commandes `release`, `patch`, `release-ios`, `patch-ios`.
* Sécurisation des clés cryptographiques et contrôle de l'empreinte `pubspec.lock`.

## 0.1.0

* Version initiale du socle OTA souverain pour Flutter.
