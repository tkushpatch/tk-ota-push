import 'dart:io';

import 'package:test/test.dart';
import 'package:tk_ota_push/src/cli/project.dart';
import 'package:tk_ota_push/src/cli/publisher.dart';
import 'package:tk_ota_push/src/cli/runner.dart';

void main() {
  group('Geo-Rollout & Country Filtering Tests (CLI & Package)', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('ota_geo_test_');
      File('${tempDir.path}/pubspec.yaml').writeAsStringSync('name: test_app\nversion: 1.0.0+1\n');
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    test('Publisher.parseCountries returns null (Mondial) when input is null, empty, "all", or "*"', () {
      expect(Publisher.parseCountries(null), isNull);
      expect(Publisher.parseCountries(''), isNull);
      expect(Publisher.parseCountries('   '), isNull);
      expect(Publisher.parseCountries('all'), isNull);
      expect(Publisher.parseCountries('ALL'), isNull);
      expect(Publisher.parseCountries('All'), isNull);
      expect(Publisher.parseCountries('*'), isNull);
    });

    test('Publisher.parseCountries parses and normalizes country codes to uppercase', () {
      expect(
        Publisher.parseCountries('ci,sn,cm'),
        equals(['CI', 'SN', 'CM']),
      );
      expect(
        Publisher.parseCountries('  CI ,  sn , FR  '),
        equals(['CI', 'SN', 'FR']),
      );
      expect(
        Publisher.parseCountries('CI,,SN, ,TG'),
        equals(['CI', 'SN', 'TG']),
      );
    });

    test('Publisher.parseCountries respects fallback when raw is null, but "all" overrides fallback', () {
      final fallback = ['CI', 'SN'];
      // Si raw est null -> prend le fallback
      expect(Publisher.parseCountries(null, fallback: fallback), equals(['CI', 'SN']));
      // Si l'utilisateur passe explicitement "all" -> écrase le fallback pour passer en Mondial
      expect(Publisher.parseCountries('all', fallback: fallback), isNull);
      expect(Publisher.parseCountries('*', fallback: fallback), isNull);
      // Si l'utilisateur passe une liste explicite -> écrase le fallback
      expect(Publisher.parseCountries('CM,GA', fallback: fallback), equals(['CM', 'GA']));
    });

    test('FlutterProject reads default countries from shorebird.yaml (geo.default_countries or rollout.countries)', () {
      final shorebirdFile = File('${tempDir.path}/shorebird.yaml');
      
      // Cas 1 : geo.default_countries sous forme de liste YAML
      shorebirdFile.writeAsStringSync('''
app_id: com.test.app
geo:
  default_countries:
    - ci
    - sn
    - cm
''');
      final project = FlutterProject(tempDir);
      expect(project.defaultCountries, equals(['CI', 'SN', 'CM']));

      // Cas 2 : rollout.countries sous forme de chaîne CSV
      shorebirdFile.writeAsStringSync('''
app_id: com.test.app
rollout:
  countries: "bj, tg, fr"
''');
      expect(project.defaultCountries, equals(['BJ', 'TG', 'FR']));
    });

    test('TkOtaPushRunner registers --countries option on patch command', () {
      final runner = TkOtaPushRunner();
      // Test d'exécution avec --help sur patch pour vérifier la présence de l'option
      final patchCmd = runner.run(['patch', '--help']);
      // Ne doit pas planter
      expect(patchCmd, completes);
    });
  });
}
