import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tk_ota_push/src/cli/api_client.dart';

void main() {
  group('OtaApiClient chunked resumable upload', () {
    late Directory tmpDir;
    late File binaryFile;

    setUp(() async {
      tmpDir = await Directory.systemTemp.createTemp('tk_ota_chunked_test_');
      binaryFile = File(p.join(tmpDir.path, 'out.vmcode'));
      // Données peu compressibles pour forcer plusieurs morceaux
      final bytes = List<int>.generate(1200, (i) => (i * 37 + 13) & 0xFF);
      await binaryFile.writeAsBytes(bytes);
    });

    tearDown(() async {
      if (tmpDir.existsSync()) {
        await tmpDir.delete(recursive: true);
      }
    });

    test('splits into chunks, retries transient 502, polls 202 until COMPLETED', () async {
      final receivedChunks = <int, List<int>>{};
      var chunk1Attempts = 0;
      var statusPolls = 0;
      var completedCalled = false;
      final progressEvents = <(int, int)>[];

      final mockClient = MockClient((req) async {
        final path = req.url.path;
        if (req.method == 'POST' && path.endsWith('/uploads/init')) {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          expect(body['kind'], 'PATCH');
          expect(body['fileChunkCount'], greaterThan(1));
          expect(body['fileSha256'], isNotEmpty);
          return http.Response(
            jsonEncode({
              'uploadId': '11111111-1111-1111-1111-111111111111',
              'chunkSizeBytes': body['chunkSizeBytes'],
              'status': 'UPLOADING',
            }),
            201,
          );
        }
        if (req.method == 'PUT' && path.contains('/uploads/') && path.endsWith('/chunks')) {
          final idx = int.parse(req.url.queryParameters['index']!);
          if (idx == 1) {
            chunk1Attempts++;
            if (chunk1Attempts == 1) {
              return http.Response('Bad Gateway', 502);
            }
          }
          receivedChunks[idx] = req.bodyBytes;
          return http.Response(jsonEncode({'index': idx, 'receivedBytes': req.bodyBytes.length}), 200);
        }
        if (req.method == 'POST' && path.endsWith('/complete')) {
          return http.Response(jsonEncode({'status': 'PROCESSING'}), 202);
        }
        if (req.method == 'GET' && path.endsWith('/status')) {
          statusPolls++;
          if (statusPolls == 1) {
            return http.Response(jsonEncode({'status': 'PROCESSING'}), 200);
          }
          return http.Response(
            jsonEncode({
              'status': 'COMPLETED',
              'result': {'patchNumber': 2, 'status': 'APPROVED_AND_SIGNED'},
            }),
            200,
          );
        }
        return http.Response('Unexpected ${req.method} $path', 500);
      });

      final api = OtaApiClient(
        'https://console.tkushpatch.app',
        apiKey: 'tk_test',
        client: mockClient,
        useChunkedUpload: true,
        chunkSizeBytes: 256,
        retryBaseDelay: const Duration(milliseconds: 10),
        pollInterval: const Duration(milliseconds: 10),
      );

      final result = await api.submitPatch(
        appId: 'com.sara.newSara.tk',
        version: '4.0.0+84',
        channel: 'stable',
        platform: 'ios',
        arch: 'aarch64',
        pubspecLockHash: 'hash',
        rolloutPercentage: 100,
        autoApprove: true,
        file: binaryFile,
        onUploadProgress: (sent, total) => progressEvents.add((sent, total)),
        onUploadComplete: () => completedCalled = true,
      );

      expect(chunk1Attempts, 2);
      expect(statusPolls, 2);
      expect(completedCalled, isTrue);
      expect(receivedChunks.length, greaterThan(1));
      expect(progressEvents.first.$1, 0);
      expect(progressEvents.last.$1, progressEvents.last.$2);
      final parsed = jsonDecode(result) as Map<String, dynamic>;
      expect(parsed['patchNumber'], 2);
    });

    test('falls back transparently to legacy multipart when server returns 404 on /uploads/init', () async {
      var legacyMultipartCalled = false;

      final mockClient = MockClient((req) async {
        if (req.method == 'POST' && req.url.path.endsWith('/uploads/init')) {
          return http.Response('Not Found', 404);
        }
        if (req.method == 'POST' && req.url.path.endsWith('/patches')) {
          legacyMultipartCalled = true;
          return http.Response(jsonEncode({'patchNumber': 9}), 201);
        }
        return http.Response('Unexpected', 500);
      });

      final api = OtaApiClient(
        'https://legacy.example.com',
        apiKey: 'tk_test',
        client: mockClient,
        useChunkedUpload: true,
        chunkSizeBytes: 256,
      );

      final result = await api.submitPatch(
        appId: 'com.demo',
        version: '1.0.0',
        channel: 'stable',
        platform: 'android',
        arch: 'aarch64',
        pubspecLockHash: 'hash',
        rolloutPercentage: 100,
        autoApprove: true,
        file: binaryFile,
      );

      expect(legacyMultipartCalled, isTrue);
      expect((jsonDecode(result) as Map<String, dynamic>)['patchNumber'], 9);
    });
  });
}
