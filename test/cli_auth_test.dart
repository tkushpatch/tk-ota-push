import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tk_ota_push/src/cli/api_client.dart';
import 'package:tk_ota_push/src/cli/auth/auth_manager.dart';
import 'package:tk_ota_push/src/cli/auth/session_manager.dart';
import 'package:tk_ota_push/src/cli/project.dart';
import 'package:tk_ota_push/src/cli/publisher.dart';
import 'package:tk_ota_push/src/cli/runner.dart';

void main() {
  group('CLI Authentication & Session Tests (TICKET-OTA-04)', () {
    late Directory tempDir;
    late SessionManager sessionManager;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('tk_ota_auth_test_');
      sessionManager = SessionManager(homeDir: tempDir);
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('SessionManager saves and loads credentials with correct fields', () {
      final creds = CliCredentials(
        accessToken: 'mock-access-token-123',
        refreshToken: 'mock-refresh-token-456',
        expiresAt: DateTime.now().add(const Duration(minutes: 15)),
        tenantId: 'sara-money',
        username: 'alice.dev@saramoney.cm',
        sub: 'user-uuid-999',
        roles: ['RELEASE_DEVELOPER', 'SECURITY_OFFICER'],
        tokenRefreshUrl: 'http://localhost:3000/api/cli/token/refresh',
        webConsoleUrl: 'http://localhost:3000',
      );

      sessionManager.save(creds);
      expect(sessionManager.exists, isTrue);

      final loaded = sessionManager.load();
      expect(loaded, isNotNull);
      expect(loaded!.accessToken, 'mock-access-token-123');
      expect(loaded.refreshToken, 'mock-refresh-token-456');
      expect(loaded.tenantId, 'sara-money');
      expect(loaded.username, 'alice.dev@saramoney.cm');
      expect(loaded.roles, contains('RELEASE_DEVELOPER'));
      expect(loaded.isExpired, isFalse);

      sessionManager.clear();
      expect(sessionManager.exists, isFalse);
    });

    test('AuthManager refreshes expired token via web BFF endpoint', () async {
      final mockClient = MockClient((request) async {
        if (request.url.path == '/api/cli/token/refresh') {
          return http.Response(
            jsonEncode({
              'access_token': 'new-fresh-access-token',
              'refresh_token': 'new-refresh-token',
              'expires_in': 600,
              'tenant_id': 'sara-money',
              'username': 'alice.dev@saramoney.cm',
              'roles': ['RELEASE_DEVELOPER'],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('Not Found', 404);
      });

      final authManager = AuthManager(
        sessionManager: sessionManager,
        httpClient: mockClient,
      );

      final expiredCreds = CliCredentials(
        accessToken: 'old-expired-token',
        refreshToken: 'valid-refresh-token',
        expiresAt: DateTime.now().subtract(const Duration(seconds: 10)),
        tenantId: 'sara-money',
        username: 'alice.dev@saramoney.cm',
        tokenRefreshUrl: 'http://mock-web/api/cli/token/refresh',
      );
      expect(expiredCreds.isExpired, isTrue);

      final fresh = await authManager.ensureFreshToken(expiredCreds);
      expect(fresh.accessToken, 'new-fresh-access-token');
      expect(fresh.isExpired, isFalse);
    });

    test('AuthManager exchanges code via /api/admin/v1/auth/cli/exchange and normalizes relative refresh URL', () async {
      final calledPaths = <String>[];
      final mockClient = MockClient((request) async {
        calledPaths.add(request.url.path);
        if (request.url.path == '/api/admin/v1/auth/cli/exchange') {
          return http.Response(
            jsonEncode({
              'access_token': 'prod-access-token',
              'refresh_token': 'tk_refresh_xyz',
              'expires_in': 86400,
              'tenant_id': 'sara-money',
              'username': 'dev@saramoney.cm',
              'roles': ['ROLE_ADMIN'],
              'token_refresh_url': '/api/cli/token/refresh',
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('Not Found', 404);
      });

      final authManager = AuthManager(
        sessionManager: sessionManager,
        httpClient: mockClient,
      );

      final creds = await authManager.login(
        webConsoleUrl: 'https://tkushpatch.app/',
        onOpenBrowser: (authUri) async {
          final callback = Uri.parse(authUri.queryParameters['callback_url']!);
          final state = authUri.queryParameters['state']!;
          final browserClient = HttpClient();
          final req = await browserClient.getUrl(
            callback.replace(queryParameters: {'code': 'tk_auth_test', 'state': state}),
          );
          final res = await req.close();
          await res.drain<void>();
          browserClient.close();
        },
      );

      expect(calledPaths, ['/api/admin/v1/auth/cli/exchange']);
      expect(creds.accessToken, 'prod-access-token');
      expect(creds.webConsoleUrl, 'https://tkushpatch.app');
      expect(
        creds.tokenRefreshUrl,
        'https://tkushpatch.app/api/cli/token/refresh',
      );
    });

    test('AuthManager falls back on 404 from /api/cli/token/refresh to /api/admin/v1/auth/cli/refresh with username', () async {
      final calledPaths = <String>[];
      Map<String, dynamic>? capturedBody;

      final mockClient = MockClient((request) async {
        calledPaths.add(request.url.path);
        if (request.url.path == '/api/admin/v1/auth/cli/refresh') {
          capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'access_token': 'refreshed-prod-token',
              'refresh_token': 'tk_refresh_xyz',
              'expires_in': 86400,
              'tenant_id': 'sara-money',
              'username': 'dev@saramoney.cm',
              'roles': ['ROLE_ADMIN'],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('Not Found', 404);
      });

      final authManager = AuthManager(
        sessionManager: sessionManager,
        httpClient: mockClient,
      );

      final expiredCreds = CliCredentials(
        accessToken: 'expired',
        refreshToken: 'tk_refresh_xyz',
        expiresAt: DateTime.now().subtract(const Duration(minutes: 1)),
        tenantId: 'sara-money',
        username: 'dev@saramoney.cm',
        tokenRefreshUrl: '/api/cli/token/refresh',
        webConsoleUrl: 'https://tkushpatch.app',
      );

      final fresh = await authManager.ensureFreshToken(expiredCreds);
      expect(
        calledPaths,
        ['/api/cli/token/refresh', '/api/admin/v1/auth/cli/refresh'],
      );
      expect(capturedBody?['username'], 'dev@saramoney.cm');
      expect(capturedBody?['tenant_id'], 'sara-money');
      expect(capturedBody?['refresh_token'], 'tk_refresh_xyz');
      expect(fresh.accessToken, 'refreshed-prod-token');
      expect(
        fresh.tokenRefreshUrl,
        'https://tkushpatch.app/api/admin/v1/auth/cli/refresh',
      );
    });

    test('TkOtaPushRunner commands whoami and logout behave properly', () async {
      final outBuffer = StringBuffer();
      final errBuffer = StringBuffer();

      final creds = CliCredentials(
        accessToken: 'token-abc',
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
        tenantId: 'sara-money',
        username: 'bob.lead@saramoney.cm',
        roles: ['SECURITY_OFFICER'],
      );
      sessionManager.save(creds);

      final runner = TkOtaPushRunner(
        out: IOSink(StringSinkConsumer(outBuffer)),
        err: IOSink(StringSinkConsumer(errBuffer)),
        sessionManager: sessionManager,
      );

      final whoamiExit = await runner.run(['whoami']);
      expect(whoamiExit, 0);
      expect(outBuffer.toString(), contains('bob.lead@saramoney.cm'));
      expect(outBuffer.toString(), contains('sara-money'));

      outBuffer.clear();
      final logoutExit = await runner.run(['logout']);
      expect(logoutExit, 0);
      expect(sessionManager.exists, isFalse);
      expect(outBuffer.toString(), contains('Session supprimée'));
    });

    test('TkOtaPushRunner login defaults to deployed server URL when unconfigured', () async {
      final capturedUrls = <String>[];
      final fakeAuthManager = FakeAuthManager(
        onLogin: (webConsoleUrl) async {
          capturedUrls.add(webConsoleUrl);
          return CliCredentials(
            accessToken: 'token-deployed',
            expiresAt: DateTime.now().add(const Duration(hours: 1)),
            tenantId: 'sara-money',
            username: 'dev@tks.cm',
          );
        },
        sessionManager: sessionManager,
      );

      final outBuffer = StringBuffer();
      final runner = TkOtaPushRunner(
        out: IOSink(StringSinkConsumer(outBuffer)),
        err: IOSink(StringSinkConsumer(StringBuffer())),
        authManager: fakeAuthManager,
        sessionManager: sessionManager,
      );

      final emptyProjectDir = Directory(p.join(tempDir.path, 'empty_app'))
        ..createSync(recursive: true);

      final exitCode = await runner.run(['login', '--project', emptyProjectDir.path]);
      expect(exitCode, 0);
      expect(capturedUrls, equals([TkOtaPushRunner.defaultServerUrl]));
      expect(TkOtaPushRunner.defaultServerUrl, 'https://tkushpatch.app');

      // Vérifie que base_url dans shorebird.yaml est utilisé si web_console_url est absent
      final configuredProjectDir = Directory(p.join(tempDir.path, 'configured_app'))
        ..createSync(recursive: true);
      File(p.join(configuredProjectDir.path, 'shorebird.yaml')).writeAsStringSync(
        'base_url: https://mon-serveur-ota.com\n',
      );

      final exitCode2 = await runner.run(['login', '--project', configuredProjectDir.path]);
      expect(exitCode2, 0);
      expect(capturedUrls.last, 'https://mon-serveur-ota.com');
    });

    test('Publisher resolves .symbols per architecture and builds --obfuscate args (TICKET-OTA-11)', () {
      File('${tempDir.path}/pubspec.yaml').writeAsStringSync('name: demo\nversion: 1.0.0+1\n');
      final project = FlutterProject(tempDir);
      final api = OtaApiClient('http://localhost:8080');
      final toolchain = Toolchain(
        flutter: '/mock/flutter',
        dart: '/mock/dart',
        engineRevision: 'mockrev',
        flutterDir: tempDir.path,
      );

      final publisher = Publisher(
        project: project,
        api: api,
        toolchain: toolchain,
        appId: 'com.saramoney.app',
        channel: 'stable',
        autoApprove: true,
        rollout: 100,
        obfuscate: true,
        out: IOSink(StringSinkConsumer(StringBuffer())),
      );

      final args = publisher.obfuscationBuildArgs('1.0.0+1');
      expect(args, contains('--obfuscate'));
      expect(args.any((a) => a.startsWith('--split-debug-info=')), isTrue);

      final symDir = publisher.symbolsDirectoryFor('1.0.0+1');
      final arm64Sym = File('${symDir.path}/app.android-arm64.symbols')
        ..writeAsStringSync('SYMBOL_DATA_ARM64');
      final arm32Sym = File('${symDir.path}/app.android-arm.symbols')
        ..writeAsStringSync('SYMBOL_DATA_ARM32');

      expect(
        publisher.resolveSymbolsFile('1.0.0+1', 'android', 'aarch64')?.path,
        arm64Sym.path,
      );
      expect(
        publisher.resolveSymbolsFile('1.0.0+1', 'android', 'arm')?.path,
        arm32Sym.path,
      );
    });

    test('OtaApiClient downloads patch .symbols bytes (TICKET-OTA-11)', () async {
      final mockClient = MockClient((request) async {
        if (request.url.path == '/api/admin/v1/patches/patch-uuid-42/symbols') {
          return http.Response.bytes(
            utf8.encode('# Dart Symbols Patch #42\nvirt_0x10=main'),
            200,
            headers: {'x-symbols-sha256': 'abc123sha'},
          );
        }
        return http.Response('Not Found', 404);
      });

      final api = OtaApiClient(
        'http://localhost:8080',
        apiKey: 'jwt-token',
        client: mockClient,
      );

      final bytes = await api.downloadPatchSymbols(
        patchId: 'patch-uuid-42',
        tenantId: 'sara-money',
      );
      expect(utf8.decode(bytes), contains('Dart Symbols Patch #42'));
    });
    test('formatOtaReceipt formats release and patch JSON clearly with human readable receipt', () {
      const releaseJson = '''{
        "id": "a42e271a-31ab-4476-ae69-24e5d2b8448f",
        "tenantId": "sara-money",
        "appId": "sara-money-demo",
        "releaseVersion": "1.0.0+3",
        "platform": "android",
        "arch": "aarch64",
        "baseArtifactPath": "releases/sara-money-demo/1.0.0+3/android/aarch64/libapp.so",
        "baseSha256Hash": "6b6929c8ff345cf008496328d7bff081a8ccfb89498bf9916ed668be3c3dedcf",
        "pubspecLockHash": "42d889f8f4b6bf9d3abb767d3b5f215e0009e4d26cb7b958497e8b291e1b96dc",
        "assetsManifestHash": "99e887f4f4b6bf9d3abb767d3b5f215e0009e4d26cb7b958497e8b291e1b96dc",
        "symbolsArtifactPath": "symbols/sara-money-demo/1.0.0+3/android/aarch64/app.android-arm64.symbols",
        "symbolsSha256Hash": "abcdef1234567890",
        "status": "LIVE_ON_STORE",
        "createdAt": "2026-11-03T11:05:55.847643091Z"
      }''';

      final releaseFormatted = formatOtaReceipt(releaseJson);
      expect(releaseFormatted, contains('REÇU DE VERROUILLAGE RELEASE'));
      expect(releaseFormatted, contains('sara-money-demo (sara-money)'));
      expect(releaseFormatted, contains('v1.0.0+3 • android (aarch64)'));
      expect(releaseFormatted, contains('libapp.so (Scellé)'));
      expect(releaseFormatted, contains('Garde-Fou Natif'));
      expect(releaseFormatted, contains('Garde-Fou Assets'));
      expect(releaseFormatted, contains('Symboles (.symbols) : Archivés (app.android-arm64.symbols'));

      // If jsonOutput is true, returns raw
      expect(formatOtaReceipt(releaseJson, jsonOutput: true), releaseJson);

      const patchJson = '''{
        "id": "patch-uuid-999",
        "patchNumber": 4,
        "appId": "sara-money-demo",
        "releaseVersion": "1.0.0+3",
        "channel": "staging",
        "platform": "android",
        "arch": "aarch64",
        "diffSizeBytes": 145408,
        "targetSha256Hash": "112233445566778899aabbccddeeff00112233445566778899aabbccddeeff00",
        "hashSignature": "RSA-SIGNATURE-TOKEN-HASHICORP-VAULT-2026",
        "symbolsArtifactPath": "symbols/sara-money-demo/patches/4/app.android-arm64.symbols",
        "symbolsSha256Hash": "9988776655443322",
        "status": "APPROVED_AND_SIGNED",
        "rolloutPercentage": 100,
        "createdBy": "alice.dev@saramoney.cm",
        "approvedBy": "bob.lead@saramoney.cm",
        "createdAt": "2026-11-03T11:20:00Z"
      }''';

      final patchFormatted = formatOtaReceipt(patchJson);
      expect(patchFormatted, contains('REÇU DE PUBLICATION PATCH OTA #4'));
      expect(patchFormatted, contains('patch-uuid-999'));
      expect(patchFormatted, contains('Canal \'staging\''));
      expect(patchFormatted, contains('142.0 KB'));
      expect(patchFormatted, contains('Signature Vault RSA'));
      expect(patchFormatted, contains('al***@saramoney.cm'));
      expect(patchFormatted, contains('bo***@saramoney.cm'));
      expect(patchFormatted, contains('app.android-arm64.symbols'));
      expect(patchFormatted, contains('tk-ota-push promote --patch-id patch-uuid-999 --to-channel stable'));
    });
  });

  group('Zero-Config CLI & Resolution Cascade Tests (v0.3.0)', () {
    late Directory projectDir;

    setUp(() {
      projectDir = Directory.systemTemp.createTempSync('tk_ota_cascade_test_');
      File(p.join(projectDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: cascade_demo
version: 2.1.0+5
''');
      File(p.join(projectDir.path, 'shorebird.yaml')).writeAsStringSync('''
tenant_id: banking-tenant
app_id: banking-app
base_url: https://ota.banking.cm
channel: beta
''');
    });

    tearDown(() {
      if (projectDir.existsSync()) {
        projectDir.deleteSync(recursive: true);
      }
    });

    test('FlutterProject extracts all cascade properties from shorebird.yaml', () {
      final proj = FlutterProject(projectDir);
      expect(proj.version, '2.1.0+5');
      expect(proj.tenantId, 'banking-tenant');
      expect(proj.appId, 'banking-app');
      expect(proj.baseUrl, 'https://ota.banking.cm');
      expect(proj.channel, 'beta');
    });
  });
}

class StringSinkConsumer implements StreamConsumer<List<int>> {
  StringSinkConsumer(this.sink);
  final StringSink sink;

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final data in stream) {
      sink.write(utf8.decode(data));
    }
  }

  @override
  Future<void> close() async {}
}

class FakeAuthManager extends AuthManager {
  FakeAuthManager({
    required this.onLogin,
    super.sessionManager,
  });

  final Future<CliCredentials> Function(String webConsoleUrl) onLogin;

  @override
  Future<CliCredentials> login({
    required String webConsoleUrl,
    required void Function(Uri authUri) onOpenBrowser,
    Duration timeout = const Duration(minutes: 3),
  }) {
    onOpenBrowser(Uri.parse('$webConsoleUrl/cli/login'));
    return onLogin(webConsoleUrl);
  }
}
