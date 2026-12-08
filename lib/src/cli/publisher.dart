import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:args/args.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'api_client.dart';
import 'native_integrity.dart';
import 'native_version_detector.dart';
import 'progress.dart';
import 'project.dart';

class CliException implements Exception {
  CliException(this.message);
  final String message;
}

/// Orchestre `release` / `patch` (Android, iOS) : remplace `ota-publish.sh`.
class Publisher {
  Publisher({
    required this.project,
    required this.api,
    required this.toolchain,
    required this.appId,
    required this.channel,
    required this.autoApprove,
    required this.rollout,
    required this.out,
    this.tenantId,
    this.message,
    this.obfuscate = true,
    this.splitDebugInfoDir,
    this.jsonOutput = false,
    this.flavor,
    this.target,
    this.dartDefines = const [],
    this.dartDefineFiles = const [],
    this.artifact = 'apk',
    this.exportMethod,
    this.exportOptionsPlist,
    this.buildName,
    this.buildNumber,
    this.passThroughArgs = const [],
    this.force = false,
    this.allowedCountries,
  });

  final FlutterProject project;
  final OtaApiClient api;
  final Toolchain toolchain;
  final String appId;
  final String channel;
  final bool autoApprove;
  final int rollout;
  final IOSink out;
  final String? tenantId;
  final String? message;
  final bool obfuscate;
  final String? splitDebugInfoDir;
  final bool jsonOutput;
  final bool force;
  final List<String>? allowedCountries;
  late final CliProgressReporter progress = CliProgressReporter(out: out, quiet: jsonOutput);

  /// Analyse une chaîne de pays CLI/config :
  /// - null -> fallback
  /// - vide ou "all" ou "*" -> null (Mondial / Tous les pays)
  /// - "CI,SN,CM" -> ['CI', 'SN', 'CM']
  static List<String>? parseCountries(String? raw, {List<String>? fallback}) {
    if (raw == null) return fallback;
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.toLowerCase() == 'all' || trimmed == '*') {
      return null;
    }
    final list = trimmed
        .split(',')
        .map((c) => c.trim().toUpperCase())
        .where((c) => c.isNotEmpty)
        .toList();
    return list.isEmpty ? null : list;
  }

  // Options de build avancées Flutter (Flavors, Target, Defines, Artifacts)
  final String? flavor;
  final String? target;
  final List<String> dartDefines;
  final List<String> dartDefineFiles;
  final String artifact;
  final String? exportMethod;
  final String? exportOptionsPlist;
  final String? buildName;
  final String? buildNumber;
  final List<String> passThroughArgs;

  late String publicKey;
  late String lockHash;
  String assetsHash = '';

  /// Arguments de compilation transversaux relayés à Flutter.
  List<String> commonFlutterBuildArgs() {
    return [
      if (flavor != null && flavor!.isNotEmpty) ...['--flavor', flavor!],
      if (target != null && target!.isNotEmpty) ...['-t', target!],
      for (final def in dartDefines) ...['--dart-define', def],
      for (final file in dartDefineFiles) '--dart-define-from-file=$file',
      if (buildName != null && buildName!.isNotEmpty) ...['--build-name', buildName!],
      if (buildNumber != null && buildNumber!.isNotEmpty) ...['--build-number', buildNumber!],
      ...passThroughArgs,
    ];
  }

  /// Répertoire où `flutter build --obfuscate --split-debug-info=...` dépose les fichiers `.symbols`.
  Directory symbolsDirectoryFor(String version) {
    final custom = splitDebugInfoDir;
    if (custom != null && custom.isNotEmpty) {
      return Directory(
          p.isAbsolute(custom) ? custom : p.join(project.dir.path, custom));
    }
    return Directory(p.join(project.dir.path, 'build', 'ota_symbols', version));
  }

  /// Arguments de compilation Flutter pour l'obfuscation Dart (Défi 8.6.1 & 12.1).
  List<String> obfuscationBuildArgs(String version) {
    if (!obfuscate && (splitDebugInfoDir == null || splitDebugInfoDir!.isEmpty)) {
      return const [];
    }
    final symDir = symbolsDirectoryFor(version);
    if (!symDir.existsSync()) {
      symDir.createSync(recursive: true);
    }
    return [
      if (obfuscate) '--obfuscate',
      '--split-debug-info=${symDir.path}',
    ];
  }

  /// Résout le fichier `.symbols` généré par Flutter pour une plateforme et une architecture données.
  File? resolveSymbolsFile(String version, String platform, String arch) {
    final symDir = symbolsDirectoryFor(version);
    if (!symDir.existsSync()) return null;

    final expectedNames = <String>[
      if (platform == 'android' && arch == 'aarch64') 'app.android-arm64.symbols',
      if (platform == 'android' && arch == 'arm') 'app.android-arm.symbols',
      if (platform == 'ios') 'app.ios-arm64.symbols',
      'app.$platform-$arch.symbols',
    ];

    for (final name in expectedNames) {
      final f = File(p.join(symDir.path, name));
      if (f.existsSync()) return f;
    }

    final allSymbols = symDir
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.symbols'))
        .toList();
    return allSymbols.isNotEmpty ? allSymbols.first : null;
  }

  Future<void> prepare(String version, {required bool sync, int totalSteps = 3}) async {
    final stepWatch = Stopwatch()..start();
    progress.startStep(1, totalSteps, 'Synchronisation de la clé publique RSA du serveur & dépendances');
    final key = await api.fetchPublicKey();
    if (key == null) {
      throw CliException('Serveur OTA injoignable (${api.baseUrl}).');
    }
    publicKey = key;

    // Aucune écriture dans le projet tant que le serveur n'a pas répondu.
    if (sync && project.version != version) project.writeVersion(version);
    project.writePublicKey(key);

    // Validation stricte de sécurité : la clé publique doit être présente
    final verifiedKey = project.patchPublicKey;
    if (verifiedKey == null || verifiedKey.trim().isEmpty) {
      throw CliException(
        "SÉCURITÉ STRICTE : Impossible d'embarquer une clé publique de signature valide dans shorebird.yaml. Tout patch non signé serait rejeté.",
      );
    }

    // Alignement automatique des dépendances du projet avec la toolchain Flutter Shorebird
    await _ensureFlutterPackagesAligned();

    refreshHashes();
    stepWatch.stop();
    progress.completeStep(1, totalSteps, stepWatch.elapsed, detail: 'Clé RSA & hashes prêts');
  }

  /// Recalcule les hashes de sécurité (pubspec.lock et AssetManifest).
  void refreshHashes() {
    lockHash = project.pubspecLock.existsSync()
        ? sha256.convert(project.pubspecLock.readAsBytesSync()).toString()
        : '';
    assetsHash = project.computeAssetsManifestHash();
  }

  /// Garde-fou anti Release Overwrite : AVANT toute compilation.
  Future<void> guardNoOverwrite(String version, String platform, {String arch = 'aarch64'}) async {
    final existing = await api.lookupRelease(
      appId: appId, version: version, platform: platform, arch: arch);
    if (existing == null) return;
    final cmd = platform == 'ios' ? 'ios' : 'android';
    throw CliException('''
HTTP 409 CONFLICT - PROTECTION CONTRE LE 'RELEASE OVERWRITE'
  La Release '$version' ($platform/$arch) est DÉJÀ verrouillée.
  SHA-256 de référence : ${existing.baseSha256Hash}

  Recompiler sous le même numéro changerait les adresses mémoire et ferait
  crasher (Segfault) les téléphones qui exécutent déjà cette Release.

  - Publier un patch      : tk-ota-push patch $version --platform $cmd
  - Nouvelle Release      : tk-ota-push release <version avec build incrémenté>''');
  }

  // ---------------------------------------------------------------- Android

  /// Résout l'archive Android (APK ou AAB) générée pour l'inspection du code natif.
  File? _findGeneratedAndroidArchive() {
    final buildApp = Directory(p.join(project.dir.path, 'build', 'app'));
    if (!buildApp.existsSync()) return null;

    final targetExt = artifact == 'aab' ? '.aab' : '.apk';
    var candidates = buildApp
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith(targetExt))
        .toList();

    // Repli si l'extension cible exacte n'est pas encore trouvée
    if (candidates.isEmpty) {
      candidates = buildApp
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.apk') || f.path.endsWith('.aab'))
          .toList();
    }

    if (candidates.isEmpty) return null;

    candidates.sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));

    final releaseFiles = candidates.where((f) => f.path.contains('release')).toList();
    if (releaseFiles.isNotEmpty) {
      if (flavor != null && flavor!.isNotEmpty) {
        final flavorLower = flavor!.toLowerCase();
        final flavorMatch = releaseFiles
            .where((f) => f.path.toLowerCase().contains(flavorLower))
            .toList();
        if (flavorMatch.isNotEmpty) return flavorMatch.first;
      }
      return releaseFiles.first;
    }
    return candidates.first;
  }

  /// Calcule de manière déterministe le SHA-256 de tous les éléments natifs Android (classes*.dex, manifest, libs .so hors libapp.so).
  String resolveNativeCodeHashForAndroid() {
    final archive = _findGeneratedAndroidArchive();
    if (archive == null) return '';
    try {
      const scanner = NativeIntegrityScanner();
      return scanner.scanAndroidArchive(archive).nativeCodeHash;
    } catch (e) {
      out.writeln('  ℹ Note : Impossible d\'inspecter l\'archive APK pour le hash natif : $e');
      return '';
    }
  }

  /// Calcule de manière déterministe le SHA-256 des éléments natifs iOS (Info.plist, executable, Frameworks natifs).
  String resolveNativeCodeHashForIos(Directory appDir) {
    try {
      const scanner = NativeIntegrityScanner();
      return scanner.scanIosApp(appDir).nativeCodeHash;
    } catch (e) {
      out.writeln('  ℹ Note : Impossible d\'inspecter le bundle iOS pour le hash natif : $e');
      return '';
    }
  }

  Future<void> releaseAndroid(String version, {String arch = 'all'}) async {
    final arches = arch == 'all' ? ['aarch64', 'arm'] : [arch];
    for (final a in arches) {
      await guardNoOverwrite(version, 'android', arch: a);
    }
    final binaries = await _buildAndroid(version, arches);
    refreshHashes();

    // Source de vérité absolue : version réelle compilée dans l'artefact Android (output-metadata.json / AndroidManifest.xml)
    var effectiveVersion = version;
    final nativeAndroidVer = const NativeVersionDetector()
        .detectVersionFromAndroidBuild(project.dir, flavor: flavor, artifact: artifact);
    if (nativeAndroidVer != null && nativeAndroidVer != effectiveVersion) {
      out.writeln(
          '  ℹ Version native détectée dans l\'artefact Android : $nativeAndroidVer (au lieu de $effectiveVersion) — utilisation de $nativeAndroidVer.');
      effectiveVersion = nativeAndroidVer;
      for (final a in arches) {
        await guardNoOverwrite(effectiveVersion, 'android', arch: a);
      }
    }

    final step3Watch = Stopwatch()..start();
    progress.startStep(3, 3, 'Verrouillage de la Release Android Multi-Architecture (${arches.join(', ')})');
    final nativeHash = resolveNativeCodeHashForAndroid();
    if (nativeHash.isNotEmpty) {
      out.writeln('  ✓ Empreinte native scellée : ${nativeHash.substring(0, 12)}... (classes.dex, AndroidManifest & libs C++)');
    }
    for (final entry in binaries.entries) {
      final a = entry.key;
      final file = entry.value;
      final symFile = resolveSymbolsFile(version, 'android', a);
      await _uploadWithProgress(
        uploadLabel: 'Upload Release Android $effectiveVersion ($a)',
        serverWaitMessage: 'Enregistrement Release & stockage S3 ($a)',
        doneMessage: 'Binaire Android $effectiveVersion ($a) verrouillé${symFile != null ? " (+ .symbols)" : ""}',
        action: (onProgress, onComplete) => api.registerRelease(
          appId: appId, version: effectiveVersion, platform: 'android', arch: a,
          pubspecLockHash: lockHash, assetsManifestHash: assetsHash,
          nativeCodeHash: nativeHash,
          file: file, symbolsFile: symFile, tenantId: tenantId,
          onUploadProgress: onProgress,
          onUploadComplete: onComplete,
        ),
      );
    }
    step3Watch.stop();
    progress.completeStep(3, 3, step3Watch.elapsed, detail: 'Release Android $effectiveVersion verrouillée');
  }

  Future<void> patchAndroid(String version, {String arch = 'all'}) async {
    final arches = arch == 'all' ? ['aarch64', 'arm'] : [arch];
    final binaries = await _buildAndroid(version, arches);
    refreshHashes();

    var effectiveVersion = version;
    final nativeAndroidVer = const NativeVersionDetector()
        .detectVersionFromAndroidBuild(project.dir, flavor: flavor, artifact: artifact);
    if (nativeAndroidVer != null && nativeAndroidVer != effectiveVersion) {
      out.writeln(
          '  ℹ Version native détectée dans l\'artefact Android : $nativeAndroidVer (au lieu de $effectiveVersion) — utilisation de $nativeAndroidVer.');
      effectiveVersion = nativeAndroidVer;
    }

    final step3Watch = Stopwatch()..start();
    progress.startStep(3, 3, 'Génération et publication du Patch Android Multi-Architecture (${arches.join(', ')})');
    final localNativeHash = resolveNativeCodeHashForAndroid();
    final geoLabel = allowedCountries == null || allowedCountries!.isEmpty
        ? '🌍 Mondial (Tous pays)'
        : '🎯 Pays cibles : ${allowedCountries!.join(', ')}';
    out.writeln('   Ciblage géographique : $geoLabel');
    for (final entry in binaries.entries) {
      final a = entry.key;
      final file = entry.value;
      final symFile = resolveSymbolsFile(version, 'android', a);
      final remoteRel = await api.lookupRelease(
          appId: appId, version: effectiveVersion, platform: 'android', arch: a);

      // Défi 10.3 / Défi 9 : Vérification stricte d'intégrité native (classes.dex & manifest)
      if (remoteRel?.nativeCodeHash != null &&
          remoteRel!.nativeCodeHash!.isNotEmpty &&
          localNativeHash.isNotEmpty) {
        if (remoteRel.nativeCodeHash == localNativeHash) {
          out.writeln('  ✓ Intégrité native validée (classes.dex & manifest conformes : ${localNativeHash.substring(0, 12)}...)');
        } else {
          final diffMsg = '''
⚠️ DIVERGENCE DE CODE NATIF DÉTECTÉE (classes.dex, manifest ou libs C++ modifiés) :
  - Empreinte Release verrouillée : ${remoteRel.nativeCodeHash}
  - Empreinte du build local      : $localNativeHash

Le moteur OTA ne peut pas remplacer le bytecode Java/Kotlin ni les permissions système.
Une publication sur le Store est requise :
  tk-ota-push release <nouvelle-version> --platform android''';

          if (!force) {
            throw CliException('$diffMsg\n\n(Pour ignorer cette sécurité à vos risques et périls, passez l\'option --force)');
          } else {
            out.writeln('  ⚠️ AVERTISSEMENT (--force) : Divergence de code natif ignorée.');
          }
        }
      }

      final effectiveLockHash = force && remoteRel != null && remoteRel.pubspecLockHash != null
          ? remoteRel.pubspecLockHash!
          : lockHash;
      await _uploadWithProgress(
        uploadLabel: 'Upload Patch Android $effectiveVersion ($a)',
        serverWaitMessage: 'Calcul diff BIDIFF10 + signature Vault + S3 ($a)',
        doneMessage: 'Patch Android $effectiveVersion ($a) publié sur \'$channel\'${symFile != null ? " (+ .symbols)" : ""}',
        action: (onProgress, onComplete) => api.submitPatch(
          appId: appId, version: effectiveVersion, channel: channel, platform: 'android',
          arch: a, pubspecLockHash: effectiveLockHash, assetsManifestHash: assetsHash,
          nativeCodeHash: localNativeHash,
          rolloutPercentage: rollout,
          autoApprove: autoApprove, file: file, symbolsFile: symFile,
          tenantId: tenantId, message: message,
          allowedCountries: allowedCountries,
          onUploadProgress: onProgress,
          onUploadComplete: onComplete,
        ),
      );
    }
    step3Watch.stop();
    progress.completeStep(3, 3, step3Watch.elapsed, detail: 'Patch Android publié (${arches.join(', ')})');
  }

  Future<Map<String, File>> _buildAndroid(String version, List<String> targetArches) async {
    final step2Watch = Stopwatch()..start();
    final obfArgs = obfuscationBuildArgs(version);
    final buildType = artifact == 'aab' ? 'appbundle' : 'apk';
    final commonArgs = commonFlutterBuildArgs();
    if (artifact == 'aab') {
      _deleteIfExists(p.join(project.dir.path, 'build', 'app', 'outputs', 'bundle'));
    } else {
      _deleteIfExists(p.join(project.dir.path, 'build', 'app', 'outputs', 'apk'));
      _deleteIfExists(p.join(project.dir.path, 'build', 'app', 'outputs', 'flutter-apk'));
    }
    progress.startStep(2, 3, 'Compilation Android (flutter build $buildType --release${obfArgs.isNotEmpty ? " --obfuscate" : ""}${flavor != null ? " --flavor $flavor" : ""})');
    await _run(toolchain.flutter, ['build', buildType, '--release', ...obfArgs, ...commonArgs],
        env: {'SHOREBIRD_PUBLIC_KEY': publicKey});

    // 1. RÈGLE D'OR OTA : Extraction directe depuis l'APK / AAB compilé (Source de vérité absolue)
    // Cela garantit que les binaires libapp.so strippés sont strictement identiques à l'octet près
    // à ce qui est embarqué dans l'application installée sur le smartphone physique.
    final packageFile = _findBuiltPackage(buildType);
    if (packageFile != null && packageFile.existsSync()) {
      verifyEmbeddedAndroidAppId(packageFile);
      out.writeln('  - Extraction des binaires libapp.so scellés depuis le package final (${p.basename(packageFile.path)})...');
      final extracted = _extractLibAppFromPackage(packageFile, targetArches, version);
      if (extracted.keys.toSet().containsAll(targetArches)) {
        step2Watch.stop();
        progress.completeStep(2, 3, step2Watch.elapsed, detail: 'Binaires Android prêts');
        return extracted;
      }
    }

    // 2. Repli : Recherche dans build/ en donnant PRIORITÉ ABSOLUE aux binaires strippés (stripped_native_libs)
    final build = Directory(p.join(project.dir.path, 'build'));
    var allSo = build
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => p.basename(f.path) == 'libapp.so')
        .toList();

    // Privilégier systématiquement stripped_native_libs sur les dossiers intermédiaires (copyJniLibs / generated)
    final strippedSo = allSo.where((f) => f.path.contains('stripped_native_libs')).toList();
    if (strippedSo.isNotEmpty) {
      allSo = strippedSo;
    }

    // Si un flavor est spécifié, privilégier les libapp.so du flavor
    if (flavor != null && flavor!.isNotEmpty) {
      final flavorLower = flavor!.toLowerCase();
      final flavorSo = allSo.where((f) => f.path.toLowerCase().contains(flavorLower)).toList();
      if (flavorSo.isNotEmpty) {
        allSo = flavorSo;
      }
    }

    final result = <String, File>{};
    for (final a in targetArches) {
      final abi = a == 'arm' ? 'armeabi-v7a' : 'arm64-v8a';
      final matching = allSo.where((f) => f.path.contains(abi)).toList();
      if (matching.isNotEmpty) {
        result[a] = matching.first;
      } else {
        // En mode dev/fallback si le build ne contient qu'une seule ABI
        if (allSo.isNotEmpty && !result.containsKey(a)) {
          result[a] = allSo.first;
        }
      }
    }
    if (result.isEmpty) throw CliException('Aucun libapp.so trouvé dans build/');
    step2Watch.stop();
    progress.completeStep(2, 3, step2Watch.elapsed, detail: 'Binaires Android prêts');
    return result;
  }

  /// Recherche le package APK ou AAB produit par le build Gradle.
  File? _findBuiltPackage(String buildType) {
    final outputsDir = Directory(p.join(project.dir.path, 'build', 'app', 'outputs'));
    if (!outputsDir.existsSync()) return null;

    final ext = buildType == 'appbundle' ? '.aab' : '.apk';
    final candidates = outputsDir
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith(ext) && !f.path.contains('unaligned'))
        .toList();

    if (candidates.isEmpty) return null;

    if (flavor != null && flavor!.isNotEmpty) {
      final flavorLower = flavor!.toLowerCase();
      final flavorCandidates = candidates
          .where((f) => p.basename(f.path).toLowerCase().contains(flavorLower))
          .toList();
      if (flavorCandidates.isNotEmpty) return flavorCandidates.first;
    }

    final releaseCandidates = candidates
        .where((f) => p.basename(f.path).toLowerCase().contains('release'))
        .toList();
    if (releaseCandidates.isNotEmpty) return releaseCandidates.first;

    return candidates.first;
  }

  /// Extrait `app_id` racine depuis le contenu d'un `shorebird.yaml` embarqué dans un binaire compilé.
  static String? parseEmbeddedShorebirdAppId(String yamlContent) {
    try {
      final parsed = loadYaml(yamlContent);
      if (parsed is YamlMap) {
        final root = parsed['app_id']?.toString().trim();
        if (root != null && root.isNotEmpty) return root;
      }
    } catch (_) {}
    return null;
  }

  /// Lit le `shorebird.yaml` réellement embarqué dans un `.aab` ou `.apk` compilé.
  static String? extractEmbeddedAppIdFromAndroidPackage(File packageFile) {
    try {
      final archive = ZipDecoder().decodeBytes(packageFile.readAsBytesSync());
      final entry = archive.files.firstWhere(
        (f) =>
            f.isFile &&
            (f.name == 'assets/flutter_assets/shorebird.yaml' ||
                f.name == 'base/assets/flutter_assets/shorebird.yaml' ||
                f.name.endsWith('/flutter_assets/shorebird.yaml')),
        orElse: () => ArchiveFile('', 0, <int>[]),
      );
      if (entry.name.isEmpty) return null;
      final content = utf8.decode(entry.content as List<int>, allowMalformed: true);
      return parseEmbeddedShorebirdAppId(content);
    } catch (_) {
      return null;
    }
  }

  /// Lit le `shorebird.yaml` réellement embarqué dans un bundle iOS (`Runner.app`).
  static String? extractEmbeddedAppIdFromIosApp(Directory runnerAppDir) {
    final candidates = [
      File(p.join(runnerAppDir.path, 'Frameworks', 'App.framework', 'flutter_assets', 'shorebird.yaml')),
      File(p.join(runnerAppDir.path, 'flutter_assets', 'shorebird.yaml')),
    ];
    for (final f in candidates) {
      if (f.existsSync()) {
        return parseEmbeddedShorebirdAppId(f.readAsStringSync());
      }
    }
    return null;
  }

  /// Garde-fou post-compilation Android : bloque l'upload si l'`app_id` embarqué dans le `.aab`/`.apk`
  /// diffère de l'`app_id` cible envoyé au serveur TkushPatch.
  void verifyEmbeddedAndroidAppId(File packageFile) {
    final embedded = extractEmbeddedAppIdFromAndroidPackage(packageFile);
    if (embedded == null) return;
    if (embedded != appId) {
      throw CliException('''
⛔ INCOHÉRENCE D'APP_ID DÉTECTÉE DANS LE BINAIRE ANDROID (${p.basename(packageFile.path)}) :
  - app_id embarqué dans le binaire : $embedded
  - app_id cible de la commande     : $appId

Upload bloqué pour éviter un binaire Store/Patch orphelin.
Vérifiez `app_id:` et `flavors:` dans shorebird.yaml puis relancez le build.''');
    }
    out.writeln('  ✓ Garde-fou app_id binaire validé : $embedded (identique au serveur)');
  }

  /// Garde-fou post-compilation iOS : bloque l'upload si l'`app_id` embarqué dans `Runner.app`
  /// diffère de l'`app_id` cible envoyé au serveur TkushPatch.
  void verifyEmbeddedIosAppId(Directory runnerAppDir) {
    final embedded = extractEmbeddedAppIdFromIosApp(runnerAppDir);
    if (embedded == null) return;
    if (embedded != appId) {
      throw CliException('''
⛔ INCOHÉRENCE D'APP_ID DÉTECTÉE DANS LE BUNDLE iOS (${p.basename(runnerAppDir.path)}) :
  - app_id embarqué dans le binaire : $embedded
  - app_id cible de la commande     : $appId

Upload bloqué pour éviter un binaire Store/Patch orphelin.
Vérifiez `app_id:` et `flavors:` dans shorebird.yaml puis relancez le build.''');
    }
    out.writeln('  ✓ Garde-fou app_id binaire validé : $embedded (identique au serveur)');
  }

  /// Extrait libapp.so directement du fichier APK / AAB.
  Map<String, File> _extractLibAppFromPackage(
      File packageFile, List<String> targetArches, String version) {
    final result = <String, File>{};
    try {
      final bytes = packageFile.readAsBytesSync();
      final archive = ZipDecoder().decodeBytes(bytes);
      final outBaseDir = Directory(
          p.join(project.dir.path, 'build', 'ota_extracted_libs', version));

      for (final a in targetArches) {
        final abi = a == 'arm' ? 'armeabi-v7a' : 'arm64-v8a';
        final entry = archive.files.firstWhere(
          (f) =>
              f.isFile &&
              (f.name == 'lib/$abi/libapp.so' ||
                  f.name == 'base/lib/$abi/libapp.so' ||
                  f.name.endsWith('/$abi/libapp.so')),
          orElse: () => ArchiveFile('', 0, <int>[]),
        );

        if (entry.name.isNotEmpty) {
          final archDir = Directory(p.join(outBaseDir.path, a));
          archDir.createSync(recursive: true);
          final outFile = File(p.join(archDir.path, 'libapp.so'));
          outFile.writeAsBytesSync(entry.content as List<int>);
          result[a] = outFile;
        }
      }
    } catch (e) {
      out.writeln('  ⚠️ Extraction directe du package impossible ($e), passage au repli.');
    }
    return result;
  }

  // -------------------------------------------------------------------- iOS

  /// Nouveau chemin propre sous `.dart_tool/` (déjà ignoré par Git dans tous les projets Flutter).
  Directory _iosCache(String version) => Directory(
      p.join(project.dir.path, '.dart_tool', 'tk_ota_push', 'ios_release_cache', version));

  /// Résout le cache iOS existant (nouveau chemin `.dart_tool/tk_ota_push/` puis repli legacy `.ota_ios_release_cache/`).
  Directory _resolveExistingIosCache(String version) {
    final modern = _iosCache(version);
    if (File(p.join(modern.path, 'App')).existsSync() &&
        File(p.join(modern.path, 'diff_base')).existsSync()) {
      return modern;
    }
    final legacy = Directory(p.join(project.dir.path, '.ota_ios_release_cache', version));
    if (File(p.join(legacy.path, 'App')).existsSync() &&
        File(p.join(legacy.path, 'diff_base')).existsSync()) {
      return legacy;
    }
    return modern;
  }

  void _ensureCacheGitignore(Directory cacheRoot) {
    cacheRoot.createSync(recursive: true);
    final gitignore = File(p.join(cacheRoot.path, '.gitignore'));
    if (!gitignore.existsSync()) {
      gitignore.writeAsStringSync('*\n');
    }
  }

  /// Résout dynamiquement le répertoire .app généré (Runner.app ou Flavor.app).
  Directory _resolveIosAppDirectory() {
    final buildIos = Directory(p.join(project.dir.path, 'build', 'ios'));
    final isIpa = artifact == 'ipa';

    // 1. Si mode IPA, chercher prioritairement dans build/ios/archive/
    if (isIpa) {
      final archiveDir = Directory(p.join(buildIos.path, 'archive'));
      if (archiveDir.existsSync()) {
        final candidates = archiveDir
            .listSync(recursive: true)
            .whereType<Directory>()
            .where((d) =>
                d.path.endsWith('.app') &&
                File(p.join(d.path, 'Frameworks', 'App.framework', 'App')).existsSync())
            .toList();

        if (candidates.isNotEmpty) {
          if (flavor != null && flavor!.isNotEmpty) {
            final flavorLower = flavor!.toLowerCase();
            final matching = candidates
                .where((d) => p.basename(d.path).toLowerCase().contains(flavorLower))
                .toList();
            if (matching.isNotEmpty) return matching.first;
          }
          candidates.sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
          return candidates.first;
        }
      }
    }

    // 2. Si mode standard (app), chercher dans build/ios/iphoneos/
    final iphoneosDir = Directory(p.join(buildIos.path, 'iphoneos'));
    if (iphoneosDir.existsSync()) {
      final candidates = iphoneosDir
          .listSync(recursive: false)
          .whereType<Directory>()
          .where((d) =>
              d.path.endsWith('.app') &&
              File(p.join(d.path, 'Frameworks', 'App.framework', 'App')).existsSync())
          .toList();

      if (candidates.isNotEmpty) {
        if (flavor != null && flavor!.isNotEmpty) {
          final flavorLower = flavor!.toLowerCase();
          final matching = candidates
              .where((d) => p.basename(d.path).toLowerCase().contains(flavorLower))
              .toList();
          if (matching.isNotEmpty) return matching.first;
        }
        candidates.sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
        return candidates.first;
      }
    }

    // 3. Fallback recherche dans tout build/ios/ (trié par date la plus récente)
    if (buildIos.existsSync()) {
      final candidates = buildIos
          .listSync(recursive: true)
          .whereType<Directory>()
          .where((d) =>
              d.path.endsWith('.app') &&
              File(p.join(d.path, 'Frameworks', 'App.framework', 'App')).existsSync())
          .toList();

      if (candidates.isNotEmpty) {
        if (flavor != null && flavor!.isNotEmpty) {
          final flavorLower = flavor!.toLowerCase();
          final matching = candidates
              .where((d) => p.basename(d.path).toLowerCase().contains(flavorLower))
              .toList();
          if (matching.isNotEmpty) return matching.first;
        }
        candidates.sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
        return candidates.first;
      }
    }

    return Directory(p.join(buildIos.path, 'iphoneos', 'Runner.app'));
  }

  Future<void> releaseIos(String version) async {
    await guardNoOverwrite(version, 'ios');
    await _ensureAotTools();
    final obfArgs = obfuscationBuildArgs(version);
    final isIpa = artifact == 'ipa';
    final subCmd = isIpa ? 'ipa' : 'ios';
    final extraArgs = [
      if (isIpa && exportMethod != null) '--export-method=$exportMethod',
      if (isIpa && exportOptionsPlist != null) '--export-options-plist=$exportOptionsPlist',
      ...commonFlutterBuildArgs(),
    ];

    final step2Watch = Stopwatch()..start();
    progress.startStep(2, 4, 'Compilation iOS Release (flutter build $subCmd --release${obfArgs.isNotEmpty ? " --obfuscate" : ""}${flavor != null ? " --flavor $flavor" : ""})');
    _deleteIfExists(p.join(project.dir.path, '.dart_tool', 'flutter_build'));
    if (isIpa) {
      _deleteIfExists(p.join(project.dir.path, 'build', 'ios', 'archive'));
      _deleteIfExists(p.join(project.dir.path, 'build', 'ios', 'ipa'));
    } else {
      _deleteIfExists(p.join(project.dir.path, 'build', 'ios', 'iphoneos'));
    }
    await _run(toolchain.flutter, ['build', subCmd, '--release', ...obfArgs, ...extraArgs],
        env: {'SHOREBIRD_PUBLIC_KEY': publicKey});
    refreshHashes();

    final runner = _resolveIosAppDirectory();
    out.writeln('  ✓ Répertoire iOS de référence résolu : ${runner.path}');
    final appBin = File(p.join(runner.path, 'Frameworks', 'App.framework', 'App'));
    if (!appBin.existsSync()) throw CliException('${appBin.path} introuvable dans ${runner.path}.');
    verifyEmbeddedIosAppId(runner);

    // Source de vérité absolue : version réelle embarquée dans Runner.app/Info.plist
    var effectiveVersion = version;
    final nativeIosVer = const NativeVersionDetector().detectVersionFromIosApp(runner);
    if (nativeIosVer != null && nativeIosVer != effectiveVersion) {
      out.writeln(
          '  ℹ Version native détectée dans Info.plist : $nativeIosVer (au lieu de $effectiveVersion) — utilisation de $nativeIosVer.');
      effectiveVersion = nativeIosVer;
      await guardNoOverwrite(effectiveVersion, 'ios');
    }

    final cache = _iosCache(effectiveVersion);
    _ensureCacheGitignore(cache.parent);
    if (cache.existsSync()) cache.deleteSync(recursive: true);
    Directory(p.join(cache.path, 'supplement')).createSync(recursive: true);
    await _run('cp', ['-R', runner.path, p.join(cache.path, 'Runner.app')]);
    appBin.copySync(p.join(cache.path, 'App'));
    File(p.join(cache.path, 'release_version.txt')).writeAsStringSync(effectiveVersion);
    for (final f in _supplementFiles()) {
      f.copySync(p.join(cache.path, 'supplement', p.basename(f.path)));
    }
    step2Watch.stop();
    progress.completeStep(2, 4, step2Watch.elapsed, detail: 'Bundle iOS compilé & mis en cache (.dart_tool)');

    final step3Watch = Stopwatch()..start();
    progress.startStep(3, 4, 'Extraction du Dart snapshot (aot_tools dump_blobs)');
    await _run(toolchain.dart, [
      toolchain.aotToolsDill, 'dump_blobs',
      '--analyze-snapshot=${toolchain.analyzeSnapshotIos}',
      '--snapshot=${p.join(cache.path, 'App')}',
      '--output=${p.join(cache.path, 'diff_base')}',
    ]);
    step3Watch.stop();
    progress.completeStep(3, 4, step3Watch.elapsed, detail: 'Snapshot diff_base extrait');

    final step4Watch = Stopwatch()..start();
    progress.startStep(4, 4, 'Verrouillage de la Release iOS');
    final symFile = resolveSymbolsFile(version, 'ios', 'aarch64');
    final iosNativeHash = resolveNativeCodeHashForIos(runner);
    if (iosNativeHash.isNotEmpty) {
      out.writeln('  ✓ Empreinte native iOS scellée : ${iosNativeHash.substring(0, 12)}... (Info.plist & Frameworks)');
    }
    String? releaseResponseBody;
    await _uploadWithProgress(
      uploadLabel: 'Upload Release iOS $effectiveVersion (aarch64)',
      serverWaitMessage: 'Enregistrement Release iOS & stockage S3',
      doneMessage: 'Release iOS $effectiveVersion verrouillée',
      action: (onProgress, onComplete) async {
        final body = await api.registerRelease(
          appId: appId, version: effectiveVersion, platform: 'ios', arch: 'aarch64',
          pubspecLockHash: lockHash, assetsManifestHash: assetsHash,
          nativeCodeHash: iosNativeHash,
          file: File(p.join(cache.path, 'diff_base')),
          symbolsFile: symFile, tenantId: tenantId,
          onUploadProgress: onProgress,
          onUploadComplete: onComplete,
        );
        releaseResponseBody = body;
        return body;
      },
    );

    // Archivage automatique du bundle de liaison iOS (App + diff_base + supplement/) pour le patching multi-PC
    await _uploadIosLinkBundleBestEffort(
      releaseResponseBody: releaseResponseBody,
      version: effectiveVersion,
      cacheDir: cache,
    );

    step4Watch.stop();
    progress.completeStep(4, 4, step4Watch.elapsed, detail: 'Release iOS $effectiveVersion verrouillée');
  }

  /// Construit le ZIP minimal de liaison iOS (`App`, `diff_base`, `release_version.txt`, `supplement/*`,
  /// et `shorebird.yaml` si présent) sans inclure `Runner.app`.
  static File buildIosLinkBundleZip(Directory cacheDir, File outZipFile) {
    final archive = Archive();
    void addFileIfExists(File f, String archiveName) {
      if (!f.existsSync()) return;
      final bytes = f.readAsBytesSync();
      archive.addFile(ArchiveFile(archiveName, bytes.length, bytes));
    }

    addFileIfExists(File(p.join(cacheDir.path, 'App')), 'App');
    addFileIfExists(File(p.join(cacheDir.path, 'diff_base')), 'diff_base');
    addFileIfExists(File(p.join(cacheDir.path, 'release_version.txt')), 'release_version.txt');

    final embeddedYaml = File(p.join(
      cacheDir.path,
      'Runner.app',
      'Frameworks',
      'App.framework',
      'flutter_assets',
      'shorebird.yaml',
    ));
    addFileIfExists(embeddedYaml, 'shorebird.yaml');

    final suppDir = Directory(p.join(cacheDir.path, 'supplement'));
    if (suppDir.existsSync()) {
      for (final f in suppDir.listSync().whereType<File>()) {
        addFileIfExists(f, 'supplement/${p.basename(f.path)}');
      }
    }

    final dynamic encoded = ZipEncoder().encode(archive);
    if (encoded is! List<int>) {
      throw CliException('Échec de compression du bundle de liaison iOS.');
    }
    outZipFile.parent.createSync(recursive: true);
    outZipFile.writeAsBytesSync(encoded);
    return outZipFile;
  }

  /// Extrait de manière sécurisée (anti Zip-Slip, anti ZIP-bomb & liste blanche stricte)
  /// un bundle de liaison iOS dans `targetCacheDir`.
  static void extractIosLinkBundleZip(List<int> zipBytes, Directory targetCacheDir) {
    const maxEntries = 64;
    const maxTotalExtractedBytes = 256 * 1024 * 1024; // 256 MiB
    const allowedTopLevel = {'App', 'diff_base', 'release_version.txt', 'shorebird.yaml'};

    final archive = ZipDecoder().decodeBytes(zipBytes);
    final fileEntries = archive.files.where((f) => f.isFile).toList();
    if (fileEntries.length > maxEntries) {
      throw CliException('Archive iOS rejetée (trop de fichiers : ${fileEntries.length} > $maxEntries).');
    }

    targetCacheDir.createSync(recursive: true);
    final canonicalBase = p.canonicalize(targetCacheDir.path);
    var totalBytes = 0;

    for (final entry in fileEntries) {
      final rawName = entry.name.replaceAll('\\', '/');
      if (rawName.isEmpty || rawName.startsWith('/') || rawName.split('/').contains('..')) {
        throw CliException('Archive iOS rejetée (chemin non autorisé : $rawName).');
      }
      final isAllowed = allowedTopLevel.contains(rawName) ||
          (rawName.startsWith('supplement/') && rawName.split('/').length == 2);
      if (!isAllowed) {
        throw CliException('Archive iOS rejetée (fichier hors liste blanche : $rawName).');
      }
      final destPath = p.canonicalize(p.join(canonicalBase, rawName));
      if (!p.isWithin(canonicalBase, destPath)) {
        throw CliException('Archive iOS rejetée (tentative de Zip-Slip : $rawName).');
      }
      final content = entry.content as List<int>;
      totalBytes += content.length;
      if (totalBytes > maxTotalExtractedBytes) {
        throw CliException('Archive iOS rejetée (taille décompressée > 256 MiB).');
      }
      final outFile = File(destPath);
      outFile.parent.createSync(recursive: true);
      outFile.writeAsBytesSync(content);
    }
  }

  Future<void> _uploadIosLinkBundleBestEffort({
    required String? releaseResponseBody,
    required String version,
    required Directory cacheDir,
  }) async {
    if (releaseResponseBody == null || releaseResponseBody.isEmpty) return;
    String? releaseId;
    try {
      final decoded = jsonDecode(releaseResponseBody);
      if (decoded is Map && decoded['id'] is String) {
        releaseId = (decoded['id'] as String).trim();
      }
    } catch (_) {}
    if (releaseId == null || releaseId.isEmpty) return;

    final tmpZip = File(p.join(cacheDir.path, '.ios_link_bundle_upload.zip'));
    try {
      buildIosLinkBundleZip(cacheDir, tmpZip);
      final sizeMb = (tmpZip.lengthSync() / (1024 * 1024)).toStringAsFixed(1);
      out.writeln('  - Archivage du bundle de liaison iOS multi-PC ($sizeMb MB) vers le coffre-fort S3...');
      final transferWatch = Stopwatch()..start();
      var done = false;
      final res = await api.uploadIosLinkBundle(
        releaseId: releaseId,
        appId: appId,
        version: version,
        zipFile: tmpZip,
        tenantId: tenantId,
        onUploadProgress: (sent, total) {
          progress.updateTransfer('↑ Bundle iOS multi-PC $version', sent, total, elapsedWatch: transferWatch);
        },
        onUploadComplete: () {
          if (!done) {
            done = true;
            progress.finishTransfer('Bundle iOS multi-PC $version', tmpZip.lengthSync(), transferWatch.elapsed);
          }
        },
      );
      if (res != null) {
        out.writeln('  ✓ Bundle de liaison iOS archivé — tout autre Mac de l\'équipe peut désormais patcher $version.');
      }
    } catch (e) {
      out.writeln('  ⚠ Note : Archivage du bundle iOS multi-PC ignoré ($e). Le cache local reste opérationnel sur cette machine.');
    } finally {
      if (tmpZip.existsSync()) {
        try {
          tmpZip.deleteSync();
        } catch (_) {}
      }
    }
  }

  Future<void> patchIos(String version) async {
    var cache = _resolveExistingIosCache(version);
    var app = File(p.join(cache.path, 'App'));
    var base = File(p.join(cache.path, 'diff_base'));

    // Multi-PC iOS : si le cache local est absent sur cette machine, tenter de le télécharger depuis le serveur
    if (!app.existsSync() || !base.existsSync()) {
      final remoteForBundle = await api.lookupRelease(
          appId: appId, version: version, platform: 'ios', arch: 'aarch64');
      if (remoteForBundle?.id != null && remoteForBundle!.id!.isNotEmpty) {
        out.writeln('  - Cache iOS local absent — téléchargement automatique du bundle de liaison iOS ($version) depuis le serveur...');
        final zipBytes = await api.downloadIosLinkBundle(
          releaseId: remoteForBundle.id!,
          tenantId: tenantId,
        );
        if (zipBytes != null && zipBytes.isNotEmpty) {
          cache = _iosCache(version);
          _ensureCacheGitignore(cache.parent);
          extractIosLinkBundleZip(zipBytes, cache);
          app = File(p.join(cache.path, 'App'));
          base = File(p.join(cache.path, 'diff_base'));
          out.writeln('  ✓ Bundle de liaison iOS synchronisé dans ${cache.path} (${(zipBytes.length / (1024 * 1024)).toStringAsFixed(1)} MB)');
        }
      }
    }

    if (!app.existsSync() || !base.existsSync()) {
      throw CliException(
          "Aucune Release iOS de référence trouvée en local (${cache.path}) ni sur le serveur. "
          "Lancez d'abord 'tk-ota-push release $version --platform ios' avec tk_ota_push >= 2.3.0.");
    }
    final cachedRunner = Directory(p.join(cache.path, 'Runner.app'));
    if (cachedRunner.existsSync()) {
      verifyEmbeddedIosAppId(cachedRunner);
    } else {
      final cachedYaml = File(p.join(cache.path, 'shorebird.yaml'));
      if (cachedYaml.existsSync()) {
        final embedded = parseEmbeddedShorebirdAppId(cachedYaml.readAsStringSync());
        if (embedded != null && embedded != appId) {
          throw CliException(
            "⛔ INCOHÉRENCE D'APP_ID DANS LE BUNDLE iOS TÉLÉCHARGÉ : "
            "embarqué=$embedded vs cible=$appId.",
          );
        }
      }
    }
    await _ensureAotTools();

    // Filtrage par hash : le cache local doit être identique à la Release serveur.
    final localHash = sha256.convert(base.readAsBytesSync()).toString();
    final remote = await api.lookupRelease(
        appId: appId, version: version, platform: 'ios', arch: 'aarch64');
    if (remote == null) {
      throw CliException("Aucune Release iOS '$version' sur le serveur.");
    }
    if (remote.baseSha256Hash != null && remote.baseSha256Hash != localHash) {
      throw CliException('''
MISMATCH DE HASH iOS : le cache local ($localHash)
ne correspond pas à la Release verrouillée (${remote.baseSha256Hash}).
Génération annulée pour éviter un crash (Segfault) sur les iPhones.''');
    }
    out.writeln('  ✓ Empreinte de la Release iOS vérifiée ($localHash)');

    final obfArgs = obfuscationBuildArgs(version);
    final commonArgs = commonFlutterBuildArgs();
    final step2Watch = Stopwatch()..start();
    progress.startStep(2, 4, 'Compilation du patch iOS${obfArgs.isNotEmpty ? " (--obfuscate)" : ""}${flavor != null ? " (--flavor $flavor)" : ""}');
    final buildDir = p.join(project.dir.path, 'build');
    _deleteIfExists(p.join(project.dir.path, '.dart_tool', 'flutter_build'));
    await _run(toolchain.flutter, ['build', 'ios', '--release', '--no-codesign', ...obfArgs, ...commonArgs],
        env: {'SHOREBIRD_PUBLIC_KEY': publicKey});
    refreshHashes();
    step2Watch.stop();
    progress.completeStep(2, 4, step2Watch.elapsed, detail: 'Build Dart iOS terminé');

    final dill = Directory(p.join(project.dir.path, '.dart_tool', 'flutter_build'))
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => p.basename(f.path) == 'app.dill')
        .toList();
    if (dill.isEmpty) throw CliException('app.dill introuvable.');
    final appDill = dill.first.copySync(p.join(buildDir, 'app.dill'));

    final symDir = symbolsDirectoryFor(version);
    if (!symDir.existsSync()) symDir.createSync(recursive: true);
    final splitDebugArgs = [
      if (obfuscate || (splitDebugInfoDir != null && splitDebugInfoDir!.isNotEmpty)) ...[
        '--dwarf-stack-traces',
        '--resolve-dwarf-paths',
        '--save-debugging-info=${p.join(symDir.path, "patch_$version.symbols")}',
        '--strip',
      ],
    ];

    final step3Watch = Stopwatch()..start();
    progress.startStep(3, 4, 'Snapshot ELF (gen_snapshot) et link (out.vmcode)');
    final outAot = p.join(buildDir, 'out.aot');
    await _run(toolchain.genSnapshotIos, [
      '--deterministic',
      '--snapshot-kind=app-aot-elf',
      '--elf=$outAot',
      ...splitDebugArgs,
      appDill.path,
    ]);

    final suppCacheDir = Directory(p.join(cache.path, 'supplement'));
    if (suppCacheDir.existsSync()) {
      for (final f in suppCacheDir.listSync().whereType<File>()) {
        f.copySync(p.join(cache.path, p.basename(f.path)));
      }
    }
    for (final f in _supplementFiles()) {
      final name = p.basename(f.path).replaceFirst(RegExp(r'^App'), 'out');
      f.copySync(p.join(buildDir, name));
    }

    final vmcode = p.join(buildDir, 'out.vmcode');
    await _run(toolchain.dart, [
      toolchain.aotToolsDill, 'link',
      '--base=${app.path}', '--patch=$outAot',
      '--analyze-snapshot=${toolchain.analyzeSnapshotIos}',
      '--gen-snapshot=${toolchain.genSnapshotIos}',
      '--kernel=${appDill.path}', '--output=$vmcode',
      if (splitDebugArgs.isNotEmpty) ...['--', ...splitDebugArgs],
    ]);

    // Restaure le Runner.app signé de la Release s'il est présent dans le cache local
    // (absent en mode bundle multi-PC où seul App + diff_base + supplement/ est synchronisé).
    final runner = p.join(buildDir, 'ios', 'iphoneos', 'Runner.app');
    if (cachedRunner.existsSync()) {
      _deleteIfExists(runner);
      await _run('cp', ['-R', cachedRunner.path, runner]);
    }
    step3Watch.stop();
    progress.completeStep(3, 4, step3Watch.elapsed, detail: 'Patch ELF & out.vmcode prêts');

    final step4Watch = Stopwatch()..start();
    progress.startStep(4, 4, 'Publication du patch iOS');
    final symFile = resolveSymbolsFile(version, 'ios', 'aarch64');
    final iosNativeHash = cachedRunner.existsSync()
        ? resolveNativeCodeHashForIos(Directory(runner))
        : (remote.nativeCodeHash ?? '');
    if (cachedRunner.existsSync() &&
        remote.nativeCodeHash != null &&
        remote.nativeCodeHash!.isNotEmpty &&
        iosNativeHash.isNotEmpty) {
      if (remote.nativeCodeHash == iosNativeHash) {
        out.writeln('  ✓ Intégrité native iOS validée (${iosNativeHash.substring(0, 12)}...)');
      } else {
        if (!force) {
          throw CliException('DIVERGENCE DE CODE NATIF iOS DÉTECTÉE (Info.plist ou Frameworks modifiés). Requis: nouvelle Release Store.');
        } else {
          out.writeln('  ⚠️ AVERTISSEMENT (--force) : Divergence de code natif iOS ignorée.');
        }
      }
    } else if (!cachedRunner.existsSync()) {
      out.writeln('  ℹ Mode multi-PC iOS : intégrité native vérifiée via pubspec.lock + AssetManifest + SHA-256 diff_base.');
    }
    final effectiveLockHash = force && remote.pubspecLockHash != null
        ? remote.pubspecLockHash!
        : lockHash;
    final geoLabel = allowedCountries == null || allowedCountries!.isEmpty
        ? '🌍 Mondial (Tous pays)'
        : '🎯 Pays cibles : ${allowedCountries!.join(', ')}';
    out.writeln('   Ciblage géographique : $geoLabel');
    await _uploadWithProgress(
      uploadLabel: 'Upload Patch iOS $version (aarch64)',
      serverWaitMessage: 'Calcul diff BIDIFF10 + signature Vault + S3',
      doneMessage: 'Patch iOS $version publié sur \'$channel\'',
      action: (onProgress, onComplete) => api.submitPatch(
        appId: appId, version: version, channel: channel, platform: 'ios',
        arch: 'aarch64', pubspecLockHash: effectiveLockHash, assetsManifestHash: assetsHash,
        nativeCodeHash: iosNativeHash,
        rolloutPercentage: rollout,
        autoApprove: autoApprove, file: File(vmcode), symbolsFile: symFile,
        tenantId: tenantId, message: message,
        allowedCountries: allowedCountries,
        onUploadProgress: onProgress,
        onUploadComplete: onComplete,
      ),
    );
    step4Watch.stop();
    progress.completeStep(4, 4, step4Watch.elapsed, detail: 'Patch iOS publié (canal $channel)');
  }

  // ---------------------------------------------------------------- helpers

  Iterable<File> _supplementFiles() => Directory(p.join(project.dir.path, 'build'))
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) {
        final n = p.basename(f.path);
        return RegExp(r'^App\..*\.link$').hasMatch(n) ||
            RegExp(r'^App\..*_table\.json$').hasMatch(n) ||
            n == 'App.dd_resolution.tsv';
      });

  Future<void> _uploadWithProgress({
    required String uploadLabel,
    required String serverWaitMessage,
    required String doneMessage,
    required Future<String> Function(
      void Function(int bytesSent, int totalBytes) onProgress,
      void Function() onComplete,
    ) action,
  }) async {
    final transferWatch = Stopwatch()..start();
    var uploadFinished = false;
    var lastTotal = 0;

    try {
      await _guard(() => action(
            (sent, total) {
              lastTotal = total;
              progress.updateTransfer('↑ $uploadLabel', sent, total,
                  elapsedWatch: transferWatch);
            },
            () {
              if (!uploadFinished) {
                uploadFinished = true;
                transferWatch.stop();
                progress.finishTransfer(uploadLabel, lastTotal, transferWatch.elapsed);
                progress.startSpinner(serverWaitMessage);
              }
            },
          ));
      progress.stopSpinner(doneMessage: doneMessage);
    } catch (e) {
      progress.stopSpinner();
      rethrow;
    }
  }

  Future<void> _ensureAotTools() async {
    final dill = File(toolchain.aotToolsDill);
    if (dill.existsSync()) return;
    final url =
        'https://download.shorebird.dev/shorebird/${toolchain.engineRevision}/aot-tools.dill';
    dill.parent.createSync(recursive: true);

    final client = http.Client();
    final dlWatch = Stopwatch()..start();
    try {
      final req = http.Request('GET', Uri.parse(url));
      final streamed = await client.send(req);
      if (streamed.statusCode >= 400) {
        throw CliException(
            'Échec téléchargement aot-tools.dill (HTTP ${streamed.statusCode})');
      }
      final total = streamed.contentLength ?? 0;
      var received = 0;
      final sink = dill.openWrite();
      await for (final chunk in streamed.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          progress.updateTransfer(
            '↓ aot-tools.dill (${toolchain.engineRevision.substring(0, toolchain.engineRevision.length >= 8 ? 8 : toolchain.engineRevision.length)})',
            received,
            total,
            elapsedWatch: dlWatch,
          );
        }
      }
      await sink.flush();
      await sink.close();
      dlWatch.stop();
      progress.finishTransfer('aot-tools.dill', received, dlWatch.elapsed);
    } finally {
      client.close();
    }
  }

  void _deleteIfExists(String path) {
    final t = FileSystemEntity.typeSync(path);
    if (t == FileSystemEntityType.directory) {
      Directory(path).deleteSync(recursive: true);
    } else if (t == FileSystemEntityType.file) {
      File(path).deleteSync();
    }
  }

  Future<void> _guard(Future<String> Function() call) async {
    try {
      final body = await call();
      out.writeln(formatOtaReceipt(body, jsonOutput: jsonOutput));
    } on OtaApiException catch (e) {
      throw CliException(e.statusCode == 409
          ? 'HTTP 409 CONFLICT : ${e.body}'
          : 'Échec serveur : $e');
    }
  }

  /// Vérifie et synchronise les dépendances Flutter avec la toolchain Shorebird.
  /// Prévient l'incompatibilité semantics.dart / sky_engine quand le Flutter système
  /// est différent du Flutter Shorebird.
  Future<void> _ensureFlutterPackagesAligned() async {
    final pkgConfigFile = File(p.join(project.dir.path, '.dart_tool', 'package_config.json'));
    bool needsPubGet = true;
    if (pkgConfigFile.existsSync()) {
      try {
        final content = pkgConfigFile.readAsStringSync();
        if (content.contains(toolchain.flutterDir)) {
          needsPubGet = false;
        }
      } catch (_) {}
    }
    if (needsPubGet) {
      out.writeln('  - Synchronisation automatique des dépendances avec le SDK Flutter Shorebird (flutter pub get)...');
      await _run(toolchain.flutter, ['pub', 'get']);
    }
  }

  Future<void> _run(String exe, List<String> args,
      {Map<String, String>? env}) async {
    final flutterBin = p.join(toolchain.flutterDir, 'bin');
    final currentPath = Platform.environment['PATH'] ?? '';
    final mergedEnv = <String, String>{
      ...?env,
      'FLUTTER_ROOT': toolchain.flutterDir,
      'PATH': '$flutterBin:$currentPath',
    };
    final proc = await Process.start(exe, args,
        workingDirectory: project.dir.path,
        environment: mergedEnv,
        mode: ProcessStartMode.inheritStdio);
    final code = await proc.exitCode;
    if (code != 0) {
      throw CliException('Commande échouée ($code) : $exe ${args.join(' ')}');
    }
  }
}

/// Formate la réponse JSON du serveur OTA en un reçu lisible dans le terminal.
/// Si [jsonOutput] vaut `true` ou si la chaîne n'est pas un objet JSON, retourne [rawBody] tel quel.
String formatOtaReceipt(String rawBody, {bool jsonOutput = false}) {
  if (jsonOutput) return rawBody;
  final trimmed = rawBody.trim();
  if (!trimmed.startsWith('{')) return rawBody;

  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map<String, dynamic>) return rawBody;

    final isPatch = decoded.containsKey('patchNumber') ||
        decoded.containsKey('diffArtifactPath') ||
        decoded.containsKey('targetSha256Hash');

    final buf = StringBuffer();
    const border = '  ┌──────────────────────────────────────────────────────────────────────────';
    const divider = '  ├──────────────────────────────────────────────────────────────────────────';
    const bottom = '  └──────────────────────────────────────────────────────────────────────────';

    buf.writeln(border);
    if (isPatch) {
      final patchNum = decoded['patchNumber'] ?? '?';
      final id = decoded['id'] ?? '-';
      final appId = decoded['appId'] ?? '-';
      final version = decoded['releaseVersion'] ?? '-';
      final platform = decoded['platform'] ?? '-';
      final arch = decoded['arch'] ?? 'aarch64';
      final channel = decoded['channel'] ?? '-';
      final status = decoded['status'] ?? '-';
      final rollout = decoded['rolloutPercentage'] ?? 100;
      final diffBytes = decoded['diffSizeBytes'] as int?;
      final targetHash = decoded['targetSha256Hash'] as String?;
      final signature = decoded['hashSignature'] as String?;
      final symbolsPath = decoded['symbolsArtifactPath'] as String?;
      final symbolsHash = decoded['symbolsSha256Hash'] as String?;
      final createdBy = decoded['createdBy'] ?? '-';
      final approvedBy = decoded['approvedBy'];
      final createdAt = decoded['createdAt'] ?? '-';

      buf.writeln('  │ 🚀 REÇU DE PUBLICATION PATCH OTA #$patchNum');
      buf.writeln(divider);
      buf.writeln('  │ ID Patch (UUID)     : $id');
      buf.writeln('  │ Application & Version: $appId • v$version');
      buf.writeln('  │ Cible & Canal       : $platform ($arch) • Canal \'$channel\'');
      buf.writeln('  │ Statut & Rollout    : $status (Déploiement : $rollout%)');
      if (diffBytes != null) {
        buf.writeln('  │ Taille Différentiel : ${_formatBytes(diffBytes)} ($diffBytes octets)');
      }
      if (targetHash != null && targetHash.isNotEmpty) {
        buf.writeln('  │ SHA-256 Binaire     : $targetHash');
      }
      if (signature != null && signature.isNotEmpty) {
        buf.writeln('  │ Signature Vault RSA : ${_shortHash(signature, 28)} (Scellée)');
      } else {
        buf.writeln('  │ Signature Vault RSA : En attente d\'approbation Maker-Checker (4 yeux)');
      }
      if (symbolsPath != null && symbolsPath.isNotEmpty) {
        final symName = p.basename(symbolsPath);
        buf.writeln('  │ Symboles (.symbols) : Archivés ($symName • SHA-256 : ${_shortHash(symbolsHash ?? "", 12)})');
      } else {
        buf.writeln('  │ Symboles (.symbols) : Non fournis');
      }
      final author = _maskIdentity(createdBy);
      final approver = approvedBy != null ? _maskIdentity(approvedBy) : null;
      buf.writeln('  │ Auteur / Validation : $author${approver != null ? " (Approuvé par : $approver)" : ""}');
      buf.writeln('  │ Horodatage (UTC)    : $createdAt');
      buf.writeln(divider);
      if (status == 'STAGED') {
        buf.writeln('  │ 💡 Action requise   : Ce patch est en quarantaine STAGED. Un approbateur');
        buf.writeln('  │                       (RSSI / Lead) doit le valider sur le Portail Web.');
      } else if (channel != 'stable') {
        buf.writeln('  │ 💡 Promouvoir       : tk-ota-push promote --patch-id $id --to-channel stable');
      }
      if (symbolsPath != null && symbolsPath.isNotEmpty) {
        buf.writeln('  │ 💡 Téléch. symboles : tk-ota-push symbols --patch-id $id');
      }
    } else {
      final id = decoded['id'] ?? '-';
      final tenant = decoded['tenantId'] ?? '-';
      final appId = decoded['appId'] ?? '-';
      final version = decoded['releaseVersion'] ?? '-';
      final platform = decoded['platform'] ?? '-';
      final arch = decoded['arch'] ?? 'aarch64';
      final status = decoded['status'] ?? '-';
      final artifactPath = decoded['baseArtifactPath'] ?? '-';
      final baseHash = decoded['baseSha256Hash'] as String?;
      final lockHash = decoded['pubspecLockHash'] as String?;
      final assetsHash = decoded['assetsManifestHash'] as String?;
      final symbolsPath = decoded['symbolsArtifactPath'] as String?;
      final symbolsHash = decoded['symbolsSha256Hash'] as String?;
      final createdAt = decoded['createdAt'] ?? '-';

      buf.writeln('  │ 📦 REÇU DE VERROUILLAGE RELEASE (COFFRE-FORT OTA)');
      buf.writeln(divider);
      buf.writeln('  │ ID Release (UUID)   : $id');
      buf.writeln('  │ Application / Tenant: $appId ($tenant)');
      buf.writeln('  │ Version & Cible     : v$version • $platform ($arch)');
      buf.writeln('  │ Statut              : $status');
      final binName = p.basename(artifactPath);
      buf.writeln('  │ Binaire Référence   : $binName (Scellé)');
      if (baseHash != null && baseHash.isNotEmpty) {
        buf.writeln('  │ SHA-256 Binaire     : $baseHash');
      }
      if (lockHash != null && lockHash.isNotEmpty) {
        buf.writeln('  │ Garde-Fou Natif     : ${_shortHash(lockHash, 24)} (pubspec.lock)');
      }
      if (assetsHash != null && assetsHash.isNotEmpty) {
        buf.writeln('  │ Garde-Fou Assets    : ${_shortHash(assetsHash, 24)} (AssetManifest)');
      }
      if (symbolsPath != null && symbolsPath.isNotEmpty) {
        final symName = p.basename(symbolsPath);
        buf.writeln('  │ Symboles (.symbols) : Archivés ($symName • SHA-256 : ${_shortHash(symbolsHash ?? "", 12)})');
      } else {
        buf.writeln('  │ Symboles (.symbols) : Non fournis');
      }
      buf.writeln('  │ Horodatage (UTC)    : $createdAt');
    }
    buf.write(bottom);
    return buf.toString();
  } catch (_) {
    return rawBody;
  }
}

String _maskIdentity(dynamic identity) {
  if (identity == null) return '-';
  final s = identity.toString().trim();
  if (s.isEmpty || s == '-') return '-';
  if (s.contains('@')) {
    final parts = s.split('@');
    final user = parts[0];
    final domain = parts.sublist(1).join('@');
    if (user.length <= 2) {
      return '${user[0]}***@$domain';
    }
    return '${user.substring(0, 2)}***@$domain';
  }
  if (s.length <= 3) return '$s***';
  return '${s.substring(0, 2)}***${s.substring(s.length - 1)}';
}

String _shortHash(String value, int maxLen) {
  if (value.length <= maxLen) return value;
  return '${value.substring(0, maxLen)}...';
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024.0;
  if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
  final mb = kb / 1024.0;
  return '${mb.toStringAsFixed(2)} MB';
}

/// Options communes aux sous-commandes.
void addCommonOptions(ArgParser parser) {
  parser
    ..addOption('platform',
        abbr: 'p',
        allowed: ['android', 'ios', 'all'],
        defaultsTo: 'all',
        help: 'Plateforme ciblée.')
    ..addOption('arch',
        abbr: 'a',
        allowed: ['aarch64', 'arm', 'all'],
        defaultsTo: 'all',
        help: 'Architecture ciblée (aarch64 pour 64-bits, arm pour 32-bits, all pour les deux).')
    ..addOption('channel',
        abbr: 'c', help: 'Canal (stable, staging, beta - défaut: lu dans shorebird.yaml ou stable).')
    ..addFlag('obfuscate',
        defaultsTo: true,
        help: 'Compile avec --obfuscate --split-debug-info et archive les fichiers .symbols.')
    ..addOption('split-debug-info',
        help: 'Dossier des fichiers .symbols (défaut : build/ota_symbols/<version>).')
    ..addFlag('json',
        negatable: false,
        help: 'Affiche la réponse brute en JSON (utile pour les scripts CI/CD).')
    ..addOption('server',
        help: 'URL du serveur OTA (défaut : lu dans shorebird.yaml ou \$OTA_SERVER_URL ou https://tkushpatch.app).')
    ..addOption('tenant-id',
        help: 'Identifiant du Tenant (défaut : lu dans shorebird.yaml ou session active).')
    ..addOption('app-id', help: "app_id (défaut : celui de shorebird.yaml).")
    ..addOption('project', defaultsTo: '.', help: 'Dossier du projet Flutter.')
    // Options avancées de génération Flutter (Flavors, Environnements, Target, Defines, Artifacts)
    ..addOption('env',
        abbr: 'e',
        help: 'Environnement applicatif (ex: dev, staging, prod, uat).')
    ..addOption('flavor',
        help: 'Build flavor Flutter / Gradle / Xcode (ex: dev, staging, prod).')
    ..addOption('target',
        abbr: 't',
        help: 'Point d\'entrée Dart spécifique (ex: lib/main_dev.dart).')
    ..addMultiOption('dart-define',
        help: 'Variables d\'environnement Dart au format CLE=VALEUR (répétable).')
    ..addMultiOption('dart-define-from-file',
        help: 'Fichier de variables Dart .json ou .env (répétable).')
    ..addOption('artifact',
        allowed: ['apk', 'aab', 'ipa', 'ios'],
        defaultsTo: 'apk',
        help: 'Type d\'artefact à générer (apk ou aab pour Android, ipa ou ios pour iOS).')
    ..addOption('export-method',
        allowed: ['ad-hoc', 'app-store', 'enterprise', 'development'],
        help: 'Méthode d\'exportation IPA pour iOS (ad-hoc, app-store, etc.).')
    ..addOption('export-options-plist',
        help: 'Chemin vers un fichier ExportOptions.plist personnalisé pour iOS.')
    ..addOption('build-name',
        help: 'Nom de version Flutter alternatif (override x.y.z du pubspec.yaml).')
    ..addOption('build-number',
        help: 'Numéro de build Flutter alternatif (override +build du pubspec.yaml).');
}
