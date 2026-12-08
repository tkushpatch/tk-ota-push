import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

/// Résultat du `lookup` d'une Release sur le serveur.
class ReleaseInfo {
  ReleaseInfo(
    this.baseSha256Hash, {
    this.id,
    this.assetsManifestHash,
    this.pubspecLockHash,
    this.nativeCodeHash,
  });
  final String? id;
  final String? baseSha256Hash;
  final String? assetsManifestHash;
  final String? pubspecLockHash;
  final String? nativeCodeHash;
}

class OtaApiException implements Exception {
  OtaApiException(this.statusCode, this.body);
  final int statusCode;
  final String body;
  @override
  String toString() => 'HTTP $statusCode : $body';
}

/// Client du Control Plane Spring Boot (`/api/admin/v1`).
class OtaApiClient {
  OtaApiClient(
    this.baseUrl, {
    this.apiKey,
    http.Client? client,
    bool? useChunkedUpload,
    this.chunkSizeBytes = defaultChunkSizeBytes,
    this.retryBaseDelay = const Duration(seconds: 2),
    this.pollInterval = const Duration(milliseconds: 1500),
  })  : _useChunkedUpload = useChunkedUpload ?? (client == null),
        _client = client ?? http.Client();

  final String baseUrl;
  final String? apiKey;
  final bool _useChunkedUpload;
  final int chunkSizeBytes;
  final Duration retryBaseDelay;
  final Duration pollInterval;
  final http.Client _client;

  Map<String, String> get _headers =>
      {if (apiKey != null && apiKey!.isNotEmpty) 'Authorization': 'Bearer $apiKey'};

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.parse('$baseUrl/api/admin/v1$path').replace(queryParameters: query);

  /// Clé publique RSA (Base64 PKCS#1) à graver dans `shorebird.yaml`.
  Future<String?> fetchPublicKey() async {
    try {
      final res = await _client.get(_uri('/crypto/public-key'), headers: _headers);
      if (res.statusCode != 200) return null;
      return (jsonDecode(res.body) as Map<String, dynamic>)['patch_public_key']
          as String?;
    } on SocketException {
      return null;
    }
  }

  /// `null` si la Release n'existe pas, sinon son empreinte de référence.
  Future<ReleaseInfo?> lookupRelease({
    required String appId,
    required String version,
    required String platform,
    required String arch,
  }) async {
    final res = await _client.get(
      _uri('/releases/lookup', {
        'app_id': appId,
        'release_version': version,
        'platform': platform,
        'arch': arch,
      }),
      headers: _headers,
    );
    if (res.statusCode == 404) return null;
    if (res.statusCode != 200) throw OtaApiException(res.statusCode, res.body);
    final json = jsonDecode(res.body) as Map<String, dynamic>;
    return ReleaseInfo(
      json['baseSha256Hash'] as String?,
      id: json['id'] as String?,
      assetsManifestHash: json['assetsManifestHash'] as String?,
      pubspecLockHash: json['pubspecLockHash'] as String?,
      nativeCodeHash: json['nativeCodeHash'] as String?,
    );
  }

  Future<String> registerRelease({
    required String appId,
    required String version,
    required String platform,
    required String arch,
    required String pubspecLockHash,
    String? assetsManifestHash,
    String? nativeCodeHash,
    required File file,
    File? symbolsFile,
    String? tenantId,
    void Function(int bytesSent, int totalBytes)? onUploadProgress,
    void Function()? onUploadComplete,
  }) =>
      _multipart(
        '/releases',
        {
          'app_id': appId,
          'release_version': version,
          'platform': platform,
          'arch': arch,
          'pubspec_lock_hash': pubspecLockHash,
          if (assetsManifestHash != null && assetsManifestHash.isNotEmpty)
            'assets_manifest_hash': assetsManifestHash,
          if (nativeCodeHash != null && nativeCodeHash.isNotEmpty)
            'native_code_hash': nativeCodeHash,
          if (tenantId != null && tenantId.isNotEmpty) 'tenant_id': tenantId,
        },
        file,
        symbolsFile: symbolsFile,
        onUploadProgress: onUploadProgress,
        onUploadComplete: onUploadComplete,
      );

  Future<String> submitPatch({
    required String appId,
    required String version,
    required String channel,
    required String platform,
    required String arch,
    required String pubspecLockHash,
    String? assetsManifestHash,
    String? nativeCodeHash,
    required int rolloutPercentage,
    required bool autoApprove,
    required File file,
    File? symbolsFile,
    String? tenantId,
    String? message,
    String? gitCommit,
    List<String>? allowedCountries,
    void Function(int bytesSent, int totalBytes)? onUploadProgress,
    void Function()? onUploadComplete,
  }) =>
      _multipart(
        '/patches',
        {
          'app_id': appId,
          'release_version': version,
          'channel': channel,
          'platform': platform,
          'arch': arch,
          'pubspec_lock_hash': pubspecLockHash,
          if (assetsManifestHash != null && assetsManifestHash.isNotEmpty)
            'assets_manifest_hash': assetsManifestHash,
          if (nativeCodeHash != null && nativeCodeHash.isNotEmpty)
            'native_code_hash': nativeCodeHash,
          'rollout_percentage': '$rolloutPercentage',
          'auto_approve': '$autoApprove',
          if (tenantId != null && tenantId.isNotEmpty) 'tenant_id': tenantId,
          if (message != null && message.isNotEmpty) 'message': message,
          if (gitCommit != null && gitCommit.isNotEmpty) 'git_commit': gitCommit,
          if (allowedCountries != null && allowedCountries.isNotEmpty)
            'allowed_countries': allowedCountries.join(','),
        },
        file,
        symbolsFile: symbolsFile,
        onUploadProgress: onUploadProgress,
        onUploadComplete: onUploadComplete,
      );

  /// Taille d'un morceau d'upload résumable (4 MiB — passe largement sous les 100s Cloudflare).
  static const int defaultChunkSizeBytes = 4 * 1024 * 1024;

  Future<String> _multipart(
    String path,
    Map<String, String> fields,
    File file, {
    File? symbolsFile,
    void Function(int bytesSent, int totalBytes)? onUploadProgress,
    void Function()? onUploadComplete,
  }) async {
    final rawBinary = await file.readAsBytes();
    final gzBinary = gzip.encode(rawBinary);
    final List<int>? gzSymbols = (symbolsFile != null && symbolsFile.existsSync())
        ? gzip.encode(await symbolsFile.readAsBytes())
        : null;

    // En production, utiliser l'upload par morceaux résumable (4 MiB) + finalisation asynchrone
    // pour éliminer définitivement HTTP 524 (timeout 100s Cloudflare) sur iOS et Android.
    if (_useChunkedUpload) {
      final kind = path == '/releases' ? 'RELEASE' : 'PATCH';
      final chunkedResult = await _tryChunkedResumableUpload(
        kind: kind,
        fields: fields,
        fileBytes: gzBinary,
        symbolsBytes: gzSymbols,
        onUploadProgress: onUploadProgress,
        onUploadComplete: onUploadComplete,
        chunkSize: chunkSizeBytes,
      );
      if (chunkedResult != null) {
        return chunkedResult;
      }
      // Repli transparent si un ancien serveur ne supporte pas encore /api/admin/v1/uploads/init (404)
    }

    final req = http.MultipartRequest('POST', _uri(path))
      ..headers.addAll(_headers)
      ..fields.addAll(fields)
      ..files.add(http.MultipartFile.fromBytes(
        'file',
        gzBinary,
        filename: '${p.basename(file.path)}.gz',
      ));
    if (gzSymbols != null && symbolsFile != null) {
      req.files.add(http.MultipartFile.fromBytes(
        'symbols_file',
        gzSymbols,
        filename: '${p.basename(symbolsFile.path)}.gz',
      ));
    }

    if (onUploadProgress == null && onUploadComplete == null) {
      final res = await http.Response.fromStream(await _client.send(req));
      if (res.statusCode >= 400) throw OtaApiException(res.statusCode, res.body);
      return res.body;
    }

    final totalBytes = req.contentLength;
    final byteStream = req.finalize();
    const chunkSize = 32 * 1024;
    int sentBytes = 0;

    Stream<List<int>> chunkedProgressStream() async* {
      onUploadProgress?.call(0, totalBytes);
      await for (final chunk in byteStream) {
        for (var offset = 0; offset < chunk.length; offset += chunkSize) {
          final end = (offset + chunkSize < chunk.length)
              ? offset + chunkSize
              : chunk.length;
          final slice = chunk.sublist(offset, end);
          yield slice;
          sentBytes += slice.length;
          onUploadProgress?.call(sentBytes, totalBytes);
        }
      }
      onUploadComplete?.call();
    }

    final streamedReq = http.StreamedRequest('POST', req.url)
      ..headers.addAll(req.headers)
      ..contentLength = totalBytes;

    final responseFuture = _client.send(streamedReq);
    await streamedReq.sink.addStream(chunkedProgressStream());
    await streamedReq.sink.close();

    final res = await http.Response.fromStream(await responseFuture);
    if (res.statusCode >= 400) throw OtaApiException(res.statusCode, res.body);
    return res.body;
  }

  /// Upload résumable par morceaux de 4 MiB (avec 3 tentatives par morceau) + finalisation asynchrone (`202` + polling).
  /// Retourne `null` uniquement si le serveur répond `404` sur `/uploads/init` (serveur legacy).
  Future<String?> _tryChunkedResumableUpload({
    required String kind,
    required Map<String, String> fields,
    required List<int> fileBytes,
    List<int>? symbolsBytes,
    void Function(int bytesSent, int totalBytes)? onUploadProgress,
    void Function()? onUploadComplete,
    int chunkSize = defaultChunkSizeBytes,
  }) async {
    final fileChunkCount = (fileBytes.length / chunkSize).ceil().clamp(1, 128);
    final symbolsLen = symbolsBytes?.length ?? 0;
    final symbolsChunkCount = symbolsLen > 0 ? (symbolsLen / chunkSize).ceil().clamp(1, 128) : 0;
    final totalBytes = fileBytes.length + symbolsLen;

    // 1. Initialisation de la session d'upload
    final initPayload = jsonEncode({
      'kind': kind,
      'metadata': fields,
      'fileTotalBytes': fileBytes.length,
      'fileChunkCount': fileChunkCount,
      'fileSha256': sha256.convert(fileBytes).toString(),
      'symbolsTotalBytes': symbolsLen,
      'symbolsChunkCount': symbolsChunkCount,
      if (symbolsBytes != null && symbolsBytes.isNotEmpty)
        'symbolsSha256': sha256.convert(symbolsBytes).toString(),
      'chunkSizeBytes': chunkSize,
    });

    final initRes = await _client.post(
      _uri('/uploads/init'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: initPayload,
    );
    if (initRes.statusCode == 404 || initRes.statusCode == 405) {
      return null; // serveur legacy -> fallback multipart
    }
    if (initRes.statusCode >= 400) {
      throw OtaApiException(initRes.statusCode, initRes.body);
    }

    final initData = jsonDecode(initRes.body) as Map<String, dynamic>;
    final uploadId = initData['uploadId'] as String;
    final effectiveChunkSize = (initData['chunkSizeBytes'] as int?) ?? chunkSize;

    // 2. Upload de chaque morceau (file puis symbols) avec 3 tentatives automatiques par morceau
    int uploadedSoFar = 0;
    onUploadProgress?.call(0, totalBytes);

    Future<void> uploadPart(String partName, List<int> bytes) async {
      final count = (bytes.length / effectiveChunkSize).ceil();
      for (var i = 0; i < count; i++) {
        final start = i * effectiveChunkSize;
        final end = (start + effectiveChunkSize < bytes.length)
            ? start + effectiveChunkSize
            : bytes.length;
        final slice = bytes.sublist(start, end);

        const maxAttempts = 3;
        for (var attempt = 1; attempt <= maxAttempts; attempt++) {
          try {
            final res = await _client.put(
              _uri('/uploads/$uploadId/chunks', {'part': partName, 'index': '$i'}),
              headers: {
                ..._headers,
                'Content-Type': 'application/octet-stream',
              },
              body: slice,
            );
            if (res.statusCode >= 200 && res.statusCode < 300) {
              break;
            }
            if (res.statusCode < 500 || attempt == maxAttempts) {
              throw OtaApiException(res.statusCode, res.body);
            }
          } on OtaApiException {
            rethrow;
          } catch (e) {
            if (attempt == maxAttempts) rethrow;
          }
          await Future<void>.delayed(retryBaseDelay * attempt);
        }
        uploadedSoFar += slice.length;
        onUploadProgress?.call(uploadedSoFar, totalBytes);
      }
    }

    await uploadPart('file', fileBytes);
    if (symbolsBytes != null && symbolsBytes.isNotEmpty) {
      await uploadPart('symbols', symbolsBytes);
    }
    onUploadComplete?.call();

    // 3. Déclenchement de la finalisation asynchrone (`202 Accepted`)
    final completeRes = await _client.post(
      _uri('/uploads/$uploadId/complete'),
      headers: _headers,
    );
    if (completeRes.statusCode >= 400) {
      throw OtaApiException(completeRes.statusCode, completeRes.body);
    }

    // 4. Polling de statut jusqu'à COMPLETED ou FAILED (max 10 minutes)
    final deadline = DateTime.now().add(const Duration(minutes: 10));
    var consecutivePollErrors = 0;
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(pollInterval);
      http.Response statusRes;
      try {
        statusRes = await _client.get(
          _uri('/uploads/$uploadId/status'),
          headers: _headers,
        );
      } catch (_) {
        consecutivePollErrors++;
        if (consecutivePollErrors >= 3) rethrow;
        continue;
      }
      if (statusRes.statusCode >= 500) {
        consecutivePollErrors++;
        if (consecutivePollErrors >= 3) {
          throw OtaApiException(statusRes.statusCode, statusRes.body);
        }
        continue;
      }
      consecutivePollErrors = 0;
      if (statusRes.statusCode >= 400) {
        throw OtaApiException(statusRes.statusCode, statusRes.body);
      }
      final statusData = jsonDecode(statusRes.body) as Map<String, dynamic>;
      final status = (statusData['status'] as String?) ?? '';
      if (status == 'COMPLETED') {
        if (statusData.containsKey('result')) {
          return jsonEncode(statusData['result']);
        }
        return (statusData['resultRaw'] as String?) ?? statusRes.body;
      }
      if (status == 'FAILED') {
        final code = (statusData['errorStatus'] as int?) ?? 500;
        final errMsg = (statusData['error'] as String?) ?? 'Traitement serveur échoué';
        throw OtaApiException(code, errMsg);
      }
    }
    throw OtaApiException(504, 'Délai dépassé lors de la finalisation asynchrone du serveur.');
  }

  Future<String> promotePatch({
    required String patchId,
    required String targetChannel,
    String? tenantId,
  }) async {
    final res = await _client.post(
      _uri('/patches/$patchId/promote', {
        'target_channel': targetChannel,
        if (tenantId != null && tenantId.isNotEmpty) 'tenant_id': tenantId,
      }),
      headers: _headers,
    );
    if (res.statusCode >= 400) throw OtaApiException(res.statusCode, res.body);
    return res.body;
  }

  /// Télécharge le fichier .symbols exact rattaché à un Patch (Défi 12.1).
  Future<List<int>> downloadPatchSymbols({
    required String patchId,
    String? tenantId,
  }) async {
    final res = await _client.get(
      _uri('/patches/$patchId/symbols', {
        if (tenantId != null && tenantId.isNotEmpty) 'tenant_id': tenantId,
      }),
      headers: _headers,
    );
    if (res.statusCode >= 400) throw OtaApiException(res.statusCode, res.body);
    return res.bodyBytes;
  }

  /// Télécharge le fichier .symbols de référence rattaché à une Release (Défi 12.1).
  Future<List<int>> downloadReleaseSymbols({
    required String releaseId,
    String? tenantId,
  }) async {
    final res = await _client.get(
      _uri('/releases/$releaseId/symbols', {
        if (tenantId != null && tenantId.isNotEmpty) 'tenant_id': tenantId,
      }),
      headers: _headers,
    );
    if (res.statusCode >= 400) throw OtaApiException(res.statusCode, res.body);
    return res.bodyBytes;
  }

  /// Upload résumable par morceaux du bundle de liaison iOS (`App` + `diff_base` + `supplement/`)
  /// afin de permettre le patching iOS multi-machines.
  Future<String?> uploadIosLinkBundle({
    required String releaseId,
    required String appId,
    required String version,
    required File zipFile,
    String? tenantId,
    void Function(int bytesSent, int totalBytes)? onUploadProgress,
    void Function()? onUploadComplete,
  }) async {
    final bytes = await zipFile.readAsBytes();
    return _tryChunkedResumableUpload(
      kind: 'IOS_LINK_BUNDLE',
      fields: {
        'release_id': releaseId,
        'app_id': appId,
        'release_version': version,
        if (tenantId != null && tenantId.isNotEmpty) 'tenant_id': tenantId,
      },
      fileBytes: bytes,
      onUploadProgress: onUploadProgress,
      onUploadComplete: onUploadComplete,
      chunkSize: chunkSizeBytes,
    );
  }

  /// Télécharge le bundle de liaison iOS archivé sur le serveur et vérifie son empreinte SHA-256.
  /// Retourne `null` si aucun bundle n'est disponible (`404`).
  Future<List<int>?> downloadIosLinkBundle({
    required String releaseId,
    String? tenantId,
  }) async {
    final res = await _client.get(
      _uri('/releases/$releaseId/ios-link-bundle', {
        if (tenantId != null && tenantId.isNotEmpty) 'tenant_id': tenantId,
      }),
      headers: _headers,
    );
    if (res.statusCode == 404) return null;
    if (res.statusCode >= 400) throw OtaApiException(res.statusCode, res.body);
    final expectedSha = res.headers['x-bundle-sha256']?.trim().toLowerCase();
    if (expectedSha == null || !RegExp(r'^[a-f0-9]{64}$').hasMatch(expectedSha)) {
      throw OtaApiException(
        502,
        'En-tête d\'intégrité X-Bundle-Sha256 absent ou invalide pour le bundle de liaison iOS.',
      );
    }
    final actualSha = sha256.convert(res.bodyBytes).toString().toLowerCase();
    if (actualSha != expectedSha) {
      throw OtaApiException(
        502,
        'Intégrité du bundle de liaison iOS corrompue (SHA-256 attendu: $expectedSha, reçu: $actualSha).',
      );
    }
    return res.bodyBytes;
  }

  void close() => _client.close();
}
