"""RULES > Comforts "Mazurka wherever retail allows it". The launcher runs apply() before it starts the servers.

The base zone data (server/data/zones/<zone>/zone.yaml) allows Mazurka wherever retail does. Some module overlays
(server/modules/*/data/**/zones/<zone>/zone.yaml) rewrite a zone's misc list without it. On = put it back in those
overlay files. Off = take it out again, but only what this rule itself added, and only while the file is still exactly
as the rule left it. For every file it edits the rule remembers (mazurka_rule.json, "added") a hash of the file right
after its edit and the original text of the misc list. If an update or the player changed the file since, Off leaves it
alone, forgets it and says so. A file that already carries the flag when the rule runs is never claimed.

Default OFF: until the player turns the switch on, no mazurka_rule.json exists and nothing in the zone files is touched.
A saved mazurka_rule.json (on or off) is always honoured as it is.
"""
import hashlib
import json
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
STATE = "mazurka_rule.json"
LOG = []     # what the last apply() left alone or could not do, one line each
MISC = re.compile(rb"(?m)^(misc:[ \t]*\[)([^\]\r\n]*)(\])")


def _read(path):
    with open(path, "rb") as f:
        return f.read()


def _flags(data):
    m = MISC.search(data)
    return None if m is None else [w.strip() for w in m.group(2).split(b",") if w.strip()]


def _write_flags(path, data, flags):
    new = MISC.sub(lambda m: m.group(1) + b", ".join(flags) + m.group(3), data, count=1)
    with open(path, "wb") as f:
        f.write(new)


def _overlays(server):
    """(zone folder name, path relative to server) for every zone.yaml a module lays over the base data."""
    modules = os.path.join(server, "modules")
    for root, _dirs, files in os.walk(modules):
        parts = os.path.relpath(root, modules).replace("\\", "/").split("/")
        if "zone.yaml" in files and "data" in parts and len(parts) >= 2 and parts[-2] == "zones":
            yield parts[-1], os.path.relpath(os.path.join(root, "zone.yaml"), server).replace("\\", "/")


def _sha(data):
    return hashlib.sha256(data).hexdigest()


def _state(here):
    """(on, tracked paths, added). added = {path: {"after": sha, "orig": original misc text}} from this version;
    tracked paths with no entry in added come from the older version (paths only) and are handled with care."""
    try:
        with open(os.path.join(here, STATE), "r", encoding="utf-8") as f:
            d = json.load(f)
        files = [str(x) for x in d.get("files", [])]
        added = {}
        for k, v in (d.get("added") or {}).items():
            if isinstance(v, dict) and isinstance(v.get("after"), str) and isinstance(v.get("orig"), str):
                added[str(k)] = {"after": v["after"], "orig": v["orig"]}
        return bool(d.get("on", False)), files, added
    except (OSError, ValueError, AttributeError, TypeError):
        return False, [], {}


def _save(here, on, files, added=None):
    added = added or {}
    files = sorted(set(files) | set(added))
    with open(os.path.join(here, STATE), "w", encoding="utf-8", newline="\n") as f:
        json.dump({"on": on, "files": files, "added": added}, f, indent=0)


def wanted(here=HERE):
    return _state(here)[0]


def variable(master, here=HERE):
    """The launcher switch's variable: it remembers itself in mazurka_rule.json (the launcher program does not know it)."""
    import tkinter as tk

    def _set(*_):
        _on, files, added = _state(here)
        _save(here, bool(var.get()), files, added)

    var = tk.BooleanVar(master, value=wanted(here))
    var.trace_add("write", _set)
    return var


def _restore(data, orig):
    """The file as it was before the rule's edit: the misc list text put back exactly."""
    return MISC.sub(lambda m: m.group(1) + orig + m.group(3), data, count=1)


def apply(here=HERE, on=None):
    """Returns the overlay files changed. on=None: as the launcher switch says. LOG says what was left alone."""
    del LOG[:]
    server = os.path.join(here, "server")
    saved, tracked, added = _state(here)
    on = saved if on is None else bool(on)
    changed = []
    keep = {}                       # records that stay: path -> entry
    legacy = [r for r in tracked if r not in added]
    if on:
        for rel, ent in added.items():      # a record only holds while the file is still as the rule left it
            try:
                ok = _sha(_read(os.path.join(server, rel))) == ent["after"]
            except OSError:
                ok = False
            if ok:
                keep[rel] = ent
            else:
                LOG.append("Mazurka: %s changed since the rule edited it; no longer tracked" % rel)
        for zone, rel in _overlays(server):
            if rel in keep:
                continue
            try:
                base = os.path.join(server, "data", "zones", zone, "zone.yaml")
                if not os.path.isfile(base) or b"mazurka" not in (_flags(_read(base)) or []):
                    continue
                path = os.path.join(server, rel)
                data = _read(path)
                flags = _flags(data)
                if flags is None or b"mazurka" in flags:
                    continue            # no misc list, or the flag is already there (not ours to claim or record)
                new = MISC.sub(lambda m: m.group(1) + b", ".join(flags + [b"mazurka"]) + m.group(3), data, count=1)
                with open(path, "wb") as f:
                    f.write(new)
            except OSError as e:
                LOG.append("Mazurka: could not edit %s (%s); skipped" % (rel, e))
                continue
            keep[rel] = {"after": _sha(new), "orig": MISC.search(data).group(2).decode("latin-1")}
            changed.append(rel)
        done_legacy = [r for r in legacy if r not in keep]
    else:
        done_legacy = []
        for rel, ent in added.items():
            path = os.path.join(server, rel)
            try:
                if not os.path.isfile(path):
                    LOG.append("Mazurka: %s is gone; forgotten" % rel)
                    continue
                data = _read(path)
                if _sha(data) != ent["after"]:
                    LOG.append("Mazurka: %s changed since the rule edited it; left alone" % rel)
                    continue
                with open(path, "wb") as f:
                    f.write(_restore(data, ent["orig"].encode("latin-1")))
                changed.append(rel)
            except OSError as e:
                LOG.append("Mazurka: could not restore %s (%s); will try again" % (rel, e))
                keep[rel] = ent
        for rel in legacy:
            # Older version remembered paths only. Nothing proves the flag in such a file is ours rather than an
            # update's, so it is not touched.
            LOG.append("Mazurka: %s was tracked by an older version; cannot prove the flag is ours, left alone" % rel)
    if on or keep or done_legacy or os.path.isfile(os.path.join(here, STATE)):
        _save(here, on, done_legacy, keep)      # off with nothing to undo and no saved choice: write nothing
    return changed
