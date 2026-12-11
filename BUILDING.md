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

`make local-build` prepares `whisper.xcframework` in `~/VoiceInk-Dependencies`, builds with `LocalBuild.xcconfig` and `VoiceInk.local.entitlements`, and verifies the signature of `.local-build/Build/Products/Release/VoiceInk.app`. `make local` also copies the verified app to `~/Downloads`.

### Keep the same signing identity across local updates

On the first signed build, the Makefile looks for a single Apple Development identity, then for a certificate named `VoiceInk Local Signing`, then for a single remaining valid identity. It saves the selected certificate fingerprint in `~/Library/Application Support/VoiceInk Signing/LocalSigning.xcconfig` and links it to this checkout. Debug, Release and hosted unit tests reuse that certificate. On a Mac with an older Release-only pin, the next Make build adds the Debug setting with the same fingerprint. The build stops if the saved identity is missing or a different one is requested.

To create a local code-signing identity on a Mac that has none, use Keychain Access:

1. Open **Keychain Access** (`钥匙串访问`) → menu bar **Keychain Access → Certificate Assistant → Create a Certificate...**
2. Name: `VoiceInk Local Signing`
3. Identity Type: **Self Signed Root**
4. Certificate Type: **Code Signing** → Click **Create**
5. Double-click `VoiceInk Local Signing` in the `login` keychain → expand **Trust** → set **Code Signing** to **Always Trust**.
6. Build with `make local`, install the app, and grant it Accessibility when macOS asks. Using the same app identifier and signing identity lets macOS recognize subsequent updates. [Apple’s guide to code signing requirements](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)

To select or deliberately change the saved identity, use its full certificate fingerprint or unique name:

```bash
make pin-signing LOCAL_CODESIGN_IDENTITY="<fingerprint or name>"
```

An explicit `make local-build LOCAL_CODESIGN_IDENTITY=-` is available for testing on a Mac with no saved identity. A pinned build rejects this override.

### Local Build Notes

- **No iCloud / auto-updates / remote announcements / license checks**: All credentials and data remain strictly local.
- **Credential storage (`LOCAL_BUILD`)**: To prevent repeated macOS Login Keychain password prompts under ad-hoc signing, `LOCAL_BUILD` stores API keys in an owner-only (`0600`) local file at `~/Library/Application Support/com.prakashjoshipax.VoiceInk/local-credentials.json` (directory `0700`). Non-`LOCAL_BUILD` signed builds use the local Data Protection Keychain.
- macOS may request Accessibility again when moving from an ad-hoc build or a release signed with another certificate. Enable the installed VoiceInk in **System Settings → Privacy & Security → Accessibility** if prompted.

## Other Commands

- `make check` — verify required tools
- `make whisper` — prepare `whisper.xcframework`
- `make build` and `make dev` — build and verify the signed Release `VoiceInk.app`. Use `make run` to open it.
- `make local-test` — run unit regressions in a temporary, noninteractive XCTest host with isolated storage. The command cleans up the host and test home on exit. Reports are saved in `.local-build/TestResults`.
- `make run` — verify and open the installed app in `/Applications`, with fallbacks to `~/Downloads` and this checkout's Release build
- `make clean` — remove `~/VoiceInk-Dependencies`
- `make help` — list all commands

## Build with Xcode

```bash
make setup
open VoiceInk.xcodeproj
```

The `VoiceInk` scheme runs the signed Release. Debug is reserved for XCTest. For unit regressions, use `make local-test`. UI automation is available by explicitly enabling `VoiceInkUITests` in the scheme.

## Troubleshooting

- Run `make check` to verify the required tools.
- If `xcode-select -p` points to Command Line Tools instead of Xcode, export `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` (or your Xcode path) before running `make local`.
- Run `make whisper` if `whisper.xcframework` is missing.
- If several signing identities match, use `make pin-signing LOCAL_CODESIGN_IDENTITY="<fingerprint>"` to select one.
