import 'dart:async';
import 'dart:io';

/// Formate un nombre d'octets en unité lisible (B, KB, MB, GB).
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// Formate une durée en secondes ou minutes+secondes.
String formatDuration(Duration d) {
  final ms = d.inMilliseconds;
  if (ms < 1000) return '${ms}ms';
  final secs = ms / 1000.0;
  if (secs < 60) return '${secs.toStringAsFixed(1)}s';
  final mins = d.inMinutes;
  final remSec = (d.inSeconds % 60).toString().padLeft(2, '0');
  return '${mins}m${remSec}s';
}

/// Construit une barre ASCII de progression `[████████░░░░░░░░░░░░] 40%`.
String renderProgressBar(double ratio, {int width = 20}) {
  final clamped = ratio.isNaN ? 0.0 : ratio.clamp(0.0, 1.0);
  final filled = (clamped * width).round();
  final empty = width - filled;
  final pct = (clamped * 100).round();
  return '[${'█' * filled}${'░' * empty}] ${pct.toString().padLeft(3)}%';
}

/// Afficheur de progression unifié pour toutes les étapes de `tk_ota_push`.
///
/// - En mode interactif (`stdout` + TTY), met à jour les barres de transfert sur une seule ligne (`\r`).
/// - En mode non-TTY (CI/CD, tests avec `StringBuffer`), émet des jalons propres (0%, 25%, 50%, 75%, 100%).
/// - En mode `--json`, reste strictement silencieux pour préserver la sortie JSON brute.
class CliProgressReporter {
  CliProgressReporter({
    required this.out,
    this.quiet = false,
    bool? isInteractive,
  }) : isInteractive = isInteractive ?? (identical(out, stdout) && stdout.hasTerminal);

  final StringSink out;
  final bool quiet;
  final bool isInteractive;

  static const List<String> _spinnerFrames = ['⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏'];

  Timer? _spinnerTimer;
  Stopwatch? _activeWatch;
  int _spinnerIndex = 0;
  int _lastMilestonePct = -1;
  bool _lineDirty = false;

  /// Affiche l'en-tête d'une étape globale `[k/N] 50% [██████████░░░░░░░░░░] Libellé`.
  void startStep(int step, int totalSteps, String label) {
    stopSpinner();
    if (quiet) return;
    _clearLineIfNeeded();
    final ratio = totalSteps > 0 ? step / totalSteps : 1.0;
    out.writeln('[$step/$totalSteps] ${renderProgressBar(ratio, width: 16)} $label');
  }

  /// Clôture une étape avec son temps d'exécution.
  void completeStep(int step, int totalSteps, Duration elapsed, {String? detail}) {
    stopSpinner();
    if (quiet) return;
    _clearLineIfNeeded();
    final suffix = (detail != null && detail.isNotEmpty) ? ' — $detail' : '';
    out.writeln('  ✓ [$step/$totalSteps] Terminé en ${formatDuration(elapsed)}$suffix');
  }

  /// Met à jour la barre de progression d'un transfert (upload ou download) avec débit.
  void updateTransfer(
    String label,
    int transferred,
    int total, {
    required Stopwatch elapsedWatch,
  }) {
    if (quiet || total <= 0) return;
    final ratio = (transferred / total).clamp(0.0, 1.0);
    final pct = (ratio * 100).round();
    final sec = elapsedWatch.elapsedMilliseconds / 1000.0;
    final speed = sec > 0.05 ? '${formatBytes((transferred / sec).round())}/s' : '-- KB/s';
    final line =
        '  $label ${renderProgressBar(ratio)} • ${formatBytes(transferred)} / ${formatBytes(total)} • $speed';

    if (isInteractive) {
      out.write('\r$line\x1B[K');
      _lineDirty = true;
    } else {
      final milestone = (pct ~/ 25) * 25;
      if (milestone > _lastMilestonePct || pct == 100) {
        _lastMilestonePct = milestone;
        out.writeln(line);
      }
    }
  }

  /// Termine la ligne de transfert courant et réinitialise les jalons.
  void finishTransfer(String label, int totalBytes, Duration elapsed) {
    if (quiet) return;
    _lastMilestonePct = -1;
    final sec = elapsed.inMilliseconds / 1000.0;
    final speed = sec > 0.05 ? '${formatBytes((totalBytes / sec).round())}/s' : '-- KB/s';
    final line =
        '  ✓ $label ${renderProgressBar(1.0)} • ${formatBytes(totalBytes)} (${formatDuration(elapsed)}, $speed)';
    if (isInteractive) {
      out.write('\r$line\x1B[K\n');
      _lineDirty = false;
    } else {
      out.writeln(line);
    }
  }

  /// Démarre un spinner animé (ex. pendant que le serveur calcule le diff BIDIFF10 + Vault + S3).
  void startSpinner(String message) {
    stopSpinner();
    if (quiet) return;
    _activeWatch = Stopwatch()..start();
    _spinnerIndex = 0;

    if (!isInteractive) {
      out.writeln('  ⏳ $message...');
      return;
    }

    void render() {
      final frame = _spinnerFrames[_spinnerIndex % _spinnerFrames.length];
      _spinnerIndex++;
      final elapsedStr = formatDuration(_activeWatch!.elapsed);
      out.write('\r  $frame $message ($elapsedStr)\x1B[K');
      _lineDirty = true;
    }

    render();
    _spinnerTimer = Timer.periodic(const Duration(milliseconds: 120), (_) => render());
  }

  /// Arrête le spinner actif et affiche optionnellement une ligne de succès.
  void stopSpinner({String? doneMessage}) {
    final timer = _spinnerTimer;
    _spinnerTimer = null;
    timer?.cancel();

    final watch = _activeWatch;
    _activeWatch = null;
    watch?.stop();

    if (quiet) return;
    if (doneMessage != null && doneMessage.isNotEmpty) {
      final elapsedStr = watch != null ? ' (${formatDuration(watch.elapsed)})' : '';
      if (isInteractive) {
        out.write('\r  ✓ $doneMessage$elapsedStr\x1B[K\n');
        _lineDirty = false;
      } else {
        out.writeln('  ✓ $doneMessage$elapsedStr');
      }
    } else {
      _clearLineIfNeeded();
    }
  }

  void _clearLineIfNeeded() {
    if (_lineDirty && isInteractive) {
      out.write('\r\x1B[K');
      _lineDirty = false;
    }
  }
}
