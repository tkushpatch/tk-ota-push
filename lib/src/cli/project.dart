import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

/// Projet Flutter ciblé (dossier courant par défaut).
class FlutterProject {
  FlutterProject(this.dir);

  final Directory dir;

  File get pubspec => File(p.join(dir.path, 'pubspec.yaml'));
  File get pubspecLock => File(p.join(dir.path, 'pubspec.lock'));
  File get shorebirdYaml => File(p.join(dir.path, 'shorebird.yaml'));

  bool get isValid => pubspec.existsSync();

  /// Version complète `1.0.0+1` lue dans `pubspec.yaml`.
  String get version {
    final yaml = loadYaml(pubspec.readAsStringSync()) as YamlMap;
    return '${yaml['version']}'.trim();
  }

  /// `app_id` lu dans `shorebird.yaml`.
  String? get appId => appIdForEnvironment(null);

  /// `app_id` résolu dans `shorebird.yaml` selon le flavor donné.
  String? appIdForFlavor(String? flavor) => appIdForEnvironment(flavor);

  /// `app_id` résolu dans `shorebird.yaml` selon l'environnement ou le flavor donné :
  /// inspecte `environments.<env>`, puis `flavors.<env>`, puis le champ `app_id` racine.
  String? appIdForEnvironment(String? env) {
    if (!shorebirdYaml.existsSync()) return null;
    final yaml = loadYaml(shorebirdYaml.readAsStringSync());
    if (yaml is! YamlMap) return null;

    if (env != null && env.isNotEmpty) {
      // 1. Chercher dans environments:
      if (yaml['environments'] is YamlMap) {
        final envMap = yaml['environments'] as YamlMap;
        final envAppId = envMap[env] as String?;
        if (envAppId != null && envAppId.trim().isNotEmpty) {
          return envAppId.trim();
        }
      }
      // 2. Chercher dans flavors:
      if (yaml['flavors'] is YamlMap) {
        final flavorMap = yaml['flavors'] as YamlMap;
        final flavorAppId = flavorMap[env] as String?;
        if (flavorAppId != null && flavorAppId.trim().isNotEmpty) {
          return flavorAppId.trim();
        }
      }
    }

    final defaultAppId = yaml['app_id'] as String?;
    return (defaultAppId != null && defaultAppId.trim().isNotEmpty) ? defaultAppId.trim() : null;
  }

  /// Déduit le nom d'environnement actif en combinant :
  /// 1. Paramètre explicite `environment` (ou `--env`)
  /// 2. Paramètre `flavor` (ex: dev, prod, staging)
  /// 3. `--dart-define ENV=...` ou `ENVIRONMENT=...`
  /// 4. `--target` (ex: `lib/main_dev.dart` -> `dev`)
  /// 5. Fichier `--dart-define-from-file` (ex: `env/dev.json` -> `dev`)
  String? deduceEnvironmentName({
    String? environment,
    String? flavor,
    String? target,
    List<String> dartDefines = const [],
    List<String> dartDefineFiles = const [],
  }) {
    if (environment != null && environment.trim().isNotEmpty) {
      return environment.trim().toLowerCase();
    }
    if (flavor != null && flavor.trim().isNotEmpty) {
      return flavor.trim().toLowerCase();
    }
    for (final def in dartDefines) {
      final parts = def.split('=');
      if (parts.length >= 2) {
        final key = parts[0].trim().toUpperCase();
        if (key == 'ENV' || key == 'ENVIRONMENT' || key == 'FLAVOR') {
          final val = parts.sublist(1).join('=').trim().toLowerCase();
          if (val.isNotEmpty) return val;
        }
      }
    }
    if (target != null && target.trim().isNotEmpty) {
      final base = p.basenameWithoutExtension(target);
      final match = RegExp(r'^main[_-]([a-zA-Z0-9]+)$').firstMatch(base);
      if (match != null) {
        return match.group(1)!.toLowerCase();
      }
    }
    for (final rawPath in dartDefineFiles) {
      final base = p.basenameWithoutExtension(rawPath).toLowerCase();
      if (base.startsWith('.env.')) {
        return base.replaceFirst('.env.', '');
      }
      if (base != 'env' && base != 'config' && base != 'default') {
        return base;
      }
    }
    return null;
  }

  /// Extrait l'app_id depuis les variables --dart-define passées en ligne de commande.
  String? _extractAppIdFromDartDefines(List<String> dartDefines) {
    for (final def in dartDefines) {
      final parts = def.split('=');
      if (parts.length >= 2) {
        final key = parts[0].trim().toUpperCase();
        final val = parts.sublist(1).join('=').trim();
        if ((key == 'APP_ID' || key == 'SHOREBIRD_APP_ID' || key == 'APPLICATION_ID' || key == 'OTA_APP_ID') &&
            val.isNotEmpty) {
          return val;
        }
      }
    }
    return null;
  }

  /// Extrait l'app_id depuis les fichiers injectés via --dart-define-from-file (JSON, YAML ou .env).
  String? _extractAppIdFromDefineFiles(List<String> defineFiles) {
    for (final rawPath in defineFiles) {
      final file = File(p.isAbsolute(rawPath) ? rawPath : p.join(dir.path, rawPath));
      if (!file.existsSync()) continue;
      final content = file.readAsStringSync().trim();
      final extracted = _parseAppIdFromContent(content);
      if (extracted != null && extracted.isNotEmpty) {
        return extracted;
      }
    }
    return null;
  }

  /// Parse un contenu JSON/YAML/.env à la recherche de clés identifiant l'application.
  String? _parseAppIdFromContent(String content) {
    try {
      final parsed = loadYaml(content);
      if (parsed is YamlMap || parsed is Map) {
        final map = parsed as Map;
        for (final k in [
          'APP_ID',
          'app_id',
          'APPLICATION_ID',
          'application_id',
          'shorebird_app_id',
          'SHOREBIRD_APP_ID',
          'OTA_APP_ID'
        ]) {
          final val = map[k];
          if (val != null && '$val'.trim().isNotEmpty) {
            return '$val'.trim();
          }
        }
      }
    } catch (_) {}

    for (final line in content.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.startsWith('#') || !trimmed.contains('=')) continue;
      final parts = trimmed.split('=');
      final key = parts[0].trim().toUpperCase();
      final val = parts.sublist(1).join('=').trim().replaceAll(RegExp(r'''^["']|["']$'''), '');
      if ((key == 'APP_ID' || key == 'APPLICATION_ID' || key == 'SHOREBIRD_APP_ID' || key == 'OTA_APP_ID') &&
          val.isNotEmpty) {
        return val;
      }
    }
    return null;
  }

  /// Cherche un fichier d'environnement standard associé à l'environnement donné (ex: env/dev.json, .env.dev).
  String? _extractAppIdFromProjectEnvFiles(String? envName) {
    if (envName == null || envName.isEmpty) return null;
    final candidates = [
      p.join(dir.path, 'env', '$envName.json'),
      p.join(dir.path, 'config', '$envName.json'),
      p.join(dir.path, '.env.$envName'),
      p.join(dir.path, 'env', '.env.$envName'),
      p.join(dir.path, 'environments', '$envName.json'),
    ];
    for (final c in candidates) {
      final file = File(c);
      if (file.existsSync()) {
        final parsed = _parseAppIdFromContent(file.readAsStringSync());
        if (parsed != null && parsed.isNotEmpty) {
          return parsed;
        }
      }
    }
    return null;
  }

  /// Détecte automatiquement l'identifiant natif (applicationId Android ou PRODUCT_BUNDLE_IDENTIFIER iOS).
  String? detectNativeAppId({String? platform, String? flavor, String? environment}) {
    final targetVariant = flavor ?? environment;
    final targetPlatform = platform?.toLowerCase() ?? 'android';
    if (targetPlatform == 'ios') {
      final iosId = _detectIosBundleId(flavor: targetVariant);
      if (iosId != null && iosId.isNotEmpty) return iosId;
    }

    // Android par défaut ou si la plateforme cible est Android
    final androidId = _detectAndroidApplicationId(flavor: targetVariant);
    if (androidId != null && androidId.isNotEmpty) return androidId;

    if (targetPlatform != 'ios') {
      final iosFallback = _detectIosBundleId(flavor: targetVariant);
      if (iosFallback != null && iosFallback.isNotEmpty) return iosFallback;
    }
    return null;
  }

  String? _detectAndroidApplicationId({String? flavor}) {
    // 1. Chercher dans android/app/build.gradle.kts ou android/app/build.gradle
    final ktsFile = File(p.join(dir.path, 'android', 'app', 'build.gradle.kts'));
    final groovyFile = File(p.join(dir.path, 'android', 'app', 'build.gradle'));
    final gradleFile = ktsFile.existsSync() ? ktsFile : (groovyFile.existsSync() ? groovyFile : null);

    if (gradleFile != null) {
      final content = gradleFile.readAsStringSync();

      // Extraction du applicationId ou namespace de base
      String? baseAppId;
      final appIdMatch = RegExp(r'applicationId\s*=?\s*["'']([^"'']+)["'']').firstMatch(content);
      if (appIdMatch != null) {
        baseAppId = appIdMatch.group(1)?.trim();
      } else {
        final nsMatch = RegExp(r'namespace\s*=?\s*["'']([^"'']+)["'']').firstMatch(content);
        if (nsMatch != null) {
          baseAppId = nsMatch.group(1)?.trim();
        }
      }

      if (flavor != null && flavor.isNotEmpty) {
        // Recherche dans productFlavors OU dans buildTypes
        final variantPattern = RegExp(
          '(?:create\\(["\']$flavor["\']\\)|$flavor)\\s*\\{([^}]+)\\}',
          multiLine: true,
          caseSensitive: false,
        );
        final variantMatch = variantPattern.firstMatch(content);
        if (variantMatch != null) {
          final block = variantMatch.group(1) ?? '';
          final specificAppId = RegExp(r'applicationId\s*=?\s*["'']([^"'']+)["'']').firstMatch(block);
          if (specificAppId != null) {
            return specificAppId.group(1)?.trim();
          }
          final suffixMatch = RegExp(r'applicationIdSuffix\s*=?\s*["'']([^"'']+)["'']').firstMatch(block);
          if (suffixMatch != null && baseAppId != null) {
            return '$baseAppId${suffixMatch.group(1)?.trim()}';
          }
        }
      }

      if (baseAppId != null && baseAppId.isNotEmpty) {
        return baseAppId;
      }
    }

    // 2. Fallback: AndroidManifest.xml
    final manifest = File(p.join(dir.path, 'android', 'app', 'src', 'main', 'AndroidManifest.xml'));
    if (manifest.existsSync()) {
      final content = manifest.readAsStringSync();
      final pkgMatch = RegExp(r'package\s*=\s*["'']([^"'']+)["'']').firstMatch(content);
      if (pkgMatch != null) {
        final pkg = pkgMatch.group(1)?.trim();
        if (pkg != null && pkg.isNotEmpty) return pkg;
      }
    }

    return null;
  }

  String? _detectIosBundleId({String? flavor}) {
    // 1. Chercher dans ios/Runner.xcodeproj/project.pbxproj par blocs XCBuildConfiguration
    final pbxproj = File(p.join(dir.path, 'ios', 'Runner.xcodeproj', 'project.pbxproj'));
    if (pbxproj.existsSync()) {
      final content = pbxproj.readAsStringSync();
      final configPattern = RegExp(
        r'isa\s*=\s*XCBuildConfiguration;\s*buildSettings\s*=\s*\{([\s\S]*?)\};\s*name\s*=\s*"?([^";\r\n]+)"?;',
      );
      final configs = <String, String>{};
      for (final m in configPattern.allMatches(content)) {
        final settings = m.group(1) ?? '';
        final configName = (m.group(2) ?? '').trim();
        // Ignorer les targets de tests unitaires / UI
        if (settings.contains('TEST_HOST') || settings.contains('BUNDLE_LOADER')) {
          continue;
        }
        final idMatch = RegExp(r'PRODUCT_BUNDLE_IDENTIFIER\s*=\s*"?([^";\r\n]+)"?;').firstMatch(settings);
        final id = idMatch?.group(1)?.trim();
        if (id != null &&
            id.isNotEmpty &&
            !id.contains(r'$(') &&
            !id.endsWith('Tests') &&
            !id.contains('RunnerTests')) {
          configs[configName] = id;
        }
      }

      if (configs.isNotEmpty) {
        if (flavor != null && flavor.isNotEmpty) {
          final f = flavor.toLowerCase();
          // Priorité : Release-<flavor>, puis Profile-<flavor>, Debug-<flavor>, ou <flavor> exact
          for (final targetName in ['release-$f', 'profile-$f', 'debug-$f', f]) {
            for (final entry in configs.entries) {
              if (entry.key.toLowerCase() == targetName) {
                return entry.value;
              }
            }
          }
          // Repli secondaire : nom de config ou Bundle ID contenant le flavor
          for (final entry in configs.entries) {
            if (entry.key.toLowerCase().contains(f) || entry.value.toLowerCase().contains(f)) {
              return entry.value;
            }
          }
        }
        // Sans flavor : privilégier la configuration Release
        for (final entry in configs.entries) {
          if (entry.key.toLowerCase() == 'release') {
            return entry.value;
          }
        }
        return configs.values.first;
      }

      // Fallback ligne par ligne si le pbxproj ne suit pas le format XCBuildConfiguration standard
      final lines = pbxproj.readAsLinesSync();
      final candidates = <String>[];
      for (final line in lines) {
        if (!line.contains('PRODUCT_BUNDLE_IDENTIFIER')) continue;
        if (line.contains('RunnerTests') || line.contains('Tests')) continue;
        final match = RegExp(r'PRODUCT_BUNDLE_IDENTIFIER\s*=\s*"?([^";]+)"?;').firstMatch(line);
        if (match != null) {
          final id = match.group(1)?.trim();
          if (id != null && id.isNotEmpty && !id.contains(r'$(')) {
            candidates.add(id);
          }
        }
      }

      if (flavor != null && flavor.isNotEmpty) {
        final flavorMatch = candidates.where((c) => c.toLowerCase().contains(flavor.toLowerCase()));
        if (flavorMatch.isNotEmpty) return flavorMatch.first;
      }
      if (candidates.isNotEmpty) return candidates.first;
    }

    // 2. Fallback: ios/Runner/Info.plist
    final plist = File(p.join(dir.path, 'ios', 'Runner', 'Info.plist'));
    if (plist.existsSync()) {
      final content = plist.readAsStringSync();
      final match = RegExp(r'<key>CFBundleIdentifier<\/key>\s*<string>([^<]+)<\/string>').firstMatch(content);
      if (match != null) {
        final id = match.group(1)?.trim();
        if (id != null && id.isNotEmpty && !id.startsWith(r'$(')) {
          return id;
        }
      }
    }

    return null;
  }

  /// Résolution en cascade complète de l'app_id :
  /// 1. Flag CLI explicite (`--app-id`)
  /// 2. Injection directe via `--dart-define` (APP_ID=..., SHOREBIRD_APP_ID=...)
  /// 3. Injection directe via `--dart-define-from-file` (ex: `env/dev.json` contenant `APP_ID`)
  /// 4. Déduction de l'environnement actif (via `--env`, `--flavor`, `--target`, ou `--dart-define ENV=...`)
  /// 5. Mapping `shorebird.yaml` (`environments.<env>` ou `flavors.<flavor>`)
  /// 6. Fichiers locaux du projet associés à l'environnement (`env/<env>.json`, `.env.<env>`)
  /// 7. Champ racine dans `shorebird.yaml` (`app_id`)
  /// 8. Variable d'environnement système (`$OTA_APP_ID`, `$APP_ID`)
  /// 9. Détection native automatique (Android `build.gradle` productFlavors/buildTypes ou iOS `project.pbxproj`)
  String? resolveEffectiveAppId({
    String? platform,
    String? flavor,
    String? environment,
    String? target,
    List<String> dartDefines = const [],
    List<String> dartDefineFiles = const [],
    String? explicitAppId,
  }) {
    // 1. Flag CLI explicite
    if (explicitAppId != null && explicitAppId.trim().isNotEmpty) {
      return explicitAppId.trim();
    }

    // 2. Définition explicite dans --dart-define (ex: APP_ID=com.monapp.dev)
    final defineAppId = _extractAppIdFromDartDefines(dartDefines);
    if (defineAppId != null && defineAppId.isNotEmpty) {
      return defineAppId;
    }

    // 3. Définition explicite dans --dart-define-from-file (ex: env/dev.json)
    final fileAppId = _extractAppIdFromDefineFiles(dartDefineFiles);
    if (fileAppId != null && fileAppId.isNotEmpty) {
      return fileAppId;
    }

    // 4. Déduction du nom d'environnement actif
    final envName = deduceEnvironmentName(
      environment: environment,
      flavor: flavor,
      target: target,
      dartDefines: dartDefines,
      dartDefineFiles: dartDefineFiles,
    );

    // 5. Mapping shorebird.yaml (environments: ou flavors:)
    final yamlId = appIdForEnvironment(envName);
    if (yamlId != null && yamlId.isNotEmpty) {
      return yamlId;
    }

    // 6. Fichiers d'environnement du projet (ex: env/dev.json, .env.staging)
    final projectEnvId = _extractAppIdFromProjectEnvFiles(envName);
    if (projectEnvId != null && projectEnvId.isNotEmpty) {
      return projectEnvId;
    }

    // 7. Variable d'environnement système
    final envId = Platform.environment['OTA_APP_ID'] ?? Platform.environment['APP_ID'];
    if (envId != null && envId.trim().isNotEmpty) {
      return envId.trim();
    }

    // 8. Détection native automatique (Android build.gradle / iOS project.pbxproj)
    return detectNativeAppId(platform: platform, flavor: flavor, environment: envName);
  }

  /// S'assure que `shorebird.yaml` contient l'app_id effectif pour que le moteur
  /// runtime C++/Rust puisse l'embarquer dans les assets de l'application.
  void ensureShorebirdYamlAppId(String effectiveAppId) {
    final cleanId = effectiveAppId.trim();
    if (cleanId.isEmpty) return;
    if (!shorebirdYaml.existsSync()) {
      shorebirdYaml.writeAsStringSync('app_id: "$cleanId"\n');
      return;
    }
    final content = shorebirdYaml.readAsStringSync();
    final rootAppIdRe = RegExp(r'^app_id:\s*.*$', multiLine: true);
    if (rootAppIdRe.hasMatch(content)) {
      final updated = content.replaceFirst(rootAppIdRe, 'app_id: "$cleanId"');
      if (updated != content) {
        shorebirdYaml.writeAsStringSync(updated);
      }
      return;
    }
    shorebirdYaml.writeAsStringSync('app_id: "$cleanId"\n$content');
  }

  /// `tenant_id` lu dans `shorebird.yaml` (défaut 'default').
  String? get tenantId {
    if (!shorebirdYaml.existsSync()) return null;
    final yaml = loadYaml(shorebirdYaml.readAsStringSync());
    return yaml is YamlMap ? yaml['tenant_id'] as String? : null;
  }

  /// URL du portail d'administration Web (ex: http://localhost:3000).
  String? get webConsoleUrl {
    if (!shorebirdYaml.existsSync()) return null;
    final yaml = loadYaml(shorebirdYaml.readAsStringSync());
    return yaml is YamlMap ? yaml['web_console_url'] as String? : null;
  }

  /// `base_url` lu dans `shorebird.yaml` (URL du serveur OTA souverain, ex: http://localhost:8080).
  String? get baseUrl {
    if (!shorebirdYaml.existsSync()) return null;
    final yaml = loadYaml(shorebirdYaml.readAsStringSync());
    return yaml is YamlMap ? yaml['base_url'] as String? : null;
  }

  /// `channel` lu dans `shorebird.yaml` (ex: stable, staging, beta).
  String? get channel {
    if (!shorebirdYaml.existsSync()) return null;
    final yaml = loadYaml(shorebirdYaml.readAsStringSync());
    return yaml is YamlMap ? yaml['channel'] as String? : null;
  }

  /// Clé publique de signature du patch configurée dans `shorebird.yaml`.
  String? get patchPublicKey {
    if (!shorebirdYaml.existsSync()) return null;
    final yaml = loadYaml(shorebirdYaml.readAsStringSync());
    return yaml is YamlMap ? yaml['patch_public_key'] as String? : null;
  }

  /// Codes pays par défaut configurés dans `shorebird.yaml` (section `geo.default_countries` ou `rollout.countries`).
  List<String>? get defaultCountries {
    if (!shorebirdYaml.existsSync()) return null;
    final yaml = loadYaml(shorebirdYaml.readAsStringSync());
    if (yaml is! YamlMap) return null;
    final geo = yaml['geo'] ?? yaml['rollout'];
    if (geo is YamlMap) {
      final countries = geo['default_countries'] ?? geo['countries'];
      if (countries is YamlList) {
        return countries
            .map((e) => '$e'.trim().toUpperCase())
            .where((e) => e.isNotEmpty)
            .toList();
      } else if (countries is String) {
        return countries
            .split(',')
            .map((e) => e.trim().toUpperCase())
            .where((e) => e.isNotEmpty)
            .toList();
      }
    }
    return null;
  }

  void writeVersion(String newVersion) {
    final content = pubspec.readAsStringSync().replaceFirst(
          RegExp(r'^version:.*$', multiLine: true),
          'version: $newVersion',
        );
    pubspec.writeAsStringSync(content);
  }

  void writePublicKey(String key) {
    if (!shorebirdYaml.existsSync()) return;
    final lines = shorebirdYaml.readAsLinesSync();
    var found = false;
    final out = lines.map((l) {
      if (l.startsWith('patch_public_key:')) {
        found = true;
        return 'patch_public_key: $key';
      }
      return l;
    }).toList();
    if (!found) out.add('patch_public_key: $key');
    shorebirdYaml.writeAsStringSync('${out.join('\n')}\n');
  }

  /// Calcule de manière déterministe l'empreinte SHA-256 du manifeste d'assets (`flutter_assets` — Défi 10.1).
  ///
  /// Inspecte la section `flutter: assets:` de `pubspec.yaml` ainsi que le contenu SHA-256 trié
  /// de chaque fichier d'asset référencé. Toute addition, suppression ou modification d'un fichier
  /// dans `assets/` modifie immédiatement ce hash.
  String computeAssetsManifestHash() {
    if (!pubspec.existsSync()) return '';
    final yaml = loadYaml(pubspec.readAsStringSync());
    if (yaml is! YamlMap) return '';

    final flutterSection = yaml['flutter'];
    if (flutterSection is! YamlMap) {
      return sha256.convert(utf8.encode('no-flutter-assets')).toString();
    }

    final declaredAssets = <String>[];
    final assetsNode = flutterSection['assets'];
    if (assetsNode is YamlList) {
      for (final item in assetsNode) {
        if (item is String && item.trim().isNotEmpty) {
          declaredAssets.add(item.trim());
        }
      }
    }

    final fileHashes = <String, String>{};
    for (final entry in declaredAssets) {
      final fullPath = p.join(dir.path, entry);
      final entityType = FileSystemEntity.typeSync(fullPath);
      if (entityType == FileSystemEntityType.file) {
        final rel = p.posix.normalize(entry);
        final fileHash =
            sha256.convert(File(fullPath).readAsBytesSync()).toString();
        fileHashes[rel] = fileHash;
      } else if (entityType == FileSystemEntityType.directory) {
        final files = Directory(fullPath)
            .listSync(recursive: true)
            .whereType<File>()
            .toList();
        for (final f in files) {
          final rel = p.posix.joinAll(p.split(p.relative(f.path, from: dir.path)));
          final fileHash = sha256.convert(f.readAsBytesSync()).toString();
          fileHashes[rel] = fileHash;
        }
      } else {
        // Asset déclaré dans pubspec.yaml mais fichier absent sur le disque
        fileHashes[p.posix.normalize(entry)] = 'MISSING';
      }
    }

    final sortedKeys = fileHashes.keys.toList()..sort();
    final canonicalBuffer = StringBuffer()
      ..writeln('declared:${declaredAssets.join(",")}')
      ..writeAll(sortedKeys.map((k) => '$k=${fileHashes[k]}\n'));

    return sha256
        .convert(utf8.encode(canonicalBuffer.toString()))
        .toString();
  }
}

/// Chemins de la toolchain Flutter/Shorebird installée sur la machine.
class Toolchain {
  Toolchain({
    required this.flutter,
    required this.dart,
    required this.engineRevision,
    required this.flutterDir,
  });

  final String flutter;
  final String dart;
  final String engineRevision;
  final String flutterDir;

  String get genSnapshotIos => p.join(flutterDir, 'bin', 'cache', 'artifacts',
      'engine', 'ios-release', 'gen_snapshot_arm64');
  String get analyzeSnapshotIos => p.join(flutterDir, 'bin', 'cache',
      'artifacts', 'engine', 'ios-release', 'analyze_snapshot_arm64');
  String get aotToolsDill => p.join(_home, '.shorebird', 'bin', 'cache',
      'artifacts', 'aot-tools', engineRevision, 'aot-tools.dill');

  static String get _home =>
      Platform.environment['HOME'] ??
      Platform.environment['USERPROFILE'] ??
      '';

  /// Localise le Flutter embarqué par Shorebird (moteur patché).
  static Toolchain? locate() {
    final root = Directory(p.join(_home, '.shorebird', 'bin', 'cache', 'flutter'));
    if (!root.existsSync()) return null;
    final candidates = root.listSync().whereType<Directory>().toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    if (candidates.isEmpty) return null;
    final dir = candidates.first.path;
    final exe = Platform.isWindows ? '.bat' : '';
    final dartExe = Platform.isWindows ? '.exe' : '';
    final engineFile = File(p.join(dir, 'bin', 'internal', 'engine.version'));
    return Toolchain(
      flutterDir: dir,
      flutter: p.join(dir, 'bin', 'flutter$exe'),
      dart: p.join(dir, 'bin', 'cache', 'dart-sdk', 'bin', 'dart$dartExe'),
      engineRevision:
          engineFile.existsSync() ? engineFile.readAsStringSync().trim() : '',
    );
  }
}
