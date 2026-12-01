# Changelog

All notable public changes to the **TkushPatch** CLI, Flutter SDK (`tk_ota_push`), and Cloud Platform are documented in this file.

## 2.0.5

- **Official Portal & Documentation (`tkushpatch.app`):**
  - Linked `pub.dev` metadata to the official portal (`https://tkushpatch.app`), documentation (`https://docs.tkushpatch.app`), and Web Console (`https://console.tkushpatch.app`).

## 2.0.4

- **Official Domain Cutover (`tkushpatch.app`):**
  - Default CLI server and Web Console endpoints now target `https://tkushpatch.app` out of the box.

## 2.0.3

- **Interactive Post-Login Onboarding:**
  - `tkushpatch login` redirects automatically to the 4-step guided onboarding wizard (`app_id`, RSA public key, `shorebird.yaml` download, and first `release`/`patch` commands).

## 2.0.2

- **Reverse-Proxy CLI Token Refresh & Exchange:**
  - Added seamless token exchange and refresh routing with automatic fallback across production reverse-proxy and local environments.

## 2.0.1

- **Zero-Conflict Flutter Dependency Constraints:**
  - Broadened SDK dependency bounds (`archive`, `args`, `http`, `path`, `yaml`, `crypto`) to eliminate version resolution conflicts with popular Flutter packages (`pdf`, `lottie`, `flutter_launcher_icons`, `firebase_remote_config`) without requiring `dependency_overrides`.

## 2.0.0

- **TkushPatch v2 — Sovereign Flutter OTA & Fleet Governance:**
  - Dual CLI executables (`tkushpatch` and `tk-ota-push`).
  - Deterministic 8-character **N3 Support Short Code** (`readShortSupportCode()`, e.g. `#6959347F`) for instant device lookup and 1-click QA Canary allowlisting.
  - Unified Multi-ABI Logical Releases across Android (`aarch64`, `arm`, `x86_64`) and iOS (`aarch64`).
  - **4-Eyes Maker-Checker** approval workflow, `NativeIntegrityScanner` pre-flight DEX/Mach-O checks, and emergency Kill-Switch rollback.
