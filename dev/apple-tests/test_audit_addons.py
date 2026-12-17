"""Offline tests with synthetic release metadata. Run with unittest discovery."""
from contextlib import redirect_stderr
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import audit_addons as audit


def fixture():
    items = [
        {"id": "ashita", "source": {"type": "archive", "ref": "xyz"}},
        {"id": "server", "check": "xi_map.exe"},
        {"id": "sample", "source": {"type": "github_release", "tag": "v1"},
         "check": "addons/sample/sample.lua", "patch": "sample-patch"},
        {"id": "pivot", "check": "polplugins/pivot.dll", "source": {"type": "github_release", "tag": "v2"}},
        {"id": "plugin", "check": "plugins/P.dll", "source": {"type": "kit", "path": "thirdparty-bundled/plugin"}},
    ]
    return {
        "launcher_setup.py": b"""
raise RuntimeError('must not import launcher code')
OWN_ADDONS = ('example', 'dlss5')
STOCK_ADDONS = ('distance',)
STOCK_PLUGINS = ('minimap',)
START_ADDONS = ('example', 'crystalboy')
TM_ADDON = 'tetramaster'
ONCE_ADDONS = ((TM_ADDON, os.path.join('does', 'not', 'run'), ''),)
def write_script():
    lines = ['/load addons', '/load screenshot']
    lines.append('/load XIUIplus')
""",
        "launcher_linux.py": b"WINE_PLUGINS = ('winefix',)",
        "thirdparty.json": json.dumps({"items": items}).encode(),
        "thirdparty-bundled/plugin/plugins/P.dll": b"dummy",
        "addons-src/example/example.lua": b"-- ashita.memory\n--[[\nffi.load('user32')\n]]\nrequire('imgui')\n",
        "addons-src/example/screen.lua": b"ashita.events.register('d3d_present', draw)\nio.open('file')",
        "addons-src/dlss5/dlss5.lua": b"local ffi = require('ffi')\nffi.load('user32')",
        "addons-src/autologin/autologin.lua": b"ashita.memory.read_uint8(0)",
        "addons-src/sample-patch/patch.json": b"{}",
        "crystalboy-lua/crystalboy.lua": b"require('d3d8')",
        "crystalboy/crystalboy.lua": b"require('ffi')",
        "tetramaster/tetramaster.lua": b"socket.udp()\nashita.events.register('packet_in', callback)",
    }


class TestAudit(unittest.TestCase):
    def test_all_groups_and_no_launcher_execution(self):
        report = audit.inventory(fixture())
        self.assertFalse(report["runtime_tested"])
        self.assertFalse(report["issues"])
        rows = report["components"]
        self.assertEqual(rows["kit/crystalboy"]["source"], "crystalboy-lua")
        self.assertEqual(rows["fallback/crystalboy"]["source"], "crystalboy")
        self.assertEqual(rows["kit/tetramaster"]["activation"], "Enabled once")
        self.assertEqual(rows["catalog/pivot"]["kind"], "POL plugin")
        self.assertIn("Win32", rows["catalog/plugin"]["signals"])
        self.assertIn("Memory", rows["helper/autologin"]["signals"])
        self.assertIn("stock/winefix", rows)
        self.assertIn("stock/addons", rows)
        self.assertIn("patch/sample-patch", rows)
        self.assertNotIn("stock/xiuiplus", rows)
        self.assertNotIn("catalog/server", rows)
        self.assertIn("NVIDIA RTX", audit.markdown(report))

    def test_signal_locations_and_comment_handling(self):
        rows = audit.inventory(fixture())["components"]
        self.assertEqual(rows["kit/example"]["signals"], {
            "UI": "addons-src/example/example.lua:5", "Ashita": "addons-src/example/screen.lua:1",
            "D3D": "addons-src/example/screen.lua:1", "Files": "addons-src/example/screen.lua:2"})
        self.assertEqual(set(rows["kit/dlss5"]["signals"]), {"Win32", "FFI"})
        self.assertIn("Packets", rows["kit/tetramaster"]["signals"])
        self.assertIn("Network", rows["kit/tetramaster"]["signals"])

    def test_deterministic_and_baseline_detection(self):
        files = fixture()
        before = audit.inventory(files)
        other = audit.inventory(dict(reversed(list(files.items()))))
        self.assertEqual(before, other)
        self.assertEqual(audit.markdown(before), audit.markdown(other))
        self.assertEqual(audit.compare(before, other), [])
        files["addons-src/example/screen.lua"] += b"\n-- changed"
        files["thirdparty.json"] = files["thirdparty.json"].replace(b"xyz", b"abc").replace(b"v1", b"v3")
        del files["crystalboy/crystalboy.lua"]
        files["addons-src/new/new.lua"] = b""
        after = audit.inventory(files)
        changes = audit.compare(before, after)
        self.assertTrue(after["issues"])
        self.assertTrue(any("Ashita source" in item for item in changes))
        self.assertIn("Changed kit/example", changes)
        self.assertIn("Changed catalog/sample", changes)
        self.assertIn("Removed fallback/crystalboy", changes)
        self.assertIn("Added review/new", changes)

    def test_fallback_missing_inputs(self):
        files = fixture()
        del files["crystalboy-lua/crystalboy.lua"]
        del files["addons-src/example/example.lua"]
        del files["thirdparty-bundled/plugin/plugins/P.dll"]
        report = audit.inventory(files)
        self.assertEqual(report["components"]["kit/crystalboy"]["source"], "crystalboy")
        self.assertTrue(any("example.lua" in item for item in report["issues"]))
        self.assertTrue(any("P.dll" in item for item in report["issues"]))

    def test_no_private_or_untracked_sources(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "addons-src").mkdir()
            (root / "addons-src/demo.lua").write_bytes(b"demo\r\n")
            (root / "addons-src/untracked.lua").write_bytes(b"ignored")
            with patch.object(audit.subprocess, "check_output", return_value=b"addons-src/demo.lua\0"):
                self.assertEqual(audit.tracked(root), {"addons-src/demo.lua": b"demo\n"})

    def test_cli_baseline_and_file_outputs(self):
        files = fixture()
        with tempfile.TemporaryDirectory() as tmp, patch.object(audit, "tracked", return_value=files):
            base, new, md = (str(Path(tmp) / name) for name in ("base.json", "new.json", "new.md"))
            self.assertEqual(audit.main(["--json", base]), 0)
            args = ["--baseline", base, "--json", new, "--markdown", md]
            self.assertEqual(audit.main(args), 0)
            self.assertFalse(json.loads(Path(new).read_bytes())["changes"])
            files["addons-src/example/art.png"] = b"new asset"
            with redirect_stderr(io.StringIO()):
                self.assertEqual(audit.main(args), 1)
                with self.assertRaises(SystemExit):
                    audit.main(["--baseline", base, "--json", base])
            self.assertIn("Changed kit/example", Path(md).read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
