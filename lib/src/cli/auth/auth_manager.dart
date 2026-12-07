import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../../version.dart';
import 'session_manager.dart';

/// Implémentation du protocole d'authentification Web-to-CLI via PKCE.
class AuthManager {
  AuthManager({
    SessionManager? sessionManager,
    http.Client? httpClient,
  })  : sessionManager = sessionManager ?? SessionManager(),
        _client = httpClient ?? http.Client();

  final SessionManager sessionManager;
  final http.Client _client;

  /// Lance le serveur local sur 127.0.0.1, génère le défi PKCE et écoute la redirection Web.
  Future<CliCredentials> login({
    required String webConsoleUrl,
    required void Function(Uri authUri) onOpenBrowser,
    Duration timeout = const Duration(minutes: 3),
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;

    final codeVerifier = _generateCodeVerifier();
    final codeChallenge = _generateCodeChallenge(codeVerifier);
    final state = _generateRandomString(32);

    final base = _stripTrailingSlashes(webConsoleUrl);
    final callbackUri = Uri.parse('http://127.0.0.1:$port/callback');
    final expiresAtMs = DateTime.now().add(timeout).millisecondsSinceEpoch;
    final authUri = Uri.parse('$base/cli/login').replace(
      queryParameters: {
        'callback_url': callbackUri.toString(),
        'state': state,
        'code_challenge': codeChallenge,
        'code_challenge_method': 'S256',
        'device_name': Platform.localHostname,
        'cli_version': kTkOtaPushVersion,
        'expires_at': expiresAtMs.toString(),
      },
    );

    onOpenBrowser(authUri);

    final completer = Completer<CliCredentials>();

    final sub = server.listen((HttpRequest request) async {
      if (request.uri.path != '/callback') {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }

      final query = request.uri.queryParameters;
      final returnedState = query['state'];
      final code = query['code'];
      final error = query['error'];

      if (error != null) {
        request.response
          ..statusCode = HttpStatus.forbidden
          ..headers.contentType = ContentType.html
          ..write(_buildHtmlResponse(
            success: false,
            title: 'Autorisation refusée',
            message: 'La demande a été rejetée : $error',
          ));
        await request.response.close();
        if (!completer.isCompleted) {
          completer.completeError(AuthException('Connexion refusée : $error'));
        }
        return;
      }

      if (returnedState != state || code == null || code.isEmpty) {
        request.response
          ..statusCode = HttpStatus.badRequest
          ..headers.contentType = ContentType.html
          ..write(_buildHtmlResponse(
            success: false,
            title: 'Erreur de sécurité',
            message: 'Paramètre state ou code invalide (possible attaque CSRF).',
          ));
        await request.response.close();
        if (!completer.isCompleted) {
          completer.completeError(AuthException('Validation CSRF ou code PKCE échouée'));
        }
        return;
      }

      try {
        // Échange du code temporaire contre les vrais tokens auprès du BFF Web
        final creds = await _exchangeCodeForTokens(
          webConsoleUrl: webConsoleUrl,
          code: code,
          codeVerifier: codeVerifier,
        );

        final dashboardUrl = '$webConsoleUrl/catalog?onboarding=1';
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.html
          ..write(_buildHtmlResponse(
            success: true,
            title: 'Connexion réussie !',
            message: 'Votre terminal est appairé en tant que <b>${creds.username}</b> (Tenant : <b>${creds.tenantId}</b>).',
            redirectUrl: dashboardUrl,
          ));
        await request.response.close();

        sessionManager.save(creds);
        if (!completer.isCompleted) {
          completer.complete(creds);
        }
      } catch (e) {
        request.response
          ..statusCode = HttpStatus.internalServerError
          ..headers.contentType = ContentType.html
          ..write(_buildHtmlResponse(
            success: false,
            title: 'Échec de connexion',
            message: 'Impossible de récupérer les tokens : $e',
          ));
        await request.response.close();
        if (!completer.isCompleted) {
          completer.completeError(AuthException('Erreur lors de l\'échange de token : $e'));
        }
      }
    });

    try {
      return await completer.future.timeout(timeout, onTimeout: () {
        throw AuthException('Délai dépassé (aucun retour de l\'interface Web)');
      });
    } finally {
      await sub.cancel();
      await server.close(force: true);
    }
  }

  String _stripTrailingSlashes(String url) =>
      url.replaceAll(RegExp(r'/+$'), '');

  String? _resolveRefreshUrl(String? rawUrl, String? base) {
    if (rawUrl == null || rawUrl.isEmpty) return null;
    if (rawUrl.startsWith('/') && base != null && base.isNotEmpty) {
      return '$base$rawUrl';
    }
    return rawUrl;
  }

  /// Échange le code éphémère PKCE contre les jetons
  Future<CliCredentials> _exchangeCodeForTokens({
    required String webConsoleUrl,
    required String code,
    required String codeVerifier,
  }) async {
    final base = _stripTrailingSlashes(webConsoleUrl);
    final candidates = <Uri>[
      Uri.parse('$base/api/admin/v1/auth/cli/exchange'),
      Uri.parse('$base/api/cli/token/exchange'),
      Uri.parse('$base/api/auth/cli/exchange'),
    ];

    http.Response? lastResponse;
    for (final exchangeUri in candidates) {
      final response = await _client.post(
        exchangeUri,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'code': code,
          'code_verifier': codeVerifier,
        }),
      );
      lastResponse = response;

      if (response.statusCode == 404) {
        continue;
      }
      if (response.statusCode >= 400) {
        throw AuthException(
          'Échec exchange (${response.statusCode}) : ${response.body}',
        );
      }

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      data['web_console_url'] = base;
      final rawRefreshUrl = data['token_refresh_url'] as String?;
      if (rawRefreshUrl != null && rawRefreshUrl.startsWith('/')) {
        data['token_refresh_url'] = '$base$rawRefreshUrl';
      } else if (rawRefreshUrl == null || rawRefreshUrl.isEmpty) {
        data['token_refresh_url'] = '$base/api/admin/v1/auth/cli/refresh';
      }
      return CliCredentials.fromJson(data);
    }

    throw AuthException(
      'Échec exchange (${lastResponse?.statusCode ?? 404}) : ${lastResponse?.body ?? "Endpoint introuvable"}',
    );
  }

  /// Rafraîchit le jeton s'il a expiré
  Future<CliCredentials> ensureFreshToken(CliCredentials credentials) async {
    if (!credentials.isExpired || credentials.refreshToken == null) {
      return credentials;
    }

    final base = credentials.webConsoleUrl != null
        ? _stripTrailingSlashes(credentials.webConsoleUrl!)
        : null;

    final candidates = <String>[];
    void addCandidate(String? url) {
      if (url != null && url.isNotEmpty && !candidates.contains(url)) {
        candidates.add(url);
      }
    }

    addCandidate(_resolveRefreshUrl(credentials.tokenRefreshUrl, base));
    if (base != null && base.isNotEmpty) {
      addCandidate('$base/api/admin/v1/auth/cli/refresh');
      addCandidate('$base/api/cli/token/refresh');
      addCandidate('$base/api/auth/cli/refresh');
    }

    if (candidates.isEmpty) {
      return credentials;
    }

    for (final refreshUrl in candidates) {
      try {
        final res = await _client.post(
          Uri.parse(refreshUrl),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'refresh_token': credentials.refreshToken,
            'tenant_id': credentials.tenantId,
            'username': credentials.username,
          }),
        );

        if (res.statusCode == 404) {
          continue;
        }
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body) as Map<String, dynamic>;
          data['web_console_url'] = base ?? credentials.webConsoleUrl;
          final rawRefresh = data['token_refresh_url'] as String?;
          if (rawRefresh != null && rawRefresh.startsWith('/') && base != null && base.isNotEmpty) {
            data['token_refresh_url'] = '$base$rawRefresh';
          } else if (rawRefresh == null || rawRefresh.isEmpty) {
            data['token_refresh_url'] = refreshUrl;
          }
          final refreshed = CliCredentials.fromJson(data);
          sessionManager.save(refreshed);
          return refreshed;
        }
        break;
      } catch (_) {
        break;
      }
    }

    return credentials;
  }

  String _generateRandomString(int length) {
    const chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~';
    final random = Random.secure();
    return List.generate(length, (_) => chars[random.nextInt(chars.length)]).join();
  }

  String _generateCodeVerifier() => _generateRandomString(64);

  String _generateCodeChallenge(String verifier) {
    final digest = sha256.convert(utf8.encode(verifier));
    return base64Url.encode(digest.bytes).replaceAll('=', '');
  }

  String _buildHtmlResponse({
    required bool success,
    required String title,
    required String message,
    String? redirectUrl,
  }) {
    final color = success ? '#38BFA8' : '#F43F5E';
    final redirectMeta = (success && redirectUrl != null)
        ? '<meta http-equiv="refresh" content="1;url=$redirectUrl">'
        : '';
    final redirectScript = (success && redirectUrl != null)
        ? '<script>setTimeout(function() { try { window.location.replace("$redirectUrl"); } catch(e) { window.location.href = "$redirectUrl"; } }, 700);</script>'
        : '';
    final redirectButton = (success && redirectUrl != null)
        ? '''<div style="margin-top: 24px;">
            <a href="$redirectUrl" style="display: inline-block; background: #0B443A; color: #ffffff; padding: 12px 24px; border-radius: 6px; text-decoration: none; font-weight: 600; font-size: 14px;">
              Accéder au Catalogue &amp; Clés Vault &rarr;
            </a>
            <p style="font-size: 12px; color: #38BFA8; margin-top: 12px; font-weight: 500;">
              Redirection automatique vers la console...
            </p>
          </div>'''
        : '';

    return '''<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <title>$title - TkushPatch</title>
  $redirectMeta
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; background: #070B13; color: #f8fafc; display: flex; align-items: center; justify-content: center; height: 100vh; margin: 0; }
    .card { background: #0B0F19; border: 1px solid #1E293B; border-radius: 8px; padding: 36px 32px; text-align: center; max-width: 460px; box-shadow: 0 4px 24px rgba(0,0,0,0.45); }
    .icon { width: 48px; height: 48px; margin: 0 auto 16px auto; border-radius: 8px; background: ${success ? 'rgba(11,68,58,0.28)' : 'rgba(244,63,94,0.15)'}; border: 1px solid ${success ? 'rgba(56,191,168,0.3)' : 'rgba(244,63,94,0.3)'}; display: flex; align-items: center; justify-content: center; font-size: 22px; color: $color; }
    h1 { color: #f8fafc; margin: 0 0 12px 0; font-size: 22px; font-weight: 700; }
    p { color: #94a3b8; font-size: 14px; line-height: 1.6; margin: 8px 0; }
    b { color: #f1f5f9; }
  </style>
</head>
<body>
  <div class="card">
    <div class="icon">${success ? '✓' : '✕'}</div>
    <h1>$title</h1>
    <p>$message</p>
    $redirectButton
  </div>
  $redirectScript
</body>
</html>''';
  }
}

class AuthException implements Exception {
  AuthException(this.message);
  final String message;
  @override
  String toString() => message;
}
