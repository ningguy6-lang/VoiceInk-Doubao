"""Resolve and verify the signing identity for VoiceInk's local Release builds."""
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

BUNDLE_ID = "com.prakashjoshipax.VoiceInk"
PIN = Path.home() / "Library/Application Support/VoiceInk Signing/LocalSigning.xcconfig"
CHECKOUT_PIN = Path(__file__).resolve().parents[1] / ".voiceink-signing.xcconfig"
SETTING = "CODE_SIGN_IDENTITY[sdk=macosx*][config=Release]"
FINGERPRINT = r"[0-9A-Fa-f]{40}"


def pinned_identity(allow_missing=False):
    try:
        settings = PIN.read_text()
    except FileNotFoundError:
        if CHECKOUT_PIN.is_symlink() and not allow_missing:
            raise ValueError("The saved VoiceInk signing configuration is missing. Restore it or run make pin-signing.")
        return None
    matches = re.findall(r"^" + re.escape(SETTING) + r" = (" + FINGERPRINT + r")$", settings, re.MULTILINE)
    if len(matches) != 1:
        raise ValueError(f"Invalid signing fingerprint in {PIN}")
    return matches[0].upper()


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
            raise ValueError("This Release signing configuration requires a certificate. The pinned identity cannot be replaced with ad-hoc signing.")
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
    # Leave the decision to sign each product to Xcode. SwiftPM static object
    # files are link inputs; forcing bundle signing on those objects fails.
    settings = f"{SETTING} = {fingerprint}\n"
    with tempfile.NamedTemporaryFile(mode="w", dir=PIN.parent, delete=False) as out:
        try:
            out.write(settings)
            out.flush()
            os.fsync(out.fileno())
            if replacing:
                os.replace(out.name, PIN)
            else:
                try:
                    os.link(out.name, PIN)
                except FileExistsError:
                    if pinned_identity() != fingerprint:
                        raise ValueError("Another build pinned a different signer. Retry with the saved signer.")
        finally:
            Path(out.name).unlink(missing_ok=True)


def verify(app, fingerprint):
    if not app.is_dir():
        raise ValueError(f"Missing application: {app}")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)
    if fingerprint == "-":
        return
    if not re.fullmatch(FINGERPRINT, fingerprint):
        raise ValueError("A full certificate fingerprint is required for verification.")
    requirement = f'identifier "{BUNDLE_ID}" and certificate leaf = H"{fingerprint}"'
    subprocess.run(["/usr/bin/codesign", "--verify", "-R=" + requirement, app], check=True)
    details = subprocess.check_output(["/usr/bin/codesign", "-d", "-r-", app], stderr=subprocess.STDOUT, text=True)
    dr = next((line.split("=>", 1)[1] for line in details.splitlines() if "designated =>" in line), "")
    if "cdhash" in dr or f'identifier "{BUNDLE_ID}"' not in dr or "certificate" not in dr:
        raise ValueError("Release has no stable certificate-based designated requirement.")


def main(args):
    if len(args) == 3 and args[0] == "verify":
        pin = pinned_identity()
        if pin and args[1].upper() != pin:
            raise ValueError("Release signer differs from this Mac's saved fingerprint.")
        verify(Path(args[2]), args[1])
        return
    if len(args) != 1 or args[0] not in ("pin", "resolve"):
        raise ValueError("Usage: local-signing.py pin | resolve | verify FINGERPRINT APP")
    replacing = args[0] == "pin"
    pin = pinned_identity(allow_missing=replacing)
    signer = resolve(pin, os.environ.get("LOCAL_CODESIGN_IDENTITY", "").strip(), replacing=replacing)
    if signer != "-":
        link_checkout()
        if replacing or signer != pin:
            save_pin(signer, replacing)
    print(signer)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))

