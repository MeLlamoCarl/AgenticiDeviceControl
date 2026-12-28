# Changelog

All notable maintainer updates and merged community contributions to `AgenticiDeviceControl` are documented here.

## 1.2.1 (unreleased)
- Fixed `home`, `app-switcher`, `back` and one-finger `next-app`/`prev-app` on iPhones without a Home button: touches that start at a screen edge are now flagged as edge touches.
- `next-app`/`prev-app` default to one finger on iPhone (three on iPad).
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
