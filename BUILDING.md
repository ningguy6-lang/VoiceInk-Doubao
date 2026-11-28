# Building VoiceInk (Community Modified Edition)

> Based on [Beingpax/VoiceInk](https://github.com/Beingpax/VoiceInk) (GPL-3.0). Modified on `2026-11-28`.

## Requirements

- macOS 15.0 or later
- Xcode with Swift 6.2 or later and Command Line Tools
- Git
- CMake (`brew install cmake`, required for building `whisper.xcframework` on first setup)

## Local Build

```bash
git clone https://github.com/ningguy6-lang/VoiceInk-Doubao.git
cd VoiceInk-Doubao
make local
open ~/Downloads/VoiceInk.app
```

`make local` prepares `whisper.xcframework` in `~/VoiceInk-Dependencies`, builds Release in `.local-build`, and copies `VoiceInk.app` to `~/Downloads`.

It uses `LocalBuild.xcconfig`, `VoiceInk.local.entitlements`, and the `LOCAL_BUILD` Swift flag. Without an override, it automatically prefers:
1. A single `Apple Development` signing identity;
2. A local self-signed Code Signing certificate named `VoiceInk Local Signing` (or a single valid code signing identity);
3. Ad-hoc signing (`-`) as a fallback.

### Avoid Re-granting Accessibility Permissions on Every Rebuild (Recommended)

Ad-hoc signing (`-`) binds macOS TCC permissions (Accessibility / Input Monitoring) to the exact binary `cdhash`, which changes on every rebuild. Creating a **local self-signed Code Signing certificate** once binds TCC to the stable certificate fingerprint instead:

1. Open **Keychain Access** (`钥匙串访问`) → menu bar **Keychain Access → Certificate Assistant → Create a Certificate...**
2. Name: `VoiceInk Local Signing`
3. Identity Type: **Self Signed Root**
4. Certificate Type: **Code Signing** → Click **Create**
5. Double-click `VoiceInk Local Signing` in the `login` keychain → expand **Trust** → set **Code Signing** to **Always Trust**.
6. Rebuild with `make local` (it automatically detects `VoiceInk Local Signing`). After granting Accessibility **one final time**, all future rebuilds keep permissions automatically.

Choose an identity explicitly:

```bash
make local LOCAL_CODESIGN_IDENTITY="<SHA or name>"
```

Force ad-hoc signing:

```bash
make local LOCAL_CODESIGN_IDENTITY=-
```

### Local Build Notes

- **No iCloud / auto-updates / remote announcements / license checks**: All credentials and data remain strictly local.
- **Credential storage (`LOCAL_BUILD`)**: To prevent repeated macOS Login Keychain password prompts under ad-hoc signing, `LOCAL_BUILD` stores API keys in an owner-only (`0600`) local file at `~/Library/Application Support/com.prakashjoshipax.VoiceInk/local-credentials.json` (directory `0700`). Non-`LOCAL_BUILD` signed builds use the local Data Protection Keychain.
- **Accessibility permission after rebuild**: Ad-hoc builds produce a new code hash on every rebuild. If global shortcuts stop responding after rebuilding, reset stale TCC records and re-approve `~/Downloads/VoiceInk.app` in **System Settings → Privacy & Security → Accessibility**:

  ```bash
  tccutil reset Accessibility com.prakashjoshipax.VoiceInk
  tccutil reset ListenEvent com.prakashjoshipax.VoiceInk
  ```

## Other Commands

- `make check` — verify required tools
- `make whisper` — prepare `whisper.xcframework`
- `make build` — build the standard Debug configuration
- `make dev` — build and launch `VoiceInk Dev.app`
- `make run` — launch `~/Downloads/VoiceInk.app`, or the first app found in DerivedData
- `make clean` — remove `~/VoiceInk-Dependencies`
- `make help` — list all commands

## Build with Xcode

```bash
make setup
open VoiceInk.xcodeproj
```

Select the `VoiceInk` scheme. If you do not have an Apple Developer Team configured, use `make local` for ad-hoc Release builds. `LOCAL_BUILD` applies through `make local` / `LocalBuild.xcconfig`.

## Troubleshooting

- Run `make check` to verify the required tools.
- If `xcode-select -p` points to Command Line Tools instead of Xcode, export `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` (or your Xcode path) before running `make local`.
- Run `make whisper` if `whisper.xcframework` is missing.
- If several Apple Development identities exist, set `LOCAL_CODESIGN_IDENTITY` explicitly.
