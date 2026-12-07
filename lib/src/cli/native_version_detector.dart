import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Détecteur natif de version (`versionName+versionCode` Android, `CFBundleShortVersionString+CFBundleVersion` iOS).
///
/// Garantit que la version enregistrée côté serveur OTA correspond **toujours** à celle
/// réellement embarquée dans l'artefact natif compilé (même lorsque Xcode ou Gradle surcharge `pubspec.yaml`).
class NativeVersionDetector {
  const NativeVersionDetector();

  /// Combine un `buildName` et un `buildNumber` en chaîne `x.y.z+b`.
  static String formatVersion(String name, String? number) {
    final cleanName = name.trim();
    final cleanNum = number?.trim() ?? '';
    if (cleanNum.isEmpty) return cleanName;
    return '$cleanName+$cleanNum';
  }

  /// Découpe une version `x.y.z+b` en `(name, number)`.
  static (String name, String? number) splitVersion(String raw) {
    final trimmed = raw.trim();
    final plusIdx = trimmed.indexOf('+');
    if (plusIdx == -1) return (trimmed, null);
    final name = trimmed.substring(0, plusIdx).trim();
    final numPart = trimmed.substring(plusIdx + 1).trim();
    return (name, numPart.isEmpty ? null : numPart);
  }

  /// Résout la version avant compilation en combinant :
  /// 1. Overrides CLI `--build-name` / `--build-number`
  /// 2. Valeurs littérales natives Xcode (`project.pbxproj`) ou Gradle (`build.gradle[.kts]`)
  /// 3. Fallback `pubspecVersion`
  String resolvePreBuildVersion({
    required Directory projectDir,
    required String pubspecVersion,
    required String platform,
    String? flavor,
    String? buildNameOverride,
    String? buildNumberOverride,
  }) {
    final (pubName, pubNum) = splitVersion(pubspecVersion);
    String effectiveName = pubName;
    String? effectiveNum = pubNum;

    if (platform == 'ios') {
      final iosVer = detectIosPbxprojVersion(projectDir, flavor: flavor);
      if (iosVer != null) {
        if (iosVer.$1 != null && iosVer.$1!.isNotEmpty) effectiveName = iosVer.$1!;
        if (iosVer.$2 != null && iosVer.$2!.isNotEmpty) effectiveNum = iosVer.$2!;
      }
    } else if (platform == 'android') {
      final androidVer = detectAndroidGradleVersion(projectDir, flavor: flavor);
      if (androidVer != null) {
        if (androidVer.$1 != null && androidVer.$1!.isNotEmpty) effectiveName = androidVer.$1!;
        if (androidVer.$2 != null && androidVer.$2!.isNotEmpty) effectiveNum = androidVer.$2!;
      }
    }

    if (buildNameOverride != null && buildNameOverride.trim().isNotEmpty) {
      effectiveName = buildNameOverride.trim();
    }
    if (buildNumberOverride != null && buildNumberOverride.trim().isNotEmpty) {
      effectiveNum = buildNumberOverride.trim();
    }

    return formatVersion(effectiveName, effectiveNum);
  }

  /// Lit `MARKETING_VERSION` et `CURRENT_PROJECT_VERSION` dans `ios/Runner.xcodeproj/project.pbxproj`
  /// pour la configuration `Release-<flavor>` (ou `Release`), en ignorant les variables `$(...)` et targets de tests.
  (String? marketingVersion, String? buildNumber)? detectIosPbxprojVersion(
    Directory projectDir, {
    String? flavor,
  }) {
    final pbxproj = File(p.join(projectDir.path, 'ios', 'Runner.xcodeproj', 'project.pbxproj'));
    if (!pbxproj.existsSync()) return null;
    final content = pbxproj.readAsStringSync();

    final blockRe = RegExp(
      r'isa\s*=\s*XCBuildConfiguration\s*;[\s\S]*?buildSettings\s*=\s*\{([\s\S]*?)\};[\s\S]*?name\s*=\s*"?([^";\n]+)"?\s*;',
    );

    final configs = <String, (String?, String?)>{};
    for (final m in blockRe.allMatches(content)) {
      final settings = m.group(1) ?? '';
      final name = (m.group(2) ?? '').trim();
      if (name.isEmpty) continue;
      if (settings.contains('TEST_HOST') || settings.contains('BUNDLE_LOADER')) continue;

      final mv = _extractPbxSetting(settings, 'MARKETING_VERSION');
      final cv = _extractPbxSetting(settings, 'CURRENT_PROJECT_VERSION');
      if (mv != null || cv != null) {
        configs[name] = (mv, cv);
      }
    }
    if (configs.isEmpty) return null;

    if (flavor != null && flavor.trim().isNotEmpty) {
      final fl = flavor.trim().toLowerCase();
      for (final prefix in ['release-$fl', 'release $fl', 'profile-$fl', 'debug-$fl', fl]) {
        for (final entry in configs.entries) {
          if (entry.key.toLowerCase() == prefix) {
            return entry.value;
          }
        }
      }
    }

    for (final key in ['Release', 'Profile', 'Debug']) {
      if (configs.containsKey(key)) return configs[key];
    }
    return null;
  }

  String? _extractPbxSetting(String settings, String key) {
    final match = RegExp('$key\\s*=\\s*"?([^";\\n]+)"?\\s*;').firstMatch(settings);
    if (match == null) return null;
    final val = match.group(1)!.trim();
    if (val.isEmpty || val.contains(r'$(') || val.contains(r'${')) return null;
    return val;
  }

  /// Lit `versionName` et `versionCode` littéraux dans `android/app/build.gradle(.kts)`
  /// (y compris dans `productFlavors` si un flavor est actif).
  (String? versionName, String? versionCode)? detectAndroidGradleVersion(
    Directory projectDir, {
    String? flavor,
  }) {
    final candidates = [
      File(p.join(projectDir.path, 'android', 'app', 'build.gradle.kts')),
      File(p.join(projectDir.path, 'android', 'app', 'build.gradle')),
    ];
    final gradle = candidates.firstWhere((f) => f.existsSync(), orElse: () => File(''));
    if (!gradle.existsSync()) return null;
    final content = gradle.readAsStringSync();

    String? vName;
    String? vCode;

    // 1. Valeurs par défaut (defaultConfig)
    final defaultNameMatch = RegExp(r'''versionName\s*(?:=|\s)\s*["']([^"'\n$]+)["']''').firstMatch(content);
    if (defaultNameMatch != null) vName = defaultNameMatch.group(1)!.trim();
    final defaultCodeMatch = RegExp(r'versionCode\s*(?:=|\s)\s*(\d+)\b').firstMatch(content);
    if (defaultCodeMatch != null) vCode = defaultCodeMatch.group(1)!.trim();

    // 2. Surcharge spécifique au flavor dans productFlavors { <flavor> { ... } }
    if (flavor != null && flavor.trim().isNotEmpty) {
      final flEsc = RegExp.escape(flavor.trim());
      final flavorBlockRe = RegExp(
        '(?:create\\(["\']$flEsc["\']\\)|$flEsc)\\s*\\{([\\s\\S]*?)\\}',
        caseSensitive: false,
      );
      final fm = flavorBlockRe.firstMatch(content);
      if (fm != null) {
        final block = fm.group(1) ?? '';
        final fn = RegExp(r'''versionName\s*(?:=|\s)\s*["']([^"'\n$]+)["']''').firstMatch(block);
        if (fn != null) vName = fn.group(1)!.trim();
        final fc = RegExp(r'versionCode\s*(?:=|\s)\s*(\d+)\b').firstMatch(block);
        if (fc != null) vCode = fc.group(1)!.trim();
      }
    }

    if (vName == null && vCode == null) return null;
    return (vName, vCode);
  }

  /// Lit la version réelle embarquée dans un bundle iOS compilé (`Runner.app/Info.plist`).
  /// Utilise `/usr/libexec/PlistBuddy` sur macOS (supporte plist binaire et XML), avec repli parser XML.
  String? detectVersionFromIosApp(Directory appDir) {
    final plist = File(p.join(appDir.path, 'Info.plist'));
    if (!plist.existsSync()) return null;

    String? shortVersion;
    String? buildVersion;

    if (Platform.isMacOS && File('/usr/libexec/PlistBuddy').existsSync()) {
      final rShort = Process.runSync('/usr/libexec/PlistBuddy', [
        '-c',
        'Print :CFBundleShortVersionString',
        plist.path,
      ]);
      if (rShort.exitCode == 0) {
        shortVersion = (rShort.stdout as String).trim();
      }
      final rBuild = Process.runSync('/usr/libexec/PlistBuddy', [
        '-c',
        'Print :CFBundleVersion',
        plist.path,
      ]);
      if (rBuild.exitCode == 0) {
        buildVersion = (rBuild.stdout as String).trim();
      }
    }

    // Repli XML (utile hors macOS ou pour les tests unitaires avec plist XML)
    if (shortVersion == null || shortVersion.isEmpty) {
      try {
        final text = plist.readAsStringSync();
        shortVersion = _extractXmlPlistString(text, 'CFBundleShortVersionString');
        buildVersion ??= _extractXmlPlistString(text, 'CFBundleVersion');
      } catch (_) {}
    }

    if (shortVersion == null || shortVersion.isEmpty) return null;
    if (shortVersion.contains(r'$(') || (buildVersion != null && buildVersion.contains(r'$('))) {
      return null;
    }
    return formatVersion(shortVersion, buildVersion);
  }

  String? _extractXmlPlistString(String xml, String key) {
    final re = RegExp(
      '<key>${RegExp.escape(key)}</key>\\s*<string>([^<]+)</string>',
      multiLine: true,
    );
    return re.firstMatch(xml)?.group(1)?.trim();
  }

  /// Lit la version réelle produite par Gradle dans `build/app/` :
  /// - Pour un build APK (`artifact != 'aab'`) : `output-metadata.json` puis `AndroidManifest.xml` fusionné.
  /// - Pour un build AAB (`artifact == 'aab'`) : ignore `output-metadata.json` (qui appartient aux anciens
  ///   builds APK et n'est pas généré par `flutter build appbundle`) et lit directement `AndroidManifest.xml`
  ///   fusionné (`merged_manifests` / `packaged_manifests`).
  String? detectVersionFromAndroidBuild(
    Directory projectDir, {
    String? flavor,
    String? artifact,
  }) {
    final buildApp = Directory(p.join(projectDir.path, 'build', 'app'));
    if (!buildApp.existsSync()) return null;

    final isAab = artifact?.trim().toLowerCase() == 'aab';

    // 1. output-metadata.json (source JSON exacte produite par AGP uniquement pour les APK)
    if (!isAab) {
      final outputsDir = Directory(p.join(buildApp.path, 'outputs'));
      if (outputsDir.existsSync()) {
        final metaFiles = outputsDir
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => p.basename(f.path) == 'output-metadata.json')
            .toList();
        final selected = _pickBestBuildFile(metaFiles, flavor: flavor);
        if (selected != null) {
          final parsed = _parseAndroidOutputMetadata(selected);
          if (parsed != null) return parsed;
        }
      }
    }

    // 2. AndroidManifest.xml fusionné (fonctionne pour APK ET AAB)
    final manifestCandidates = <File>[];
    for (final sub in ['merged_manifests', 'packaged_manifests', 'merged_manifest']) {
      final dir = Directory(p.join(buildApp.path, 'intermediates', sub));
      if (dir.existsSync()) {
        manifestCandidates.addAll(
          dir
              .listSync(recursive: true)
              .whereType<File>()
              .where((f) => p.basename(f.path) == 'AndroidManifest.xml'),
        );
      }
    }
    if (manifestCandidates.isNotEmpty) {
      final selected = _pickBestBuildFile(manifestCandidates, flavor: flavor);
      if (selected != null) {
        final parsed = _parseAndroidManifestVersion(selected);
        if (parsed != null) return parsed;
      }
    }

    return null;
  }

  File? _pickBestBuildFile(List<File> files, {String? flavor}) {
    if (files.isEmpty) return null;
    // Exclure les artefacts debug (on ne publie jamais un build debug en OTA release/patch)
    final nonDebug = files.where((f) => !f.path.toLowerCase().contains('debug')).toList();
    if (nonDebug.isEmpty) return null;

    nonDebug.sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    if (flavor != null && flavor.trim().isNotEmpty) {
      final fl = flavor.trim().toLowerCase();
      final flavorRelease = nonDebug
          .where((f) => f.path.toLowerCase().contains(fl) && f.path.toLowerCase().contains('release'))
          .toList();
      if (flavorRelease.isNotEmpty) return flavorRelease.first;
      final flavorAny = nonDebug.where((f) => f.path.toLowerCase().contains(fl)).toList();
      if (flavorAny.isNotEmpty) return flavorAny.first;
      // Ne JAMAIS retomber sur un autre flavor (ex: cmExternalTest au lieu de cmProduction)
      return null;
    }
    final releaseFiles = nonDebug.where((f) => f.path.toLowerCase().contains('release')).toList();
    if (releaseFiles.isNotEmpty) return releaseFiles.first;
    return nonDebug.first;
  }

  String? _parseAndroidOutputMetadata(File file) {
    try {
      final json = jsonDecode(file.readAsStringSync());
      if (json is Map && json['elements'] is List && (json['elements'] as List).isNotEmpty) {
        final el = (json['elements'] as List).first;
        if (el is Map) {
          final vName = el['versionName']?.toString().trim();
          final vCode = el['versionCode']?.toString().trim();
          if (vName != null && vName.isNotEmpty) {
            return formatVersion(vName, vCode);
          }
        }
      }
    } catch (_) {}
    return null;
  }

  String? _parseAndroidManifestVersion(File file) {
    try {
      final xml = file.readAsStringSync();
      final vName = RegExp(r'android:versionName="([^"]+)"').firstMatch(xml)?.group(1)?.trim();
      final vCode = RegExp(r'android:versionCode="([^"]+)"').firstMatch(xml)?.group(1)?.trim();
      if (vName != null && vName.isNotEmpty) {
        return formatVersion(vName, vCode);
      }
    } catch (_) {}
    return null;
  }
}
