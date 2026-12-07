/// Type de connectivité réseau de l'appareil (compatible `connectivity_plus`).
enum OtaConnectivityType {
  wifi,
  ethernet,
  mobile,
  none,
}

/// État courant des conditions physiques de l'appareil (Réseau & Batterie).
class OtaDeviceConditions {
  const OtaDeviceConditions({
    required this.connectivity,
    this.batteryPercentage = 100,
    this.isCharging = false,
  });

  final OtaConnectivityType connectivity;
  final int batteryPercentage;
  final bool isCharging;

  bool get isUnmeteredWifi =>
      connectivity == OtaConnectivityType.wifi ||
      connectivity == OtaConnectivityType.ethernet;

  bool get isOnline => connectivity != OtaConnectivityType.none;
}

/// Port d'inspection de la connectivité (`connectivity_plus`) et de la batterie.
abstract class OtaEnvironmentMonitor {
  Future<OtaDeviceConditions> checkConditions();
}

/// Implémentation par défaut (configurable ou branchable sur `connectivity_plus`).
class DefaultOtaEnvironmentMonitor implements OtaEnvironmentMonitor {
  const DefaultOtaEnvironmentMonitor({
    this.defaultConnectivity = OtaConnectivityType.wifi,
    this.defaultBatteryPercentage = 100,
  });

  final OtaConnectivityType defaultConnectivity;
  final int defaultBatteryPercentage;

  @override
  Future<OtaDeviceConditions> checkConditions() async {
    return OtaDeviceConditions(
      connectivity: defaultConnectivity,
      batteryPercentage: defaultBatteryPercentage,
    );
  }
}

/// Port de planification de tâche différée en arrière-plan (`workmanager`).
///
/// Lorsqu'une mise à jour silencieuse (`force_update: false`) est différée parce que
/// l'utilisateur est sur données mobiles (3G/4G) ou a une batterie faible, le SDK
/// enregistre une tâche différée qui s'exécutera dès que le Wi-Fi et la batterie seront disponibles.
abstract class OtaBackgroundScheduler {
  Future<void> scheduleSilentUpdateTask({
    required String taskUniqueName,
    required bool requireWifi,
    required bool requireBatteryNotLow,
  });
}

/// Implémentation en mémoire par défaut pour tracer les tâches `workmanager` planifiées.
class InMemoryOtaBackgroundScheduler implements OtaBackgroundScheduler {
  final List<String> scheduledTasks = [];

  @override
  Future<void> scheduleSilentUpdateTask({
    required String taskUniqueName,
    required bool requireWifi,
    required bool requireBatteryNotLow,
  }) async {
    scheduledTasks.add(
      '$taskUniqueName(wifi=$requireWifi, batteryNotLow=$requireBatteryNotLow)',
    );
  }
}
