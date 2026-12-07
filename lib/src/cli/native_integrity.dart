import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// Rapport d'intégrité du code natif extrait d'un APK, AAB ou Runner.app.
class NativeIntegrityReport {
  NativeIntegrityReport({
    required this.nativeCodeHash,
    required this.entries,
  });

  /// Condensat SHA-256 global déterministe de tous les éléments natifs.
  final String nativeCodeHash;

  /// Détail unitaire : chemin normalisé -> empreinte SHA-256.
  final Map<String, String> entries;

  bool get isEmpty => nativeCodeHash.isEmpty;
  bool get isNotEmpty => nativeCodeHash.isNotEmpty;
}

/// Scanner d'intégrité native déterministe (Défi 10.3 / Défi 9).
///
/// Contrairement à `pubspec.lock` qui produit des faux-positifs lors de mises à jour de packages Dart purs,
/// ce scanner inspecte directement les artefacts natifs compilés :
/// - Android : Fichiers DEX (`classes*.dex`), Manifeste (`AndroidManifest.xml`), bibliothèques C++ (`lib/<arch>/*.so`)
///   en EXCLUANT explicitement `libapp.so` (snapshot Dart remplacé par les patchs OTA).
/// - iOS : `Info.plist`, binaires d'exécution natifs et `Frameworks/` (hors `App.framework`).
class NativeIntegrityScanner {
  const NativeIntegrityScanner();

  /// Analyse un APK ou AAB Android et calcule de façon déterministe le SHA-256 de ses éléments natifs.
  NativeIntegrityReport scanAndroidArchive(File archiveFile) {
    if (!archiveFile.existsSync()) {
      return NativeIntegrityReport(nativeCodeHash: '', entries: const {});
    }

    final bytes = archiveFile.readAsBytesSync();
    final archive = ZipDecoder().decodeBytes(bytes, verify: false);
    final nativeEntries = <String, String>{};

    for (final file in archive) {
      if (!file.isFile) continue;
      final name = file.name;

      // 1. Fichiers DEX (bytecode Java/Kotlin)
      final isDex = name.endsWith('.dex') &&
          (name.startsWith('classes') || name.startsWith('base/dex/classes') || name.contains('/classes'));

      // 2. Manifeste Android (permissions, composantes OS déclarées)
      final isManifest = name == 'AndroidManifest.xml' || name == 'base/manifest/AndroidManifest.xml';

      // 3. Bibliothèques C/C++ natives (moteur Flutter libflutter.so, SQLite, etc.)
      // Exclut rigoureusement 'libapp.so' qui est le code Dart patchable !
      final isNativeLib = (name.startsWith('lib/') || name.startsWith('base/lib/')) &&
          name.endsWith('.so') &&
          !name.endsWith('/libapp.so');

      if (isDex || isManifest || isNativeLib) {
        final content = file.content as List<int>;
        final hash = sha256.convert(content).toString();
        final normalizedName = name.startsWith('base/') ? name.substring(5) : name;
        nativeEntries[normalizedName] = hash;
      }
    }

    final sortedKeys = nativeEntries.keys.toList()..sort();
    final buffer = StringBuffer();
    for (final key in sortedKeys) {
      buffer.writeln('$key:${nativeEntries[key]}');
    }

    final globalHash = sortedKeys.isEmpty
        ? ''
        : sha256.convert(utf8.encode(buffer.toString())).toString();

    return NativeIntegrityReport(
      nativeCodeHash: globalHash,
      entries: nativeEntries,
    );
  }

  /// Analyse un répertoire d'application iOS (.app / Runner.app)
  NativeIntegrityReport scanIosApp(Directory appDir) {
    if (!appDir.existsSync()) {
      return NativeIntegrityReport(nativeCodeHash: '', entries: const {});
    }

    final nativeEntries = <String, String>{};
    final files = appDir.listSync(recursive: true).whereType<File>();

    for (final f in files) {
      final rel = p.relative(f.path, from: appDir.path);
      // Manifeste iOS
      if (rel == 'Info.plist') {
        nativeEntries[rel] = sha256.convert(f.readAsBytesSync()).toString();
      }
      // Frameworks natifs (exclut App.framework qui contient le binaire Dart App)
      else if (rel.startsWith('Frameworks/') && !rel.startsWith('Frameworks/App.framework')) {
        nativeEntries[rel] = sha256.convert(f.readAsBytesSync()).toString();
      }
      // Binaire natif exécutable principal
      else if (!rel.contains('/') && !rel.contains('.')) {
        nativeEntries[rel] = sha256.convert(f.readAsBytesSync()).toString();
      }
    }

    final sortedKeys = nativeEntries.keys.toList()..sort();
    final buffer = StringBuffer();
    for (final key in sortedKeys) {
      buffer.writeln('$key:${nativeEntries[key]}');
    }

    final globalHash = sortedKeys.isEmpty
        ? ''
        : sha256.convert(utf8.encode(buffer.toString())).toString();

    return NativeIntegrityReport(
      nativeCodeHash: globalHash,
      entries: nativeEntries,
    );
  }
}
