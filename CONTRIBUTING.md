# Contributing to AgenticiDeviceControl

Community contributions are welcome — new `aic` subcommands, gestures, iOS version fixes, and device-specific improvements.

## Private-first, copy-never-move workflow

1. Keep local experiments or custom gesture JSON files in this repo's gitignored `local/` folder (or `~/.config/agentic-ios-tweak-workflow/local/`). Pulling upstream updates will never overwrite them.
2. When a feature or fix is ready to share, **copy** (do not move) a clean version into a new branch on your fork and open a Pull Request.
3. Keep your `local/` copy until the PR is merged and pulled from upstream so nothing is lost if the PR is declined or revised.

## Security & safety rules

- **Localhost-only networking**: any socket or HTTP/UDP server (such as `aic stream` or the touch overlay) must bind strictly to `127.0.0.1` — never expose remote listeners.
- **Justify new entitlements and hooks**: any change to `cli/ent.plist` or new SpringBoard/daemon hooks in `Tweak.x` must explain why it is needed and confirm it cannot crash SpringBoard or lock the device.
- **No credentials or passcodes**: never read Keychain secrets, type passcodes, or exfiltrate user data.
- **Source only**: do not commit prebuilt `.deb` packages, binaries, or personal device data (IPs, hostnames, logs, screenshots).
- **Explicit user approval**: agents must show the exact diff and ask the user before pushing or opening a PR.

## What to include in your PR

- What the new capability or fix does.
- Which devices, iOS versions, and jailbreaks (rootless / rootful) it helps and was tested on.
- Verification output from a real jailbroken device.
