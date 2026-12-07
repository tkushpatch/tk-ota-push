import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:shorebird_code_push/shorebird_code_push.dart';

/// Politique OTA renvoyée par `GET /api/v1/patches/policy`.
class OtaUpdatePolicy {
  const OtaUpdatePolicy({
    required this.patchAvailable,
    this.patchNumber,
    required this.forceCriticalUpdate,
    required this.requireWifi,
    required this.channel,
  });

  final bool patchAvailable;
  final int? patchNumber;
  final bool forceCriticalUpdate;
  final bool requireWifi;
  final String channel;

  factory OtaUpdatePolicy.fromJson(Map<String, dynamic> json) {
    final rawNum = json['patch_number'];
    return OtaUpdatePolicy(
      patchAvailable: json['patch_available'] == true,
      patchNumber: rawNum is num ? rawNum.toInt() : null,
      forceCriticalUpdate: json['force_critical_update'] == true,
      requireWifi: json['require_wifi'] == true,
      channel: (json['channel'] as String?) ?? 'stable',
    );
  }
}

/// Phase courante du Splash Gate Force Update (100 % découplée de l'UI Flutter).
enum OtaSplashPhase {
  /// Vérification rapide (`GET /api/v1/patches/policy`, timeout court 3s).
  checking,

  /// Téléchargement + vérification cryptographique du patch critique en cours.
  downloading,

  /// Patch critique installé : redémarrage requis (automatique sur Android via `onAndroidRestart`,
  /// écran de demande de fermeture 100 % personnalisable sur iOS).
  restartRequired,

  /// Échec réseau pendant le téléchargement du patch critique (afficher un bouton `retry()`).
  error,

  /// Aucun patch critique requis (ou garde-fou anti-bootloop atteint) : afficher `MyApp()`.
  ready,
}

/// État immuable exposé par [OtaForceUpdateController] pour construire n'importe quel design Flutter.
class OtaSplashState {
  const OtaSplashState({
    required this.phase,
    this.targetPatchNumber,
    this.attempt = 0,
    this.errorMessage,
    this.policy,
    required this.isAndroid,
    required this.isIos,
  });

  final OtaSplashPhase phase;
  final int? targetPatchNumber;
  final int attempt;
  final String? errorMessage;
  final OtaUpdatePolicy? policy;
  final bool isAndroid;
  final bool isIos;
}

/// Contrôleur Headless de **Force Update au Splash** avec garde-fou anti-bootloop.
///
/// Conçu pour laisser le développeur Flutter designer **100 % de ses écrans et messages**
/// (splash de vérification, barre de téléchargement, écran de demande de fermeture iOS, erreur)
/// tout en gérant la sécurité, le timeout réseau, l'anti-bootloop et le redémarrage Android.
class OtaForceUpdateController {
  OtaForceUpdateController({
    required this.baseUrl,
    required this.appId,
    required this.releaseVersion,
    this.channel = 'stable',
    String? platform,
    this.arch = 'aarch64',
    this.clientId,
    Future<int?> Function()? currentPatchNumberProvider,
    Future<void> Function()? downloadUpdate,
    this.onAndroidRestart,
    this.storageDir,
    int maxBootloopAttempts = 2,
    this.checkTimeout = const Duration(seconds: 3),
    this.downloadTimeout = const Duration(seconds: 90),
    http.Client? httpClient,
    bool? isAndroidOverride,
  })  : maxBootloopAttempts = maxBootloopAttempts < 1 ? 1 : maxBootloopAttempts,
        _isAndroid = isAndroidOverride ?? Platform.isAndroid,
        _isIos = isAndroidOverride != null ? !isAndroidOverride : Platform.isIOS,
        platform = platform ??
            ((isAndroidOverride != null ? !isAndroidOverride : Platform.isIOS)
                ? 'ios'
                : 'android'),
        _currentPatchNumberProvider = currentPatchNumberProvider,
        _downloadUpdate = downloadUpdate,
        _httpClient = httpClient ?? http.Client(),
        _ownsClient = httpClient == null {
    _state = OtaSplashState(
      phase: OtaSplashPhase.checking,
      isAndroid: _isAndroid,
      isIos: _isIos,
    );
  }

  final String baseUrl;
  final String appId;
  final String releaseVersion;
  final String channel;
  final String platform;
  final String arch;
  final String? clientId;
  final Future<void> Function()? onAndroidRestart;
  final Directory? storageDir;
  final int maxBootloopAttempts;
  final Duration checkTimeout;
  final Duration downloadTimeout;

  final bool _isAndroid;
  final bool _isIos;
  final Future<int?> Function()? _currentPatchNumberProvider;
  final Future<void> Function()? _downloadUpdate;
  final http.Client _httpClient;
  final bool _ownsClient;

  final _controller = StreamController<OtaSplashState>.broadcast();
  final Map<String, int> _memoryAttempts = {};
  late OtaSplashState _state;
  Future<OtaSplashState>? _inFlight;
  bool _disposed = false;

  OtaSplashState get currentState => _state;
  Stream<OtaSplashState> get stream => _controller.stream;

  void _emit(OtaSplashState next) {
    _state = next;
    if (!_disposed && !_controller.isClosed) {
      _controller.add(next);
    }
  }

  /// Interroge `GET /api/v1/patches/policy` pour connaître la stratégie active.
  Future<OtaUpdatePolicy?> fetchPolicy({int? currentPatchNumber}) async {
    final normalizedBase = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    final query = <String, String>{
      'app_id': appId,
      'release_version': releaseVersion,
      'channel': channel,
      'platform': platform,
      'arch': arch,
      if (clientId != null && clientId!.isNotEmpty) 'client_id': clientId!,
      if (currentPatchNumber != null) 'current_patch': '$currentPatchNumber',
    };
    final uri = Uri.parse('$normalizedBase/api/v1/patches/policy')
        .replace(queryParameters: query);

    final res = await _httpClient.get(uri, headers: {'Accept': 'application/json'}).timeout(checkTimeout);
    if (res.statusCode != 200) return null;
    final decoded = jsonDecode(res.body);
    if (decoded is! Map<String, dynamic>) return null;
    return OtaUpdatePolicy.fromJson(decoded);
  }

  /// Lance la séquence complète au démarrage (protégée contre la ré-entrance / double clic).
  Future<OtaSplashState> start() {
    if (_disposed) return Future.value(_state);
    final existing = _inFlight;
    if (existing != null) return existing;
    final future = _runFlow();
    _inFlight = future;
    future.whenComplete(() {
      if (identical(_inFlight, future)) {
        _inFlight = null;
      }
    });
    return future;
  }

  Future<OtaSplashState> _runFlow() async {
    // Si le moteur Shorebird natif n'est pas embarqué (build debug / émulateur sans Shorebird),
    // laisser démarrer l'app normalement pour éviter tout faux restartRequired.
    if (_downloadUpdate == null && !ShorebirdUpdater().isAvailable) {
      _emit(OtaSplashState(
        phase: OtaSplashPhase.ready,
        isAndroid: _isAndroid,
        isIos: _isIos,
      ));
      return _state;
    }

    _emit(OtaSplashState(
      phase: OtaSplashPhase.checking,
      isAndroid: _isAndroid,
      isIos: _isIos,
    ));

    int? currentPatch;
    try {
      currentPatch = await _readCurrentPatchNumber();
    } catch (_) {
      currentPatch = null;
    }
    if (_disposed) return _state;

    OtaUpdatePolicy? policy;
    try {
      policy = await fetchPolicy(currentPatchNumber: currentPatch);
    } catch (_) {
      // Fail-open si hors-ligne / timeout au check : ne jamais briquer l'application
      _emit(OtaSplashState(
        phase: OtaSplashPhase.ready,
        isAndroid: _isAndroid,
        isIos: _isIos,
      ));
      return _state;
    }
    if (_disposed) return _state;

    if (policy == null ||
        !policy.patchAvailable ||
        !policy.forceCriticalUpdate ||
        policy.patchNumber == null) {
      _emit(OtaSplashState(
        phase: OtaSplashPhase.ready,
        policy: policy,
        isAndroid: _isAndroid,
        isIos: _isIos,
      ));
      return _state;
    }

    final targetPatch = policy.patchNumber!;
    if (currentPatch != null && currentPatch >= targetPatch) {
      _emit(OtaSplashState(
        phase: OtaSplashPhase.ready,
        policy: policy,
        isAndroid: _isAndroid,
        isIos: _isIos,
      ));
      return _state;
    }

    // Garde-fou anti-bootloop : max N tentatives d'application pour un même (appId, channel, releaseVersion, patchNumber)
    final attempts = _readAttemptCount(policy.channel, targetPatch);
    if (attempts >= maxBootloopAttempts) {
      _emit(OtaSplashState(
        phase: OtaSplashPhase.ready,
        targetPatchNumber: targetPatch,
        attempt: attempts,
        policy: policy,
        isAndroid: _isAndroid,
        isIos: _isIos,
      ));
      return _state;
    }

    final nextAttempt = attempts + 1;
    _emit(OtaSplashState(
      phase: OtaSplashPhase.downloading,
      targetPatchNumber: targetPatch,
      attempt: nextAttempt,
      policy: policy,
      isAndroid: _isAndroid,
      isIos: _isIos,
    ));

    try {
      await _performDownload(policy.channel).timeout(downloadTimeout);
    } catch (e) {
      // Ne pas incrémenter le compteur anti-bootloop sur échec réseau temporaire :
      // l'utilisateur doit pouvoir cliquer sur "Réessayer" sans contourner la mise à jour critique.
      _emit(OtaSplashState(
        phase: OtaSplashPhase.error,
        targetPatchNumber: targetPatch,
        attempt: nextAttempt,
        errorMessage: 'Échec du téléchargement de la mise à jour critique.',
        policy: policy,
        isAndroid: _isAndroid,
        isIos: _isIos,
      ));
      return _state;
    }
    if (_disposed) return _state;

    // Téléchargement réussi : on enregistre la tentative d'application avant redémarrage
    _writeAttemptCount(policy.channel, targetPatch, nextAttempt);

    _emit(OtaSplashState(
      phase: OtaSplashPhase.restartRequired,
      targetPatchNumber: targetPatch,
      attempt: nextAttempt,
      policy: policy,
      isAndroid: _isAndroid,
      isIos: _isIos,
    ));

    // Redémarrage automatique sur Android uniquement si callback fourni (conforme Play Store).
    // Sur iOS : ne jamais faire exit(0) (App Store Guideline 2.5.1) -> afficher l'écran custom restartRequired.
    if (_isAndroid && onAndroidRestart != null && !_disposed) {
      try {
        await onAndroidRestart!();
      } catch (_) {
        // Reste proprement sur l'état restartRequired si le redémarrage natif échoue
      }
    }

    return _state;
  }

  /// Relance le téléchargement depuis l'écran d'erreur personnalisé du développeur.
  Future<OtaSplashState> retry() => start();

  Future<int?> _readCurrentPatchNumber() async {
    final provider = _currentPatchNumberProvider;
    if (provider != null) {
      return provider();
    }
    final updater = ShorebirdUpdater();
    if (!updater.isAvailable) return null;
    final patch = await updater.readCurrentPatch();
    return patch?.number;
  }

  Future<void> _performDownload(String targetChannel) async {
    final downloader = _downloadUpdate;
    if (downloader != null) {
      await downloader();
      return;
    }
    final updater = ShorebirdUpdater();
    if (!updater.isAvailable) return;
    await updater.update(track: UpdateTrack(targetChannel));
  }

  File? get _guardFile =>
      storageDir != null ? File(p.join(storageDir!.path, '.tk_ota_bootloop_guard.json')) : null;

  String _guardKey(String targetChannel, int patchNumber) =>
      '$appId:$targetChannel:$releaseVersion:$patchNumber';

  int _readAttemptCount(String targetChannel, int patchNumber) {
    final key = _guardKey(targetChannel, patchNumber);
    final file = _guardFile;
    if (file != null && file.existsSync()) {
      try {
        final map = jsonDecode(file.readAsStringSync());
        if (map is Map) {
          final v = map[key];
          if (v is num) return v.toInt();
        }
      } catch (_) {}
    }
    return _memoryAttempts[key] ?? 0;
  }

  void _writeAttemptCount(String targetChannel, int patchNumber, int count) {
    final key = _guardKey(targetChannel, patchNumber);
    _memoryAttempts[key] = count;
    final file = _guardFile;
    if (file != null) {
      try {
        Map<String, dynamic> data = {};
        if (file.existsSync()) {
          final decoded = jsonDecode(file.readAsStringSync());
          if (decoded is Map<String, dynamic>) data = decoded;
        }
        data[key] = count;
        file.parent.createSync(recursive: true);
        file.writeAsStringSync(jsonEncode(data));
      } catch (_) {}
    }
  }

  void dispose() {
    _disposed = true;
    _controller.close();
    if (_ownsClient) {
      _httpClient.close();
    }
  }
}
