from contextlib import redirect_stdout
import importlib.util
import io
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch


script = Path(__file__).resolve().parents[2] / "scripts/local-signing.py"
spec = importlib.util.spec_from_file_location("local_signing", script)
signing = importlib.util.module_from_spec(spec)
spec.loader.exec_module(signing)


class LocalSigningTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        self.pin = root / "user.xcconfig"
        self.link = root / "checkout.xcconfig"
        self.fingerprint = "A" * 40
        self.other = "B" * 40
        for change in (
            patch.object(signing, "PIN", self.pin),
            patch.object(signing, "CHECKOUT_PIN", self.link),
            patch.object(signing, "identities", return_value={
                self.fingerprint: "VoiceInk Local Signing", self.other: "Apple Development: Other",
            }),
            patch.dict(os.environ, LOCAL_CODESIGN_IDENTITY=""),
        ):
            change.start()
            self.addCleanup(change.stop)
        self.pin.write_text(f"{signing.RELEASE_SETTING} = {self.fingerprint}\n")
        self.link.symlink_to(self.pin)

    def test_release_only_pin_is_reused_by_debug_and_upgrade_is_idempotent(self):
        with self.pin.open("a") as out:
            out.write("OTHER_LOCAL_SETTING = keep\n")
        with redirect_stdout(io.StringIO()) as output:
            signing.main(["resolve"])
            self.assertEqual(signing.read_pin(), (self.fingerprint, True))
            self.assertIn(f"{signing.DEBUG_SETTING} = {self.fingerprint}", self.link.read_text())
            self.assertIn("OTHER_LOCAL_SETTING = keep", self.link.read_text())
            inode = self.pin.stat().st_ino
            signing.main(["resolve"])
        self.assertEqual(output.getvalue().splitlines(), [self.fingerprint, self.fingerprint])
        self.assertEqual(self.pin.stat().st_ino, inode)

    def test_adhoc_other_certificate_and_missing_key_leave_pin_intact(self):
        original = self.pin.read_bytes()
        for requested in ("-", self.other):
            with self.subTest(requested=requested), patch.dict(os.environ, LOCAL_CODESIGN_IDENTITY=requested):
                with self.assertRaises(ValueError):
                    signing.main(["resolve"])
        with patch.object(signing, "identities", return_value={}):
            with self.assertRaises(ValueError):
                signing.main(["resolve"])
        self.assertEqual(self.pin.read_bytes(), original)

    def test_a_concurrent_upgrade_cannot_overwrite_an_explicit_repin(self):
        signing.save_pin(self.other, replacing=True)
        with self.assertRaises(ValueError):
            signing.save_pin(self.fingerprint, replacing=False)
        self.assertEqual(signing.read_pin(), (self.other, True))
