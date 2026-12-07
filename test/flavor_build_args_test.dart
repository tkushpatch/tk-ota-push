import 'dart:io';

import 'package:args/args.dart';
import 'package:test/test.dart';
import 'package:tk_ota_push/src/cli/api_client.dart';
import 'package:tk_ota_push/src/cli/project.dart';
import 'package:tk_ota_push/src/cli/publisher.dart';

void main() {
  group('Advanced Flutter Build & Flavor Arguments', () {
    late Directory tempDir;
    late FlutterProject dummyProject;
    late OtaApiClient dummyApi;
    late Toolchain dummyToolchain;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('ota_flavor_test_');
      File('${tempDir.path}/pubspec.yaml').writeAsStringSync('name: test_app\nversion: 1.0.0+1\n');
      dummyProject = FlutterProject(tempDir);
      dummyApi = OtaApiClient('http://localhost:8080');
      dummyToolchain = Toolchain(
        flutter: 'flutter',
        dart: 'dart',
        engineRevision: 'abc1234',
        flutterDir: '/fake/flutter',
      );
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    test('commonFlutterBuildArgs constructs correct argument list', () {
      final publisher = Publisher(
        project: dummyProject,
        api: dummyApi,
        toolchain: dummyToolchain,
        appId: 'com.example.app',
        channel: 'stable',
        autoApprove: true,
        rollout: 100,
        out: stdout,
        flavor: 'dev',
        target: 'lib/main_dev.dart',
        dartDefines: ['API_URL=https://api.dev.bank.com', 'DEBUG=true'],
        dartDefineFiles: ['env/dev.json'],
        artifact: 'ipa',
        exportMethod: 'ad-hoc',
        buildName: '2.1.0',
        buildNumber: '42',
        passThroughArgs: ['--no-tree-shake-icons', '--verbose'],
      );

      final args = publisher.commonFlutterBuildArgs();

      expect(args, containsAllInOrder(['--flavor', 'dev']));
      expect(args, containsAllInOrder(['-t', 'lib/main_dev.dart']));
      expect(args, containsAllInOrder(['--dart-define', 'API_URL=https://api.dev.bank.com']));
      expect(args, containsAllInOrder(['--dart-define', 'DEBUG=true']));
      expect(args, contains('--dart-define-from-file=env/dev.json'));
      expect(args, containsAllInOrder(['--build-name', '2.1.0']));
      expect(args, containsAllInOrder(['--build-number', '42']));
      expect(args, contains('--no-tree-shake-icons'));
      expect(args, contains('--verbose'));
    });

    test('addCommonOptions registers all flavor and build flags correctly', () {
      final parser = ArgParser();
      addCommonOptions(parser);

      final parsed = parser.parse([
        '--flavor', 'prod',
        '-t', 'lib/main_prod.dart',
        '--dart-define', 'ENV=prod',
        '--dart-define', 'REGION=eu',
        '--dart-define-from-file', 'env/prod.json',
        '--artifact', 'aab',
        '--export-method', 'app-store',
        '--build-name', '1.5.0',
        '--build-number', '10',
      ]);

      expect(parsed['flavor'], equals('prod'));
      expect(parsed['target'], equals('lib/main_prod.dart'));
      expect(parsed['dart-define'], equals(['ENV=prod', 'REGION=eu']));
      expect(parsed['dart-define-from-file'], equals(['env/prod.json']));
      expect(parsed['artifact'], equals('aab'));
      expect(parsed['export-method'], equals('app-store'));
      expect(parsed['build-name'], equals('1.5.0'));
      expect(parsed['build-number'], equals('10'));
    });
  });
}
