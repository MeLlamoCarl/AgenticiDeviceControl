# Changelog

All notable maintainer updates and merged community contributions to `AgenticiDeviceControl` are documented here.

## 1.3.0 (2026-12-28)
- Added `aic rotate portrait|landscape-left|landscape-right|upside-down|auto` (upside-down on iPad only). It works with the device lying flat, saves the user's rotation lock and restores it with `auto` or after a respring.
- Added `forcedOrientation` and `rotationLock` to `aic info`.
- `aic info` now fails when SpringBoard does not answer (safe mode) instead of printing old data.
- `aic respring` rejects a value that is not a URL: it left the respring screen stuck.
- Fixed `home`, `app-switcher` and one-finger `next-app`/`prev-app` on iPhones without a Home button and on iPadOS 18, and `back` on iPhone: touches that start at a screen edge are now flagged as edge touches.
- `next-app`/`prev-app` use one finger by default (three-finger swipes do nothing on iPadOS 18).
- Fixed `aic type` with accents and emoji: sent as a Unicode HID event instead of the pasteboard, so there is no paste permission prompt.
- Fixed `aic record --audio` when the output path is in a root-only folder: no video was written.
- Added community contribution workflow (`CONTRIBUTING.md`, PR template, gitignored `local/` folder, and maintainer `CHANGELOG.md`).

## 1.2.0 (2026-12-16)
- Added multi-touch gesture engine (`aic gesture`) with 1- to 5-finger HID injection interpolated at 60 Hz (`control-center`, `notification-center`, `home`, `app-switcher`, `next-app`/`prev-app`, `spotlight`, `back`, `scroll`, `pinch-in`/`pinch-out`, `rotate`).
- Added custom JSON keyframe gestures (`aic gesture custom <file.json|json>`).
- Added optional SpringBoard touch visualizer overlay (`aic touches on|off|status` / `--show-touches`), off by default.

## 1.1.0 (2026-12-15)
- Added `aic record` (hardware H.264 MP4 + FPS/freeze/stutter JSON metrics) and localhost-only `aic stream` (MJPEG).
- Added system and per-PID audio capture (`aic audio` and `aic record --audio`) via private `ATAudioTap` + `AudioQueue`, with objective dBFS/silence metrics.
- Fixed `aic record` and `aic stream` orientation on landscape-scanout iPads.

## 1.0.0 (2026-12-05)
- Initial release: `aic` CLI + SpringBoard tweak for screenshots, touches, typing, buttons, app launching, and unlocked respring over SSH.
