from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import plistlib
from tempfile import TemporaryDirectory
import unittest

from build_version import stamp


class BuildVersionTests(unittest.TestCase):
    def setUp(self):
        temporary = TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.source = self.root / "Info.plist"
        self.counter = self.root / "state/last-build"
        self.source.write_bytes(plistlib.dumps({
            "CFBundleShortVersionString": "0.4.2",
            "CFBundleVersion": "3",
            "CFBundleIdentifier": "org.dunloplab.mainhub",
        }))

    def test_first_stamp_starts_above_installed_bundles(self):
        previous = self.root / "installed.plist"
        previous.write_bytes(plistlib.dumps({"CFBundleVersion": "7"}))
        output = self.root / "packaged.plist"
        stamp(self.source, output, self.counter, [previous])
        metadata = plistlib.loads(output.read_bytes())
        self.assertEqual(metadata["CFBundleShortVersionString"], "0.4.2")
        self.assertEqual(metadata["CFBundleVersion"], "8")
        self.assertEqual(metadata["CFBundleIdentifier"], "org.dunloplab.mainhub")
        self.assertEqual(plistlib.loads(self.source.read_bytes())["CFBundleVersion"], "3")

    def test_concurrent_packaging_uses_unique_numbers(self):
        def build(index):
            output = self.root / f"build-{index}.plist"
            stamp(self.source, output, self.counter, [])
            return int(plistlib.loads(output.read_bytes())["CFBundleVersion"])

        with ThreadPoolExecutor(max_workers=4) as pool:
            self.assertEqual(sorted(pool.map(build, range(6))), list(range(3, 9)))
        self.assertEqual(self.counter.read_text().strip(), "8")
