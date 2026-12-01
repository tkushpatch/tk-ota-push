# `tk-ota-push` — Deployment CLI & Flutter OTA SDK

**Package:** [`pub.dev/packages/tk_ota_push`](https://pub.dev/packages/tk_ota_push) · **Documentation:** [https://docs.tkushpatch.app](https://docs.tkushpatch.app) · **Issues:** [github.com/tkushpatch/tkushpatch/issues](https://github.com/tkushpatch/tkushpatch/issues)

---

## Overview

`tk_ota_push` combines two capabilities in one zero-conflict Dart/Flutter package:

1. **`tkushpatch` Deployment CLI:** Registers App Store / Google Play baseline releases, verifies native ABI/DEX/Mach-O compatibility, and publishes signed OTA patches with progressive rollout and country targeting.
2. **Flutter Runtime SDK:** Wraps the native OTA updater with a 3-step Remote Config Gatekeeper, Wi-Fi / forced update policies, N3 Support Short Codes (`#8CHAR`), and `OtaAssetManager` hot-swappable remote assets.

> *Source code for the platform toolchain is maintained privately; the compiled/published Dart package is distributed via [`pub.dev`](https://pub.dev/packages/tk_ota_push).*

---

## CLI Reference

```bash
# Install or upgrade globally
dart pub global activate tk_ota_push

# Authenticate via browser PKCE flow
tkushpatch login
tkushpatch whoami

# Lock a Store baseline release (Android AAB / iOS IPA)
tkushpatch release -p android --artifact aab
tkushpatch release -p ios --artifact ipa --export-method app-store

# Ship a progressive patch (20% rollout restricted to specific ISO countries)
tkushpatch patch -p android --rollout 20 --countries "SN,CI,FR" -m "Fix payment receipt layout"

# Stage a patch for 4-Eyes Security Officer approval
tkushpatch patch --channel staging --staged -m "Hotfix release"
tkushpatch promote --patch-id <PATCH_UUID> --to-channel stable
```

---

## Key SDK Capabilities

- **3-Step Remote Config Gatekeeper:** Combine Firebase Remote Config (or any custom flag provider) with OTA patch readiness before activating a feature.
- **Deterministic N3 Support Code (`readShortSupportCode()`):** Generates an 8-character identifier (e.g. `#6959347F`) from the device UUID with zero external dependencies, searchable directly in `console.tkushpatch.app` for instant QA Canary enrollment or diagnostics.
- **Zero Dependency Conflicts:** Wide constraint bounds (`http`, `archive`, `crypto`, `args`, `yaml`) tested in CI against `pdf`, `lottie`, `flutter_launcher_icons`, and `firebase_remote_config` without `dependency_overrides`.
