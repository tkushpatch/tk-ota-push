/// SDK mobile du package `tk_ota_push`.
///
/// La CLI de déploiement (`bin/tk_ota_push.dart`) n'est volontairement PAS
/// exportée ici : elle n'est jamais embarquée dans l'application mobile.
library;

export 'package:shorebird_code_push/shorebird_code_push.dart'
    show UpdateStatus, UpdateTrack, Patch;

export 'src/assets/ota_asset_manager.dart';
export 'src/environment/ota_environment.dart';
export 'src/gatekeeper/force_update_controller.dart';
export 'src/gatekeeper/remote_config_gatekeeper.dart';
export 'src/models/ota_remote_config.dart';
export 'src/security/ota_security_shield.dart';
export 'src/tk_ota_push_sdk.dart';
