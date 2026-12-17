"""Inventory the release's Apple add-on test surface offline. Requires Python 3.9+ and a Git checkout.

python dev/apple-tests/audit_addons.py --json addons.json --markdown addons.md
python dev/apple-tests/audit_addons.py --baseline previous.json --json next.json

Exit 1 for inventory drift against a supplied baseline or missing release inputs.
Only tracked kit files are read. Never load a plugin, execute Lua, import the
launcher, examine an installed game or fetch an archive.
"""
import argparse
import ast
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[2]
INPUTS = ("launcher_setup.py", "launcher_linux.py",
          "thirdparty.json", "addons-src/", "crystalboy/", "crystalboy-lua/",
          "tetramaster/", "thirdparty-bundled/")
SIGNALS = {
    "Ashita": r"\b(?:AshitaCore|ashita\.(?:events|tasks|time|misc|memory|fs))\b",
    "State": r"\bGet(?:Memory|Resource)Manager\b",
    "Memory": r"\b(?:ashita\.memory|GetPointerManager)\b",
    "FFI": r"\bffi[.:]|['\"]ffi['\"]",
    "Win32": r"\b(?:user32|kernel32|advapi32|winmm|win32types|CreateFile[AW]|GetAsyncKeyState|"
             r"GetForegroundWindow|PeekNamedPipe|__stdcall)\b|\.(?:dll|exe)\b",
    "UI": r"\bimgui\b",
    "D3D": r"\b(?:d3d8?|d3d_present|GetDirect3DDevice|D3DX\w*|IDirect3D\w*)\b",
    "Files": r"\b(?:io\.(?:open|lines|popen)|os\.(?:remove|rename)|ashita\.fs|loadfile|dofile)\b",
    "Packets": r"\b(?:GetPacketManager|packet_in|packet_out|AddIncomingPacket|AddOutgoingPacket)\b",
    "Network": r"\b(?:socket\.\w+|127\.0\.0\.1|localhost|winhttp\w+|ws2_32)\b|['\"]socket['\"]",
    "IPC": r"discord-ipc-|PeekNamedPipe",
}
PATTERNS = {name: re.compile(pattern, re.I) for name, pattern in SIGNALS.items()}
# Keep line numbers for the first hit. Preserve quoted module names and DLL strings.
COMMENTS = re.compile(r"""'(?:\\.|[^'\\\n])*'|"(?:\\.|[^"\\\n])*"|--\[(=*)\[.*?\]\1\]|--[^\n]*""", re.S)
CHECKS = {
    "autobox": "Load a test rules sheet and reopen it.",
    "autologin": "Check the character slot using a test account.",
    "autora": "Open /autora and check the mode bar.",
    "craftzilla": "Try /craftzilla find and compare the bag contents.",
    "crystalboy": "Check video, audio, input and save reload with a permitted cartridge.",
    "discordpresence": "Verify Discord IPC across the Wine boundary. iOS needs another integration.",
    "dlss5": "Blocked on Apple GPUs. The panel controls an external NVIDIA RTX pipeline.",
    "followme": "Test follow with a second character, then stop it.",
    "gambits": "Open /gambits and verify a test squad rule after relogging.",
    "hcicons": "Verify party icons after zoning.",
    "journal-era": "Apply only to the matching Journal release and check a quest.",
    "servermenu": "Open Squads and verify the Ventures and Gambits links.",
    "squadexp": "Compare /sqexp with the squad member’s progress.",
    "squadpanel": "Test /sq separately from servermenu.",
    "squadpass": "Check /squadpass and movement near a squad member.",
    "squadtrade": "Check /sqtrade refresh with a test squad.",
    "stinkshell": "Verify the launcher relay and chat display.",
    "tetramaster": "Verify /tm, controls, audio and saved cards.",
    "vanasync": "Verify local UDP player and audio transitions.",
    "venture": "Confirm launcher data exchange when opening Ventures.",
    "weather": "Check /weather after a zone change.",
    "worldmonitor": "Requires the local monitor. A Hub connection alone lacks this service.",
    "xitrove": "Check /trove refresh with the server feature enabled.",
    "autobot": "Include its Movement helper in the test.",
    "xispeaks": "Requires the Windows voice companion.",
    "gambatte": "Legacy Crystal Boy core only.",
    "headsup": "Test separately from Nameplate.",
    "truefps": "Test separately from fps.",
}


def tracked(root):
    root = Path(root).resolve()
    command = ["git", "-C", str(root), "ls-files", "-z", "--", *INPUTS]
    names = subprocess.check_output(command).decode("utf-8").split("\0")
    files = {}
    for name in sorted(filter(None, names)):
        path = root / name
        if path.resolve() != path or path.is_symlink():
            raise ValueError(f"Refusing a linked release file {name!r}")
        data = path.read_bytes()
        if path.suffix.lower() in {".lua", ".py", ".json", ".md", ".txt"}:
            data = data.replace(b"\r\n", b"\n")
        files[name] = data
    return files


def literal(tree, name):
    for node in tree.body:
        if isinstance(node, ast.Assign) and any(isinstance(t, ast.Name) and t.id == name for t in node.targets):
            return ast.literal_eval(node.value)
    raise ValueError(f"Missing launcher constant {name}")


def signals(files, names):
    hits = {}
    for name in names:
        if not name.lower().endswith(".lua"):
            continue
        code = files[name].decode("utf-8-sig", errors="replace")
        code = COMMENTS.sub(lambda m: "\n" * m[0].count("\n") if m[0].startswith("--") else m[0], code)
        for label, pattern in PATTERNS.items():
            if label not in hits:
                hit = pattern.search(code)
                if hit:
                    hits[label] = f"{name}:{1 + code.count(chr(10), 0, hit.start())}"
    return dict(sorted(hits.items()))


def digest(files, paths):
    h = hashlib.sha256()
    for path in paths:
        h.update(path.encode("utf-8") + b"\0" + hashlib.sha256(files[path]).digest())
    return h.hexdigest()


def inventory(files):
    setup = ast.parse(files["launcher_setup.py"])
    owned = set(literal(setup, "OWN_ADDONS"))
    startup = set(literal(setup, "START_ADDONS"))
    tm = literal(setup, "TM_ADDON")
    once = next(n.value for n in setup.body if isinstance(n, ast.Assign)
                and any(isinstance(t, ast.Name) and t.id == "ONCE_ADDONS" for t in n.targets))
    enabled = {tm if isinstance(row.elts[0], ast.Name) and row.elts[0].id == "TM_ADDON"
               else ast.literal_eval(row.elts[0]) for row in once.elts}
    catalog = json.loads(files["thirdparty.json"])["items"]
    patches = {item["patch"]: item["id"] for item in catalog if item.get("patch")}
    ashita = next(item for item in catalog if item["id"] == "ashita")
    components, issues = {}, []

    def add(group, name, kind, mode, folder=None, catalog_item=None, entry=None, note=None):
        key = f"{group}/{name.lower()}"
        if key in components:
            raise ValueError(f"Duplicate component {key}")
        paths = sorted(p for p in files if folder and p.startswith(folder + "/"))
        if folder and not paths:
            issues.append(f"{name} is missing its source directory {folder}")
        if entry and entry not in files:
            issues.append(f"{name} is missing {entry}")
        signals_found = signals(files, paths)
        if kind in ("Plugin", "POL plugin", "DLL core"):
            signals_found["Win32"] = catalog_item["check"] if catalog_item else "Ashita plugin"
        row = dict(name=name, kind=kind, activation=mode, source=folder,
                   lua_files=sum(p.lower().endswith(".lua") for p in paths), signals=signals_found,
                   test=note or CHECKS.get(name.lower(), "Verify load, functionality, relog and unload."))
        if paths:
            row["content_sha256"] = digest(files, paths)
        if catalog_item:
            src = catalog_item["source"]
            row["catalog_sha256"] = hashlib.sha256(json.dumps(catalog_item, sort_keys=True).encode()).hexdigest()
            row["release"] = src.get("tag") or src.get("ref") or src.get("type")
            row["check"] = catalog_item.get("check")
            row["label"] = catalog_item.get("name", name)
        components[key] = row

    sources = {p.split("/")[1] for p in files if p.startswith("addons-src/")}
    for name in sorted(sources | owned | set(patches)):
        folder = f"addons-src/{name}"
        if name in patches:
            add("patch", name, "Patch", "With " + patches[name], folder, entry=folder + "/patch.json")
            continue
        if name in owned:
            mode = "Startup" if name in startup else "Enabled once" if name in enabled else {
                "dlss5": "With DLSS", "hcicons": "Every play", "XITrove": "Conditional",
                "venture": "On demand"}.get(name, "Optional")
            group = "kit"
        elif name == "autologin":
            group, mode = "helper", "Character cards"
        else:
            group, mode = "review", "Review installer"
            issues.append(f"Unclassified source {folder}")
        add(group, name, "Lua", mode, folder, entry=f"{folder}/{name}.lua")
    lua_cb = "crystalboy-lua/crystalboy.lua" in files
    cb_mode = "Startup" if "crystalboy" in startup else "Optional"
    if lua_cb:
        add("kit", "crystalboy", "Lua", cb_mode, "crystalboy-lua")
    if not lua_cb or any(p.startswith("crystalboy/") for p in files):
        add("fallback" if lua_cb else "kit", "crystalboy", "Lua", "Legacy" if lua_cb else cb_mode,
            "crystalboy", entry="crystalboy/crystalboy.lua", note="Test separately with the legacy Gambatte DLL.")
    add("kit", tm, "Lua", "Enabled once" if tm in enabled else "Optional", tm, entry=f"{tm}/{tm}.lua")
    for name in literal(setup, "STOCK_ADDONS"):
        add("stock", name, "Lua", "Startup")
    for name in literal(setup, "STOCK_PLUGINS"):
        add("stock", name, "Plugin", "Startup")
    script = next(n for n in setup.body if isinstance(n, ast.FunctionDef) and n.name == "write_script")
    # The built-in fallback assigned to lines. Later calls append optional interfaces.
    for n in ast.walk(script):
        if isinstance(n, ast.Assign) and any(isinstance(t, ast.Name) and t.id == "lines" for t in n.targets):
            if isinstance(n.value, ast.List):
                for line in n.value.elts:
                    if isinstance(line, ast.Constant) and isinstance(line.value, str) and re.fullmatch(r"/load \w+", line.value):
                        add("stock", line.value.split()[1], "Plugin", "Script fallback")
    for name in literal(ast.parse(files["launcher_linux.py"]), "WINE_PLUGINS"):
        add("stock", name, "Plugin", "Linux reference")
    for item in catalog:
        check = item.get("check", "")
        folder = check.split("/")[0]
        if folder not in ("addons", "plugins", "polplugins"):
            continue
        kind = {"plugins": "Plugin", "polplugins": "POL plugin"}.get(folder, "Lua")
        if folder == "addons" and check.lower().endswith(".dll"):
            kind = "DLL core"
        src = item["source"]
        bundled = src.get("path") if src["type"] == "kit" else None
        if bundled and not any(p.startswith(bundled + "/") and p.endswith("/" + Path(check).name) for p in files):
            issues.append(f"{item['id']} is missing {Path(check).name}")
        add("catalog", item["id"], kind, "Required" if item.get("required") else "Optional", bundled, item)
    return {"format": 1, "runtime_tested": False, "ashita": ashita["source"],
            "components": dict(sorted(components.items())), "issues": sorted(issues)}


def compare(old, new):
    if old.get("format") != new["format"]:
        raise ValueError("Incompatible baseline format")
    changes = []
    if old["ashita"] != new["ashita"]:
        changes.append("Ashita source changed. Recheck every component.")
    before, after = old["components"], new["components"]
    for key in sorted(before.keys() | after.keys()):
        if key not in before:
            changes.append("Added " + key)
        elif key not in after:
            changes.append("Removed " + key)
        elif before[key] != after[key]:
            changes.append("Changed " + key)
    return changes


def markdown(report):
    components = report["components"]
    lines = ["# XI Forever Offline • Apple add-on test plan", "",
             "**No runtime passes recorded.** This offline inventory covers the tracked kit and its named dependencies. "
             "Player-installed files and the contents of remote downloads are outside the scan.", "",
             "**macOS** — Test the Windows add-ons under Ashita and Wine. Repeat the Lua checks in XI on Anything. "
             "Verify each feature on hardware, including save and reload, after updates.", "",
             "**iPhone** — A separate native client needs equivalents for Ashita events, game data, drawing and input. "
             "A Windows DLL requires a native replacement. Check each feature independently against a test character.", "",
             "## How to read the checks", "",
             "State covers Ashita’s game data managers. Memory marks lower-level access. FFI marks Lua foreign calls. "
             "UI means ImGui and D3D includes frame events. Network includes loopback connections. "
             "IPC marks named pipes. These are clues from Lua source or DLL metadata. The JSON records first matches.",
             ""]
    for title, entries in (("Inventory issues", report["issues"]), ("Baseline changes", report.get("changes", []))):
        if entries:
            lines.extend([f"## {title}", ""] + [f"- {item}" for item in entries] + [""])
    for group, title in (("kit", "Kit add-ons"), ("helper", "Conditional helpers"), ("patch", "Catalog patches"),
                         ("fallback", "Legacy fallback"), ("review", "Unclassified sources")):
        rows = [row for k, row in components.items() if k.startswith(group + "/")]
        if rows:
            lines.extend([f"## {title} ({len(rows)})", "", "| Add-on | Activation | Indicators | Feature check |",
                          "|---|---|---|---|"])
            for row in rows:
                labels = ", ".join(sorted(row["signals"])) or "None detected"
                lines.append(f"| {row['name']} | {row['activation']} | {labels} | {row['test']} |")
            lines.append("")
    lines.extend(["## Dependencies", "", "Ashita source revision " + str(report["ashita"].get("ref", "unspecified")), ""])
    for group, title in (("stock", "Stock Ashita"), ("catalog", "Catalog"), ("external", "Revamped")):
        rows = [row for k, row in components.items() if k.startswith(group + "/")]
        for mode, kind in sorted({(row["activation"], row["kind"]) for row in rows}):
            names = [row.get("label", row["name"]) for row in rows if row["activation"] == mode and row["kind"] == kind]
            lines.append(f"- **{title} · {mode} · {kind}** — " + ", ".join(names))
    lines.extend(["", "The Gambatte DLL belongs to the legacy Crystal Boy fallback. "
                  "Test HeadsUp separately from Nameplate, and TrueFPS separately from fps. "
                  "Include AutoBot’s Movement helper and the XISpeaks voice companion in their respective tests.", "",
                  "## Next release", "",
                  "Run the audit against the new checkout with the previous JSON as the baseline. "
                  "A changed Ashita pin calls for a full retest. A moving upstream reference such as "
                  "main or latest can change without a catalog edit.", "",
                  "~~~sh", "python dev/apple-tests/audit_addons.py --baseline prior.json --json next.json --markdown next.md", "~~~", ""])
    return "\n".join(lines)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--json", type=Path, help="Write the machine-readable inventory here")
    parser.add_argument("--markdown", type=Path, help="Write a test plan here")
    parser.add_argument("--baseline", type=Path, help="Compare a prior JSON report and exit 1 on change")
    args = parser.parse_args(argv)
    paths = [p.resolve() for p in (args.json, args.markdown, args.baseline) if p is not None]
    if len(paths) != len(set(paths)):
        parser.error("Use distinct paths for the baseline and each output")
    try:
        report = inventory(tracked(args.root))
        changes = []
        if args.baseline:
            changes = compare(json.loads(args.baseline.read_bytes()), report)
            report["changes"] = changes
        for item in report["issues"] + changes:
            print(item, file=sys.stderr)
        if args.markdown:
            args.markdown.write_bytes(markdown(report).encode("utf-8"))
        if args.json or not args.markdown:
            data = json.dumps(report, indent=2, sort_keys=True) + "\n"
            if args.json:
                args.json.write_bytes(data.encode("utf-8"))
            else:
                sys.stdout.write(data)
        return int(bool(report["issues"] or changes))
    except (OSError, KeyError, ValueError, TypeError, SyntaxError, StopIteration, subprocess.CalledProcessError) as error:
        parser.error(f"Cannot inventory release inputs ({type(error).__name__}) {error}")


if __name__ == "__main__":
    sys.exit(main())
