"""The "Revamped Squads and Gambits" switch box is gone from the launcher: no module imports launcher_revamped, the
build list has no entry for it, the Updates page builder makes no Revamped box (no screen needed, the source is parsed),
and launcher_revamped.py does not exist. Run:  python -I dev\\launcher-tests\\test_revamped_box_gone.py"""
import ast
import os

KIT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
checks = 0


def ok(condition, what):
    global checks
    checks += 1
    if not condition:
        raise AssertionError(what)


def read(name):
    with open(os.path.join(KIT, name), encoding="utf-8") as f:
        return f.read()


ok(not os.path.exists(os.path.join(KIT, "launcher_revamped.py")), "launcher_revamped.py is back")

# no module imports it (every .py and .pyw in the kit and the test folder)
for folder in (KIT, os.path.join(KIT, "dev", "launcher-tests")):
    for name in sorted(os.listdir(folder)):
        if name.endswith((".py", ".pyw")) and name != os.path.basename(__file__):
            tree = ast.parse(read(os.path.relpath(os.path.join(folder, name), KIT)))
            for node in ast.walk(tree):
                names = [a.name for a in node.names] if isinstance(node, ast.Import) else \
                        [node.module or ""] + [a.name for a in node.names] if isinstance(node, ast.ImportFrom) else []
                ok("launcher_revamped" not in names, f"{name} imports launcher_revamped")

# the build list
ok("launcher_revamped" not in read("build_release.ps1"), "build_release.ps1 still lists launcher_revamped")

# the Updates page builder: no box, no switch methods, no Revamped text anywhere in the launcher window
source = read("launcher_gui.pyw")
tree = ast.parse(source)
ok(any(isinstance(n, ast.FunctionDef) and n.name == "build_clear_ah" for n in ast.walk(tree)), "the Updates page builders moved: update this test")
for node in ast.walk(tree):
    if isinstance(node, ast.FunctionDef):
        ok("revamped" not in node.name.lower(), f"launcher_gui.pyw still has {node.name}")
    if isinstance(node, ast.Attribute):
        ok("revamped" not in node.attr.lower(), f"launcher_gui.pyw still uses .{node.attr}")
    if isinstance(node, ast.Constant) and isinstance(node.value, str):
        ok("revamped" not in node.value.lower(), f"launcher_gui.pyw still says: {node.value[:60]}")

print(f"test_revamped_box_gone: all {checks} checks passed")
