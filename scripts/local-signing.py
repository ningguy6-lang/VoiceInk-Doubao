"""Resolve and verify the signing identity for local VoiceInk builds."""
import fcntl
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

BUNDLE_ID = "com.prakashjoshipax.VoiceInk"
PIN = Path.home() / "Library/Application Support/VoiceInk Signing/LocalSigning.xcconfig"
CHECKOUT_PIN = Path(__file__).resolve().parents[1] / ".voiceink-signing.xcconfig"
RELEASE_SETTING = "CODE_SIGN_IDENTITY[sdk=macosx*][config=Release]"
DEBUG_SETTING = "CODE_SIGN_IDENTITY[sdk=macosx*][config=Debug]"
FINGERPRINT = r"[0-9A-Fa-f]{40}"


def pin_settings(fingerprint):
    return (f"{RELEASE_SETTING} = {fingerprint}\n{DEBUG_SETTING} = {fingerprint}\n"
            f"VOICEINK_PINNED_SIGNER = {fingerprint}\nCODE_SIGN_STYLE = Manual\n"
            "VOICEINK_SIGNING_CONFIGURATION = Local\n")


def read_pin(allow_missing=False):
    try:
        settings = PIN.read_text()
    except FileNotFoundError:
        if CHECKOUT_PIN.is_symlink() and not allow_missing:
            raise ValueError("The saved VoiceInk signing configuration is missing. Restore it or run make pin-signing.")
        return None, False
    matches = re.findall(r"^" + re.escape(RELEASE_SETTING) + r" = (" + FINGERPRINT + r")$", settings, re.MULTILINE)
    if len(matches) != 1:
        raise ValueError(f"Invalid signing fingerprint in {PIN}")
    fingerprint = matches[0].upper()
    lines = settings.splitlines()
    debug = [line for line in lines if line.startswith(DEBUG_SETTING)]
    if debug and debug != [f"{DEBUG_SETTING} = {matches[0]}"]:
        raise ValueError(f"Conflicting Debug and Release signing identities in {PIN}")
    return fingerprint, all(line in lines for line in pin_settings(fingerprint).splitlines())


def link_checkout():
    # Xcode reads this same pin when -xcconfig LocalBuild.xcconfig is passed directly.
    try:
        CHECKOUT_PIN.symlink_to(PIN)
    except FileExistsError:
        if not CHECKOUT_PIN.is_symlink() or CHECKOUT_PIN.resolve() != PIN.resolve():
            raise ValueError(f"Unexpected local configuration at {CHECKOUT_PIN}")


def identities():
    result = subprocess.check_output(["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"], text=True)
    pattern = r'^\s*\d+\)\s+(' + FINGERPRINT + r')\s+"(.*)"\s*$'
    return {sha.upper(): name for sha, name in re.findall(pattern, result, re.MULTILINE)}


def select(valid, requested):
    if requested:
        candidates = [sha for sha, name in valid.items() if sha == requested.upper() or name == requested]
    else:
        candidates = [sha for sha, name in valid.items() if name.startswith("Apple Development: ")]
        if not candidates:
            candidates = [sha for sha, name in valid.items() if name == "VoiceInk Local Signing"] or list(valid)
    if len(candidates) != 1:
        if requested:
            raise ValueError(f"Expected one valid code-signing identity matching {requested!r}. Check the login keychain.")
        raise ValueError("No unique signing identity. Create or import a code-signing certificate, then run make pin-signing LOCAL_CODESIGN_IDENTITY=<fingerprint>.")
    return candidates[0]


def resolve(pin, requested, *, replacing):
    if requested == "-":
        if pin or replacing:
            raise ValueError("The pinned VoiceInk signing identity cannot be replaced with ad-hoc signing.")
        return "-"
    valid = identities()
    if pin and not replacing:
        selected = select(valid, pin)
        if requested and select(valid, requested) != selected:
            raise ValueError("Requested signer differs from the saved signer. Use make pin-signing to deliberately change identity.")
        return selected
    return select(valid, requested or pin)


def save_pin(fingerprint, replacing):
    PIN.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    # Serialize first builds, legacy pin upgrades and explicit signer changes.
    with (PIN.parent / ".signing.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        current, up_to_date = read_pin(allow_missing=True)
        if current and not replacing and current != fingerprint:
            raise ValueError("Another build pinned a different signer. Retry with the saved signer.")
        if current == fingerprint and up_to_date:
            return
        # Keep the original Release line readable by older checkouts.
        settings = pin_settings(fingerprint)
        owned_keys = {line.split(" = ", 1)[0] for line in settings.splitlines()}
        previous = PIN.read_text().splitlines() if current else []
        extra = [line for line in previous if line.split(" = ", 1)[0] not in owned_keys]
        with tempfile.NamedTemporaryFile(mode="w", dir=PIN.parent, delete=False) as out:
            try:
                out.writelines(line + "\n" for line in extra)
                out.write(settings)
                out.flush()
                os.fsync(out.fileno())
                os.replace(out.name, PIN)
            finally:
                Path(out.name).unlink(missing_ok=True)


def verify_release_protections(app, fingerprint):
    for path in [app, *(app / "Contents/XPCServices").glob("*.xpc")]:
        forbidden = ["get-task-allow", "cs.debugger", "cs.allow-dyld-environment-variables",
                     "cs.disable-executable-page-protection", "cs.allow-unsigned-executable-memory"]
        if path != app:
            forbidden.append("cs.disable-library-validation")
        rules = " and ".join(f'! (entitlement["com.apple.security.{key}"] exists)' for key in forbidden)
        subprocess.run(["/usr/bin/codesign", "--verify", "-R=" + rules, path], check=True)
        details = subprocess.check_output(["/usr/bin/codesign", "-dv", path], stderr=subprocess.STDOUT, text=True)
        if "(runtime)" not in details:
            raise ValueError(f"{path.name} is missing Hardened Runtime.")
    if fingerprint != "-":
        for framework in (app / "Contents/Frameworks").glob("*.framework"):
            subprocess.run(["/usr/bin/codesign", "--verify", "--strict",
                            f'-R=certificate leaf = H"{fingerprint}"', framework], check=True)


def verify(app, fingerprint, bundle_id):
    if bundle_id not in (BUNDLE_ID, BUNDLE_ID + ".dev"):
        raise ValueError(f"Unexpected VoiceInk bundle identifier: {bundle_id}")
    if not app.is_dir():
        raise ValueError(f"Missing application: {app}")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)
    requirement = f'identifier "{bundle_id}"'
    if fingerprint != "-":
        if not re.fullmatch(FINGERPRINT, fingerprint):
            raise ValueError("A full certificate fingerprint is required for verification.")
        requirement += f' and certificate leaf = H"{fingerprint}"'
    subprocess.run(["/usr/bin/codesign", "--verify", "-R=" + requirement, app], check=True)
    if bundle_id == BUNDLE_ID:
        verify_release_protections(app, fingerprint)
    if fingerprint == "-":
        return
    details = subprocess.check_output(["/usr/bin/codesign", "-d", "-r-", app], stderr=subprocess.STDOUT, text=True)
    dr = next((line.split("=>", 1)[1] for line in details.splitlines() if "designated =>" in line), "")
    if "cdhash" in dr or f'identifier "{bundle_id}"' not in dr or "certificate" not in dr:
        raise ValueError(f"{app.name} has no stable certificate-based designated requirement.")


def main(args):
    if len(args) in (3, 4) and args[0] == "verify":
        pin, _ = read_pin()
        if pin and args[1].upper() != pin:
            raise ValueError("App signer differs from this Mac's saved fingerprint.")
        verify(Path(args[2]), args[1], args[3] if len(args) == 4 else BUNDLE_ID)
        return
    if len(args) != 1 or args[0] not in ("pin", "resolve"):
        raise ValueError("Usage: local-signing.py pin | resolve | verify FINGERPRINT APP [BUNDLE_ID]")
    replacing = args[0] == "pin"
    pin, up_to_date = read_pin(allow_missing=replacing)
    signer = resolve(pin, os.environ.get("LOCAL_CODESIGN_IDENTITY", "").strip(), replacing=replacing)
    if signer != "-":
        link_checkout()
        if replacing or signer != pin or not up_to_date:
            save_pin(signer, replacing)
    print(signer)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))

