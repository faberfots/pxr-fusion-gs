"""Small offline regression cases for the two release gates."""
import hashlib
import json
import shutil
import subprocess
from pathlib import Path
import tempfile
import unittest

from check_load_regression import compare
from package_integrity import RECEIPT, REQUIRED, inventory, sha256, verify


class ReleaseChecks(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        for name in REQUIRED | {"native.dll", "resources/cortex/model.onnx"}:
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"fixture")
        self.receipt = self.root / RECEIPT
        self.record = {"engine_sha256": sha256(self.root / "GSViewer.exe"),
                       "entry_point": "res://main.tscn", "engine_kind": "release-template",
                       "production": True, "files": inventory(self.root, True)}
        self.receipt.write_text(json.dumps(self.record))

    def test_external_integrity(self):
        pin = sha256(self.receipt)
        self.assertEqual(verify(self.root, pin), self.record)
        for name in self.record["files"]:
            target = self.root / name
            target.write_bytes(b"corrupt")
            with self.assertRaises(ValueError):
                verify(self.root)
            target.unlink()
            with self.assertRaises(ValueError):
                verify(self.root)
            target.write_bytes(b"fixture")
        (self.root / "another.dll").write_bytes(b"unlisted")
        with self.assertRaises(ValueError):
            verify(self.root)
        self.record["files"] = inventory(self.root, True)
        self.receipt.write_text(json.dumps(self.record))
        with self.assertRaises(ValueError):
            verify(self.root, pin)

    def test_unsafe_inventory(self):
        for name in ("../a", "C:/file", "x\\y", "/absolute", "a//b", "abc:stream"):
            record = json.loads(json.dumps(self.record))
            record["files"][name] = "0" * 64
            self.receipt.write_text(json.dumps(record))
            with self.assertRaisesRegex(ValueError, "Unsafe"):
                verify(self.root)
        self.receipt.write_text('{"files":{},"files":{}}')
        with self.assertRaisesRegex(ValueError, "Duplicate"):
            verify(self.root)

    @unittest.skipUnless(shutil.which("powershell.exe"), "Windows portable pack")
    def test_offline_transfer(self):
        tool = self.root / "tools/verify_cortex_bundle.ps1"
        tool.parent.mkdir()
        shutil.copyfile(Path(__file__).with_name(tool.name), tool)
        pack = self.root / "resources/cortex"
        sam = self.root / "modules/spatial_intelligence/models/sam3-pack-manifest.json"
        sam.parent.mkdir(parents=True)
        sam.write_text('{"members": []}')
        (pack / "sam3.json").write_bytes(sam.read_bytes())

        def member(name):
            path = pack / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"fixture")
            return {"path": name, "bytes": 7, "sha256": hashlib.sha256(b"fixture").hexdigest()}

        runtime = member("runtimes/runtime.dll")
        runtime["dependencies"] = [member("runtimes/dependency.dll")]
        catalog = {"mobile_sam": {"encoder": member("models/encoder"), "decoder": member("models/decoder"),
                                  "windows_runtime": runtime},
                   "sam3": {"manifest": "sam3.json", "directory": "models"},
                   "qwen": {"model": member("models/qwen"), "runtime_files": [member("runtimes/qwen.exe")]},
                   "delivery_files": [member("models/license.txt")]}
        (pack / "catalog.json").write_text(json.dumps(catalog))
        (pack / "unlisted.dll").write_bytes(b"never copy")
        target = self.root / "isolated"
        cmd = ["powershell.exe", "-NoProfile", "-File", str(tool), "-Destination", str(target)]
        subprocess.run(cmd, check=True)
        self.assertFalse((target / "unlisted.dll").exists())
        self.assertTrue((target / "models/.gdignore").exists())
        self.assertEqual((target / "runtimes/qwen.exe").read_bytes(), b"fixture")
        self.assertNotEqual(subprocess.run(cmd, capture_output=True).returncode, 0)
        (pack / "models/encoder").write_bytes(b"changed")
        cmd[-1] = str(self.root / "refused")
        self.assertNotEqual(subprocess.run(cmd, capture_output=True).returncode, 0)
        self.assertFalse(Path(cmd[-1]).exists())

    def test_comparison(self):
        paths = []
        for i, duration in enumerate((300, 305, 298, 200, 202, 205, 600)):
            path = self.root / str(i)
            path.write_text(f"""Godot Engine 4.8
Vulkan test
PASS High atlas initializes
PASS both complete files loaded without downsampling
PASS exactly the two requested models own the full atlas population
LARGE LOAD COMPLETE 25 splats in {duration} ms
LARGE SCENE STATS {{ "resident_splats": 25, "texture_size": (800, 600), "sort_overflow": false }}
LARGE SCENE COMPLETE: 0 failures
""")
            paths.append(path)
        baseline = paths[:3]
        candidate = paths[3:6]
        self.assertTrue(compare(baseline, candidate, 25, 0)["passed"])
        self.assertFalse(compare(baseline, paths[4:], 25, 10)["passed"])
        for group, population in ((baseline, 25), (candidate, 24), (candidate[:2], 25)):
            with self.assertRaises(ValueError):
                compare(baseline, group, population, 10)
        text = paths[3].read_text()
        for old, new in (("25,", "24,"), ("false", "true"), ("0 failures", "1 failure"),
                         ("800, 600", "640, 480"), ("Vulkan test", "Vulkan other")):
            paths[3].write_text(text.replace(old, new))
            with self.assertRaises(ValueError):
                compare(baseline, candidate, 25, 0)
        paths[3].write_text(text)
        frame = {"frames": 120, "median_ms": 8, "p95_ms": 10, "max_ms": 16,
                 "prepared_cache_enabled": False, "peak_tracked_gpu_bytes": 1000, "pixels": ["252525"] * 9}
        for path in baseline + candidate:
            path.write_text(path.read_text() + "LARGE FRAME PROFILE " + json.dumps(frame) + "\n")
        self.assertTrue(compare(baseline, candidate, 25, 0)["passed"])
        for path in candidate:
            path.write_text(path.read_text().replace("252525", "ffeedd"))
        self.assertIn("reference_pixels", compare(baseline, candidate, 25, 0)["regressed"])


if __name__ == "__main__":
    unittest.main()
