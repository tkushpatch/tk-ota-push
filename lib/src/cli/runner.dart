import 'dart:io';

import 'package:args/args.dart';

import 'api_client.dart';
import 'auth/auth_manager.dart';
import 'auth/session_manager.dart';
import 'native_version_detector.dart';
import 'project.dart';
import 'publisher.dart';

/// Exécute la CLI et retourne le code de sortie.
typedef TkushPatchRunner = TkOtaPushRunner;

class TkOtaPushRunner {
  /// URL par défaut du serveur OTA et de la Console Web déployés.
  static const String defaultServerUrl = 'https://tkushpatch.app';

  TkOtaPushRunner({
    IOSink? out,
    IOSink? err,
    AuthManager? authManager,
    SessionManager? sessionManager,
  })  : out = out ?? stdout,
        err = err ?? stderr,
        authManager = authManager ?? AuthManager(),
        sessionManager = sessionManager ?? SessionManager();

  final IOSink out;
  final IOSink err;
  final AuthManager authManager;
  final SessionManager sessionManager;

  ArgParser _parser() {
    final release = ArgParser();
    addCommonOptions(release);

    final patch = ArgParser();
    addCommonOptions(patch);
    patch
      ..addOption('countries',
          help: 'Codes pays ISO-2 autorisés séparés par des virgules (ex: "CI,SN,CM") ou "all" pour mondial (défaut : mondial).')
      ..addOption('rollout',
          defaultsTo: '100', help: 'Pourcentage de déploiement (0-100).')
      ..addFlag('staged',
          negatable: false,
          help: 'Ne pas auto-approuver : le patch reste STAGED (4 yeux).')
      ..addFlag('force',
          abbr: 'f',
          negatable: false,
          help: 'Force la publication du patch même si pubspec.lock a légèrement différé (ex: dépendances Dart pures modifiées).')
      ..addOption('message',
          abbr: 'm',
          help: 'Changelog / description métier du patch pour le RSSI.');

    final login = ArgParser()
      ..addOption('web-url',
          help: 'URL du portail Web (défaut : web_console_url ou base_url de shorebird.yaml, sinon $defaultServerUrl)')
      ..addOption('project',
          defaultsTo: '.', help: 'Chemin du projet Flutter.');

    final whoami = ArgParser();
    final logout = ArgParser();

    final promote = ArgParser()
      ..addOption('patch-id',
          mandatory: true, help: 'Identifiant UUID du patch source à promouvoir.')
      ..addOption('to-channel',
          defaultsTo: 'stable', help: 'Canal de destination (ex: stable).')
      ..addOption('tenant-id',
          help: 'Identifiant du Tenant (défaut : lu dans shorebird.yaml ou session active).')
      ..addFlag('json',
          negatable: false,
          help: 'Affiche la réponse brute en JSON.')
      ..addOption('server',
          help: 'URL du serveur OTA (défaut : lu dans shorebird.yaml ou $defaultServerUrl).')
      ..addOption('project',
          defaultsTo: '.', help: 'Chemin du projet Flutter (pour lire shorebird.yaml).');

    final symbols = ArgParser()
      ..addOption('patch-id',
          mandatory: true, help: 'Identifiant UUID du patch dont on veut télécharger les .symbols.')
      ..addOption('output',
          abbr: 'o', help: 'Chemin du fichier .symbols de sortie.')
      ..addOption('tenant-id',
          help: 'Identifiant du Tenant (défaut : lu dans shorebird.yaml ou session active).')
      ..addOption('server',
          help: 'URL du serveur OTA (défaut : lu dans shorebird.yaml ou $defaultServerUrl).')
      ..addOption('project',
          defaultsTo: '.', help: 'Chemin du projet Flutter (pour lire shorebird.yaml).');

    return ArgParser()
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addCommand('release', release)
      ..addCommand('patch', patch)
      ..addCommand('promote', promote)
      ..addCommand('symbols', symbols)
      ..addCommand('login', login)
      ..addCommand('whoami', whoami)
      ..addCommand('logout', logout);
  }

  void _usage() {
    out.writeln('''
tk-ota-push - CLI de déploiement OTA souverain

Usage:
  tk-ota-push login                      Connecte le poste via l'Interface Web (Passerelle Keycloak)
  tk-ota-push whoami                     Affiche la session active et le Tenant connecté
  tk-ota-push logout                     Déconnecte le poste de la CLI
  tk-ota-push release [version] [opts]   Verrouille la Release (binaire de référence + .symbols)
  tk-ota-push patch   [version] [opts]   Publie un Patch OTA sur une Release existante (+ .symbols)
  tk-ota-push promote --patch-id <id>    Promeut un patch approuvé vers un autre canal (ex: staging -> stable)
  tk-ota-push symbols --patch-id <id>    Télécharge le fichier .symbols d'un patch pour dé-obfusquer un crash

Options:
${_parser().commands['patch']!.usage}

Variables d'environnement:
  OTA_SERVER_URL       URL du serveur OTA (défaut : base_url de shorebird.yaml ou $defaultServerUrl)
  OTA_WEB_CONSOLE_URL  URL du portail Web pour `login` (défaut : $defaultServerUrl)
  OTA_TENANT_ID        Identifiant du Tenant (défaut : lu dans shorebird.yaml ou session CLI)
  OTA_API_KEY          Jeton d'accès (outrepasse la session ~/.tk_ota_push)

Exemples:
  tk-ota-push login
  tk-ota-push release 1.0.0+1 --obfuscate
  tk-ota-push release -p android --flavor prod -t lib/main_prod.dart --artifact aab
  tk-ota-push release -p ios --flavor dev -t lib/main_dev.dart --artifact ipa --export-method ad-hoc
  tk-ota-push patch 1.0.0+1 -p android --flavor prod --dart-define-from-file=env/prod.json --countries "CI,SN,CM" -m "Fix calcul TVA"
  tk-ota-push patch 1.0.0+1 -p android --countries "all" -m "Déploiement mondial"
  tk-ota-push promote --patch-id <uuid> --to-channel stable
  tk-ota-push symbols --patch-id <uuid> -o patch_1.symbols''');
  }

  Future<int> run(List<String> arguments) async {
    final ArgResults results;
    try {
      results = _parser().parse(arguments);
    } on FormatException catch (e) {
      err.writeln('Erreur : ${e.message}');
      return 64;
    }
    final cmd = results.command;
    if (cmd == null || results['help'] == true) {
      _usage();
      return results['help'] == true ? 0 : (cmd == null && arguments.isNotEmpty ? 64 : 0);
    }

    // Commandes d'authentification et d'administration autonomes
    if (cmd.name == 'whoami') {
      return _runWhoami();
    }
    if (cmd.name == 'logout') {
      return _runLogout();
    }
    if (cmd.name == 'login') {
      return _runLogin(cmd);
    }
    if (cmd.name == 'promote') {
      return _runPromote(cmd);
    }
    if (cmd.name == 'symbols') {
      return _runSymbols(cmd);
    }

    final project = FlutterProject(Directory(cmd['project'] as String));
    if (!project.isValid) {
      err.writeln('Aucun pubspec.yaml dans ${project.dir.path}.');
      return 66;
    }
    final toolchain = Toolchain.locate();
    if (toolchain == null) {
      err.writeln('Toolchain Shorebird introuvable (~/.shorebird/bin/cache/flutter).');
      return 69;
    }
    final explicitAppId = cmd['app-id'] as String?;
    final targetPlatformOpt = cmd.options.contains('platform') ? cmd['platform'] as String? : 'android';
    final flavor = cmd.options.contains('flavor') ? cmd['flavor'] as String? : null;
    final environment = cmd.options.contains('env') ? cmd['env'] as String? : null;
    final target = cmd.options.contains('target') ? cmd['target'] as String? : null;
    final dartDefines = (cmd.options.contains('dart-define') ? cmd['dart-define'] as List<String>? : null) ?? const [];
    final dartDefineFiles =
        (cmd.options.contains('dart-define-from-file') ? cmd['dart-define-from-file'] as List<String>? : null) ??
            const [];

    final appId = project.resolveEffectiveAppId(
      platform: targetPlatformOpt,
      flavor: flavor,
      environment: environment,
      target: target,
      dartDefines: dartDefines,
      dartDefineFiles: dartDefineFiles,
      explicitAppId: explicitAppId,
    );
    if (appId == null) {
      err.writeln(
        'app_id introuvable : renseignez shorebird.yaml (app_id ou environments), un fichier d\'environnement (env/dev.json, --dart-define), --app-id ou vérifiez la configuration native Android (build.gradle) / iOS (project.pbxproj).',
      );
      return 64;
    }
    project.ensureShorebirdYamlAppId(appId);

    // Cascade de résolution du jeton d'authentification et du tenant : Flag > shorebird.yaml > Session CLI > Env Var > default
    String? token = Platform.environment['OTA_API_KEY'];
    String? tenantId = (cmd.options.contains('tenant-id') ? cmd['tenant-id'] as String? : null) ?? project.tenantId;

    final session = sessionManager.load();
    if (session != null) {
      tenantId ??= session.tenantId;
      if (token == null || token.isEmpty) {
        final fresh = await authManager.ensureFreshToken(session);
        token = fresh.accessToken;
      }
    }
    tenantId ??= Platform.environment['OTA_TENANT_ID'] ?? 'default';

    // Détermination de la version explicite et des arguments pass-through (ex: après --)
    String? explicit;
    final passThroughArgs = <String>[];
    for (final arg in cmd.rest) {
      if (explicit == null && !arg.startsWith('-')) {
        explicit = arg;
      } else {
        passThroughArgs.add(arg);
      }
    }
    final version = explicit ?? project.version;

    // Cascade de résolution du serveur OTA : Flag > shorebird.yaml > Env Var > Session CLI > Serveur déployé par défaut
    final server = (cmd.options.contains('server') ? cmd['server'] as String? : null) ??
        project.baseUrl ??
        Platform.environment['OTA_SERVER_URL'] ??
        Platform.environment['SHOREBIRD_BASE_URL'] ??
        session?.webConsoleUrl ??
        defaultServerUrl;
    final api = OtaApiClient(server, apiKey: token);

    final isPatch = cmd.name == 'patch';
    final rollout = isPatch ? int.tryParse(cmd['rollout'] as String) : 100;
    if (rollout == null || rollout < 0 || rollout > 100) {
      err.writeln('--rollout doit être compris entre 0 et 100.');
      return 64;
    }

    // Cascade de résolution du canal : Flag > shorebird.yaml > default 'stable'
    final channel = (cmd.options.contains('channel') ? cmd['channel'] as String? : null) ??
        project.channel ??
        'stable';

    final rawCountries = isPatch ? cmd['countries'] as String? : null;
    final allowedCountries = Publisher.parseCountries(rawCountries, fallback: project.defaultCountries);

    final publisher = Publisher(
      project: project,
      api: api,
      toolchain: toolchain,
      appId: appId,
      channel: channel,
      autoApprove: isPatch ? cmd['staged'] != true : true,
      rollout: rollout,
      tenantId: tenantId,
      message: isPatch ? cmd['message'] as String? : null,
      allowedCountries: allowedCountries,
      obfuscate: (cmd['obfuscate'] as bool?) ?? true,
      splitDebugInfoDir: cmd['split-debug-info'] as String?,
      jsonOutput: (cmd['json'] as bool?) ?? false,
      flavor: cmd['flavor'] as String?,
      target: cmd['target'] as String?,
      dartDefines: (cmd['dart-define'] as List<String>?) ?? const [],
      dartDefineFiles: (cmd['dart-define-from-file'] as List<String>?) ?? const [],
      artifact: (cmd['artifact'] as String?) ?? 'apk',
      exportMethod: cmd['export-method'] as String?,
      exportOptionsPlist: cmd['export-options-plist'] as String?,
      buildName: cmd['build-name'] as String?,
      buildNumber: cmd['build-number'] as String?,
      passThroughArgs: passThroughArgs,
      force: isPatch && (cmd['force'] == true),
      out: out,
    );

    final platform = cmd['platform'] as String;
    final platforms = platform == 'all' ? ['android', 'ios'] : [platform];
    final arch = (cmd.options.contains('arch') ? cmd['arch'] as String? : null) ?? 'all';

    // Résolution native par plateforme (Xcode project.pbxproj / Android build.gradle / --build-name / --build-number)
    // lorsque aucune version explicite n'a été fournie en argument positionnel.
    const versionDetector = NativeVersionDetector();
    String versionForPlatform(String pf) {
      if (explicit != null) return explicit;
      final detected = versionDetector.resolvePreBuildVersion(
        projectDir: project.dir,
        pubspecVersion: project.version,
        platform: pf,
        flavor: cmd['flavor'] as String?,
        buildNameOverride: cmd['build-name'] as String?,
        buildNumberOverride: cmd['build-number'] as String?,
      );
      if (detected != project.version) {
        out.writeln(
            '  ℹ Version native $pf détectée : $detected (pubspec.yaml : ${project.version})');
      }
      return detected;
    }

    final platformVersions = {for (final pf in platforms) pf: versionForPlatform(pf)};
    final primaryVersion = platformVersions[platforms.first] ?? version;

    final totalSteps = platforms.contains('ios') ? 4 : 3;
    try {
      if (!isPatch) {
        await publisher.prepare(primaryVersion, sync: explicit != null, totalSteps: totalSteps);
        for (final pf in platforms) {
          final pfVersion = platformVersions[pf]!;
          if (pf == 'android') {
            final targetArches = arch == 'all' ? ['aarch64', 'arm'] : [arch];
            for (final a in targetArches) {
              await publisher.guardNoOverwrite(pfVersion, pf, arch: a);
            }
          } else {
            await publisher.guardNoOverwrite(pfVersion, pf, arch: 'aarch64');
          }
        }
      } else {
        await publisher.prepare(primaryVersion, sync: explicit != null, totalSteps: totalSteps);
      }
      for (final pf in platforms) {
        final pfVersion = platformVersions[pf]!;
        if (pf == 'android') {
          isPatch
              ? await publisher.patchAndroid(pfVersion, arch: arch)
              : await publisher.releaseAndroid(pfVersion, arch: arch);
        } else {
          isPatch
              ? await publisher.patchIos(pfVersion)
              : await publisher.releaseIos(pfVersion);
        }
      }
      return 0;
    } on CliException catch (e) {
      err.writeln('\n${e.message}');
      return 1;
    } finally {
      api.close();
    }
  }

  int _runWhoami() {
    final session = sessionManager.load();
    if (session == null) {
      out.writeln('Aucune session active. Lancez `tk-ota-push login`.');
      return 0;
    }
    out.writeln('Connecté en tant que : ${session.username}');
    out.writeln('Tenant ID            : ${session.tenantId}');
    if (session.sub != null) {
      out.writeln('Subject (UUID)       : ${session.sub}');
    }
    out.writeln('Rôles                : ${session.roles.isEmpty ? "aucun" : session.roles.join(", ")}');
    out.writeln('Expiration jeton     : ${session.expiresAt.toLocal()}');
    return 0;
  }

  int _runLogout() {
    if (!sessionManager.exists) {
      out.writeln('Déjà déconnecté.');
      return 0;
    }
    sessionManager.clear();
    out.writeln('Session supprimée avec succès.');
    return 0;
  }

  Future<int> _runLogin(ArgResults cmd) async {
    final projectDir = cmd['project'] as String? ?? '.';
    final project = FlutterProject(Directory(projectDir));
    final webUrl = (cmd['web-url'] as String?) ??
        project.webConsoleUrl ??
        project.baseUrl ??
        Platform.environment['OTA_WEB_CONSOLE_URL'] ??
        Platform.environment['OTA_SERVER_URL'] ??
        defaultServerUrl;

    out.writeln('Connexion via le portail d\'administration : $webUrl/cli/login');
    out.writeln('Ouverture du navigateur pour autorisation...');

    try {
      final creds = await authManager.login(
        webConsoleUrl: webUrl,
        onOpenBrowser: (uri) {
          out.writeln('Lien d\'autorisation : $uri');
          _openBrowser(uri);
        },
      );
      out.writeln('\n✅ Authentification réussie !');
      out.writeln('Utilisateur : ${creds.username}');
      out.writeln('Tenant      : ${creds.tenantId}');
      return 0;
    } catch (e) {
      err.writeln('\nÉchec de la connexion : $e');
      return 1;
    }
  }

  Future<int> _runPromote(ArgResults cmd) async {
    final patchId = cmd['patch-id'] as String;
    final toChannel = cmd['to-channel'] as String;
    final projectDir = (cmd.options.contains('project') ? cmd['project'] as String? : null) ?? '.';
    final project = FlutterProject(Directory(projectDir));

    String? token = Platform.environment['OTA_API_KEY'];
    String? tenantId = (cmd.options.contains('tenant-id') ? cmd['tenant-id'] as String? : null) ?? project.tenantId;

    final session = sessionManager.load();
    if (session != null) {
      tenantId ??= session.tenantId;
      if (token == null || token.isEmpty) {
        final fresh = await authManager.ensureFreshToken(session);
        token = fresh.accessToken;
      }
    }
    tenantId ??= Platform.environment['OTA_TENANT_ID'] ?? 'default';

    final server = (cmd.options.contains('server') ? cmd['server'] as String? : null) ??
        project.baseUrl ??
        Platform.environment['OTA_SERVER_URL'] ??
        Platform.environment['SHOREBIRD_BASE_URL'] ??
        session?.webConsoleUrl ??
        defaultServerUrl;

    final api = OtaApiClient(server, apiKey: token);
    out.writeln('Promotion du patch $patchId vers le canal \'$toChannel\'...');

    try {
      final res = await api.promotePatch(
        patchId: patchId,
        targetChannel: toChannel,
        tenantId: tenantId,
      );
      out.writeln('\n✅ Patch promu avec succès !');
      final isJson = (cmd['json'] as bool?) ?? false;
      out.writeln(formatOtaReceipt(res, jsonOutput: isJson));
      return 0;
    } on OtaApiException catch (e) {
      err.writeln('\nErreur lors de la promotion (${e.statusCode}) : ${e.body}');
      return 1;
    } catch (e) {
      err.writeln('\nErreur inattendue : $e');
      return 1;
    } finally {
      api.close();
    }
  }

  Future<int> _runSymbols(ArgResults cmd) async {
    final patchId = cmd['patch-id'] as String;
    final outputPath = (cmd['output'] as String?) ?? 'patch_$patchId.symbols';
    final projectDir = (cmd.options.contains('project') ? cmd['project'] as String? : null) ?? '.';
    final project = FlutterProject(Directory(projectDir));

    String? token = Platform.environment['OTA_API_KEY'];
    String? tenantId = (cmd.options.contains('tenant-id') ? cmd['tenant-id'] as String? : null) ?? project.tenantId;

    final session = sessionManager.load();
    if (session != null) {
      tenantId ??= session.tenantId;
      if (token == null || token.isEmpty) {
        final fresh = await authManager.ensureFreshToken(session);
        token = fresh.accessToken;
      }
    }
    tenantId ??= Platform.environment['OTA_TENANT_ID'] ?? 'default';

    final server = (cmd.options.contains('server') ? cmd['server'] as String? : null) ??
        project.baseUrl ??
        Platform.environment['OTA_SERVER_URL'] ??
        Platform.environment['SHOREBIRD_BASE_URL'] ??
        session?.webConsoleUrl ??
        defaultServerUrl;

    final api = OtaApiClient(server, apiKey: token);
    out.writeln('Téléchargement du fichier .symbols pour le patch $patchId...');

    try {
      final bytes = await api.downloadPatchSymbols(
        patchId: patchId,
        tenantId: tenantId,
      );
      final outFile = File(outputPath);
      outFile.parent.createSync(recursive: true);
      outFile.writeAsBytesSync(bytes);
      out.writeln('\n✅ Fichier .symbols enregistré dans : ${outFile.path} (${bytes.length} octets)');
      out.writeln('Pour dé-obfusquer une stacktrace : flutter symbolize -i crash.txt -d ${outFile.path}');
      return 0;
    } on OtaApiException catch (e) {
      err.writeln('\nErreur lors du téléchargement des symboles (${e.statusCode}) : ${e.body}');
      return 1;
    } catch (e) {
      err.writeln('\nErreur inattendue : $e');
      return 1;
    } finally {
      api.close();
    }
  }

  void _openBrowser(Uri uri) {
    if (Platform.isMacOS) {
      Process.run('open', [uri.toString()]);
    } else if (Platform.isLinux) {
      Process.run('xdg-open', [uri.toString()]);
    } else if (Platform.isWindows) {
      Process.run('start', [uri.toString()], runInShell: true);
    }
  }
}
