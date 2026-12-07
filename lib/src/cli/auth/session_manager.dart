import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Gestionnaire de session locale (`~/.tk_ota_push/credentials.json`).
class SessionManager {
  SessionManager({Directory? homeDir})
      : _homeDir = homeDir ?? _defaultHomeDir();

  final Directory _homeDir;

  static Directory _defaultHomeDir() {
    final home = Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        '.';
    return Directory(p.join(home, '.tk_ota_push'));
  }

  File get file => File(p.join(_homeDir.path, 'credentials.json'));

  bool get exists => file.existsSync();

  /// Charge les identifiants stockés ou null si inexistant / corrompu.
  CliCredentials? load() {
    if (!exists) return null;
    try {
      final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      return CliCredentials.fromJson(json);
    } catch (_) {
      return null;
    }
  }

  /// Sauvegarde les identifiants en restreignant les permissions (chmod 600 sur POSIX).
  void save(CliCredentials credentials) {
    if (!_homeDir.existsSync()) {
      _homeDir.createSync(recursive: true);
    }
    file.writeAsStringSync('${jsonEncode(credentials.toJson())}\n');
    if (!Platform.isWindows) {
      try {
        Process.runSync('chmod', ['600', file.path]);
      } catch (_) {}
    }
  }

  /// Supprime la session locale.
  void clear() {
    if (file.existsSync()) {
      file.deleteSync();
    }
  }
}

/// Modèle des identifiants d'une session CLI active.
class CliCredentials {
  CliCredentials({
    required this.accessToken,
    this.refreshToken,
    required this.expiresAt,
    required this.tenantId,
    required this.username,
    this.sub,
    this.roles = const [],
    this.tokenRefreshUrl,
    this.webConsoleUrl,
  });

  final String accessToken;
  final String? refreshToken;
  final DateTime expiresAt;
  final String tenantId;
  final String username;
  final String? sub;
  final List<String> roles;
  final String? tokenRefreshUrl;
  final String? webConsoleUrl;

  bool get isExpired => DateTime.now().isAfter(expiresAt.subtract(const Duration(seconds: 30)));

  Map<String, dynamic> toJson() => {
        'access_token': accessToken,
        'refresh_token': refreshToken,
        'expires_at': expiresAt.toIso8601String(),
        'tenant_id': tenantId,
        'username': username,
        'sub': sub,
        'roles': roles,
        'token_refresh_url': tokenRefreshUrl,
        'web_console_url': webConsoleUrl,
      };

  factory CliCredentials.fromJson(Map<String, dynamic> json) {
    final expiresAt = json['expires_at'] != null
        ? DateTime.parse(json['expires_at'] as String)
        : DateTime.now().add(Duration(seconds: (json['expires_in'] as int?) ?? 300));
    final user = json['user'] as Map<String, dynamic>?;

    return CliCredentials(
      accessToken: (json['access_token'] as String?) ?? '',
      refreshToken: json['refresh_token'] as String?,
      expiresAt: expiresAt,
      tenantId: (json['tenant_id'] as String?) ?? 'default-tenant',
      username: (json['username'] as String?) ??
          (user?['username'] as String?) ??
          'unknown',
      sub: (json['sub'] as String?) ?? (user?['sub'] as String?),
      roles: (json['roles'] as List<dynamic>?)?.cast<String>() ??
          (user?['roles'] as List<dynamic>?)?.cast<String>() ??
          const [],
      tokenRefreshUrl: json['token_refresh_url'] as String?,
      webConsoleUrl: json['web_console_url'] as String?,
    );
  }
}
