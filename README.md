<p align="center"><img src="docs/images/icon.png" width="128" alt="AgenticiDeviceControl"></p>

# AgenticiDeviceControl

<p align="center">
  <a href="https://mellamocarl.github.io/repo/add/sileo/"><img src="https://img.shields.io/badge/Add_to-Sileo-2F80ED?style=for-the-badge" alt="Add to Sileo"></a>
  <a href="https://mellamocarl.github.io/repo/add/zebra/"><img src="https://img.shields.io/badge/Add_to-Zebra-8E44AD?style=for-the-badge" alt="Add to Zebra"></a>
  <a href="https://mellamocarl.github.io/repo/add/cydia/"><img src="https://img.shields.io/badge/Add_to-Cydia-A0522D?style=for-the-badge" alt="Add to Cydia"></a>
</p>

Lets AI coding agents see and control the screen over SSH: screenshots, taps, swipes, typing and hardware buttons.

Agents like Claude Code or Codex can already install packages and run commands on a jailbroken device over SSH, but they cannot see what the tweak they just built looks like or tap through it. AgenticiDeviceControl adds the `aic` command so the agent can test the result on its own: take a screenshot, find the button, tap it, take another screenshot.

> **Made to work with the [agentic-ios-tweak-workflow](https://github.com/MeLlamoCarl/agentic-ios-tweak-workflow) skill.**
> The skill gives your agent (Claude Code, Codex, Gemini CLI and others) the whole tweak workflow:
> create the project, build, install, test on the device with `aic`, and publish. It installs
> alongside PoomSmart's [ios-logos-tweak](https://github.com/PoomSmart/ios-logos-tweak) for the hook
> code. You can also call `aic` from any agent or script on its own.

<p align="center">
  <img src="docs/images/tap-calculator.jpg" width="49%" alt="aic tap: 42 × 2 = 84 in Calculator">
  <img src="docs/images/type-search.jpg" width="49%" alt="aic type: searching Settings">
</p>
<p align="center"><sub>Left: <code>aic open com.apple.calculator</code> and seven <code>aic tap</code>. Right: <code>aic tap</code> on the search field, <code>aic type "Battery"</code>.</sub></p>

## Usage

Everything runs over SSH as root. Coordinates are UI points in the current orientation, which is exactly the pixel space of a default screenshot, so an agent can read a position off the image and tap it.

```bash
ssh root@<device> aic screenshot /tmp/screen.jpg   # 1194x834 on an 11" iPad in landscape
scp root@<device>:/tmp/screen.jpg .
ssh root@<device> aic tap 766 368
```

| Command | What it does |
| --- | --- |
| `aic screenshot [file.png\|file.jpg] [--full] [--native]` | Screen capture in points (`--full`: native pixels, `--native`: no rotation). |
| `aic record [seconds=3] [out.mp4] [--fps 30] [--audio] [--pid PID]` | Hardware H.264 recording (+ optional AAC system/process audio) and FPS/stutter/audio JSON metrics. |
| `aic audio [seconds=3] [out.m4a\|out.wav] [--pid PID]` | System-wide or per-PID audio capture with RMS/peak dBFS and silence metrics JSON. |
| `aic stream start\|stop\|status [--port 8765] [--fps 20] [--quality 0.7]` | Localhost-only HTTP MJPEG stream (forward over SSH). |
| `aic tap X Y` / `aic doubletap X Y` | Tap. |
| `aic longpress X Y [seconds]` | Touch and hold. |
| `aic swipe X1 Y1 X2 Y2 [seconds]` | Swipe, e.g. from the bottom edge to go home. |
| `aic drag X1 Y1 X2 Y2 [seconds] [hold]` | Hold, then move (rearranging icons, sliders). |
| `aic gesture <name> [options]` | Predefined multi-touch & system gestures (`control-center`, `notification-center`, `home`, `app-switcher`, `next-app`/`prev-app`, `spotlight`, `back`, `scroll up\|down\|left\|right [--fingers 1\|2]`, `pinch-in`/`pinch-out`, `rotate`) or `custom <file.json\|json>` (1–5 finger keyframes). |
| `aic rotate portrait\|landscape-left\|landscape-right\|upside-down\|auto` | Holds an orientation, even with the device lying flat (3 on iPhone; `upside-down` is iPad only). `auto` gives back the user's own rotation lock. |
| `aic touches on\|off\|status` | Toggle on-screen touch visualizer (numbered colored dots + trails for recordings; off by default, or pass `--show-touches` per command). |
| `aic type "text"` | Types with a virtual hardware keyboard; accents and emoji included. |
| `aic key return\|esc\|cmd+a\|...` | Keys and shortcuts. |
| `aic button home\|lock\|volup\|voldown\|mute` | Hardware buttons. `home` also wakes the screen. |
| `aic open <bundle id\|url>` | Opens an app or a URL such as `prefs:root=General`. |
| `aic info` | JSON with orientation, held orientation, rotation lock, size, frontmost app and lock state. |
| `aic respring [url]` | Restarts SpringBoard without locking the device, then opens `url`. |

### Limits

- The passcode screen is protected by iOS and captures as black. `aic` will not unlock the device for you: unlock it yourself (or set Auto-Lock to Never while you work).
- `aic respring` keeps the device unlocked because SpringBoard sends the relaunch itself, the same way a Respring button in a Settings panel does.

### Security

Anyone who can log in to the device as root over SSH can see and control the screen while the tweak is on. Change the default root password, and uninstall the tweak (or disable it with a tweak manager) when you do not need it.

## Installation

Add my repo to Sileo, Zebra or Cydia on your iPhone, iPad or iPod touch and install **AgenticiDeviceControl**:

```
https://mellamocarl.github.io/repo/
```

You can also download the `.deb` from [Releases](https://github.com/MeLlamoCarl/AgenticiDeviceControl/releases): `iphoneos-arm64` for rootless, `iphoneos-arm` for rootful.

## Requirements

- iOS 15 or later.
- Rootless or rootful jailbreak. Tested on an iPhone 11 with iOS 17.6.1 and an iPad Pro 11" with iPadOS 18.6 (Dopamine, rootless); the rootful package has not been tested on a device.
- OpenSSH on the device.

## Building

Requires [Theos](https://theos.dev).

```bash
make package FINALPACKAGE=1            # rootless (iphoneos-arm64)
make package FINALPACKAGE=1 ROOTFUL=1  # rootful (iphoneos-arm)
```

The package contains a SpringBoard tweak (screen capture, device state, respring), the `aic` tool in `cli/` (touch and key events through IOHID).

## Contact

- X: [@mellamocarl69](https://x.com/mellamocarl69)
- GitHub: [MeLlamoCarl](https://github.com/MeLlamoCarl)

## License

[MIT](LICENSE). © MeLlamoCarl.
