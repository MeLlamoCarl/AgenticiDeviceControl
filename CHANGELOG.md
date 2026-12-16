# Changelog

All notable maintainer updates and merged community contributions to `AgenticiDeviceControl` are documented here.

## Unreleased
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
