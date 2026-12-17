"""Mazurka rule: puts the flag back only where the base data has it, and off undoes only its own work."""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
import mazurka_rule


def put(tmp, rel, text):
    p = tmp / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_bytes(text)
    return p


def test_on_and_off(tmp_path):
    put(tmp_path, "server/data/zones/tower/zone.yaml", b"misc: [escape, mazurka]\n")
    put(tmp_path, "server/data/zones/city/zone.yaml", b"misc: [escape]\n")
    put(tmp_path, "server/data/zones/field/zone.yaml", b"misc: [mazurka]\n")
    t = put(tmp_path, "server/modules/phoenix/data/zones/tower/zone.yaml", b"a: 1\r\nmisc: [escape, pet]\r\nb: 2\r\n")
    c = put(tmp_path, "server/modules/phoenix/data/zones/city/zone.yaml", b"misc: [escape]\n")
    f = put(tmp_path, "server/modules/phoenix/data/zones/field/zone.yaml", b"misc: [mazurka]\n")
    assert len(mazurka_rule.apply(str(tmp_path), True)) == 1
    assert t.read_bytes() == b"a: 1\r\nmisc: [escape, pet, mazurka]\r\nb: 2\r\n"
    assert c.read_bytes() == b"misc: [escape]\n"
    assert mazurka_rule.apply(str(tmp_path), True) == []
    assert len(mazurka_rule.apply(str(tmp_path), False)) == 1
    assert t.read_bytes() == b"a: 1\r\nmisc: [escape, pet]\r\nb: 2\r\n"
    assert f.read_bytes() == b"misc: [mazurka]\n"


def test_default_off_writes_nothing(tmp_path):
    """First run: no mazurka_rule.json means off. apply() touches no zone file and writes no state file."""
    put(tmp_path, "server/data/zones/tower/zone.yaml", b"misc: [escape, mazurka]\n")
    t = put(tmp_path, "server/modules/phoenix/data/zones/tower/zone.yaml", b"misc: [escape, pet]\n")
    assert mazurka_rule.wanted(str(tmp_path)) is False
    assert mazurka_rule.apply(str(tmp_path)) == []
    assert t.read_bytes() == b"misc: [escape, pet]\n"
    assert not (tmp_path / "mazurka_rule.json").exists()


def test_saved_on_is_kept(tmp_path):
    """An install whose mazurka_rule.json already says on stays on."""
    put(tmp_path, "server/data/zones/tower/zone.yaml", b"misc: [escape, mazurka]\n")
    t = put(tmp_path, "server/modules/phoenix/data/zones/tower/zone.yaml", b"misc: [escape, pet]\n")
    (tmp_path / "mazurka_rule.json").write_text('{"on": true, "files": []}', encoding="utf-8")
    assert mazurka_rule.wanted(str(tmp_path)) is True
    assert len(mazurka_rule.apply(str(tmp_path))) == 1
    assert t.read_bytes() == b"misc: [escape, pet, mazurka]\n"


BASE = b"misc: [escape, mazurka]\n"
OVER = "server/modules/phoenix/data/zones/tower/zone.yaml"


def tower(tmp, overlay=b"misc: [escape, pet]\n"):
    put(tmp_path_of(tmp), "server/data/zones/tower/zone.yaml", BASE)
    return put(tmp_path_of(tmp), OVER, overlay)


def tmp_path_of(tmp):
    return tmp


def test_on_only_where_base_has_it_and_overlay_lacks_it(tmp_path):
    put(tmp_path, "server/data/zones/city/zone.yaml", b"misc: [escape]\n")
    c = put(tmp_path, "server/modules/phoenix/data/zones/city/zone.yaml", b"misc: [escape]\n")
    t = tower(tmp_path)
    assert mazurka_rule.apply(str(tmp_path), True) == ["modules/phoenix/data/zones/tower/zone.yaml"]
    assert c.read_bytes() == b"misc: [escape]\n"
    assert t.read_bytes() == b"misc: [escape, pet, mazurka]\n"


def test_off_restores_exactly(tmp_path):
    t = tower(tmp_path, b"a: 1\r\nmisc: [escape,pet]\r\nb: 2\r\n")
    mazurka_rule.apply(str(tmp_path), True)
    assert b"mazurka" in t.read_bytes()
    mazurka_rule.apply(str(tmp_path), False)
    assert t.read_bytes() == b"a: 1\r\nmisc: [escape,pet]\r\nb: 2\r\n"
    assert not mazurka_rule.wanted(str(tmp_path))


def test_upstream_replaces_overlay_with_flag_then_off_keeps_it(tmp_path):
    """THE REGRESSION: on, an update ships the flag itself in the overlay, off: the update's flag stays."""
    t = tower(tmp_path)
    mazurka_rule.apply(str(tmp_path), True)
    t.write_bytes(b"x: 2\nmisc: [escape, pet, mazurka]\n")      # upstream's own file, flag included
    assert mazurka_rule.apply(str(tmp_path), False) == []
    assert t.read_bytes() == b"x: 2\nmisc: [escape, pet, mazurka]\n"
    assert any("left alone" in x for x in mazurka_rule.LOG)
    assert json.loads((tmp_path / "mazurka_rule.json").read_text())["files"] == []


def test_upstream_replaced_without_flag_then_on_again_reclaims_only_then(tmp_path):
    t = tower(tmp_path)
    mazurka_rule.apply(str(tmp_path), True)
    t.write_bytes(b"misc: [escape, pet, fresh]\n")             # replaced, flag gone
    assert len(mazurka_rule.apply(str(tmp_path), True)) == 1
    assert t.read_bytes() == b"misc: [escape, pet, fresh, mazurka]\n"
    mazurka_rule.apply(str(tmp_path), False)
    assert t.read_bytes() == b"misc: [escape, pet, fresh]\n"


def test_player_edit_after_on_is_untouched_by_off(tmp_path):
    t = tower(tmp_path)
    mazurka_rule.apply(str(tmp_path), True)
    t.write_bytes(t.read_bytes() + b"# my note\n")
    assert mazurka_rule.apply(str(tmp_path), False) == []
    assert t.read_bytes() == b"misc: [escape, pet, mazurka]\n# my note\n"


def test_on_twice_is_idempotent(tmp_path):
    t = tower(tmp_path)
    assert len(mazurka_rule.apply(str(tmp_path), True)) == 1
    st = (tmp_path / "mazurka_rule.json").read_text()
    assert mazurka_rule.apply(str(tmp_path), True) == []
    assert t.read_bytes() == b"misc: [escape, pet, mazurka]\n"
    assert (tmp_path / "mazurka_rule.json").read_text() == st
    mazurka_rule.apply(str(tmp_path), False)
    assert t.read_bytes() == b"misc: [escape, pet]\n"


def test_on_never_claims_a_flag_that_is_already_there(tmp_path):
    t = tower(tmp_path, b"misc: [escape, mazurka]\n")
    assert mazurka_rule.apply(str(tmp_path), True) == []
    assert json.loads((tmp_path / "mazurka_rule.json").read_text())["added"] == {}
    mazurka_rule.apply(str(tmp_path), False)
    assert t.read_bytes() == b"misc: [escape, mazurka]\n"


def test_old_format_json_is_left_alone_safely(tmp_path):
    """The earlier version saved paths only. Nothing proves the flag is ours, so off does not touch the file."""
    t = tower(tmp_path, b"misc: [escape, pet, mazurka]\n")
    (tmp_path / "mazurka_rule.json").write_text(
        '{"on": true, "files": ["modules/phoenix/data/zones/tower/zone.yaml"]}', encoding="utf-8")
    assert mazurka_rule.apply(str(tmp_path), False) == []
    assert t.read_bytes() == b"misc: [escape, pet, mazurka]\n"
    assert any("older version" in x for x in mazurka_rule.LOG)
    d = json.loads((tmp_path / "mazurka_rule.json").read_text())
    assert d["on"] is False and d["files"] == [] and d["added"] == {}


def test_old_format_json_with_on_still_works(tmp_path):
    t = tower(tmp_path)
    (tmp_path / "mazurka_rule.json").write_text('{"on": true, "files": ["gone/zone.yaml"]}', encoding="utf-8")
    assert len(mazurka_rule.apply(str(tmp_path))) == 1
    assert t.read_bytes() == b"misc: [escape, pet, mazurka]\n"
    mazurka_rule.apply(str(tmp_path), False)
    assert t.read_bytes() == b"misc: [escape, pet]\n"


def test_garbage_json_means_off(tmp_path):
    t = tower(tmp_path)
    (tmp_path / "mazurka_rule.json").write_text('{"on": true, "added": 5, "files": 7}', encoding="utf-8")
    assert mazurka_rule.apply(str(tmp_path)) in ([], ["modules/phoenix/data/zones/tower/zone.yaml"])
    (tmp_path / "mazurka_rule.json").write_text("not json", encoding="utf-8")
    assert mazurka_rule.wanted(str(tmp_path)) is False


def test_file_missing_and_locked(tmp_path, monkeypatch):
    t = tower(tmp_path)
    mazurka_rule.apply(str(tmp_path), True)
    real = open
    def locked(path, mode="r", *a, **k):
        if "w" in mode and str(path).endswith("zone.yaml"):
            raise PermissionError("locked")
        return real(path, mode, *a, **k)
    monkeypatch.setattr("builtins.open", locked)
    assert mazurka_rule.apply(str(tmp_path), False) == []           # locked: nothing lost, tried again later
    monkeypatch.undo()
    assert b"mazurka" in t.read_bytes()
    assert list(json.loads((tmp_path / "mazurka_rule.json").read_text())["added"])
    mazurka_rule.apply(str(tmp_path), False)
    assert t.read_bytes() == b"misc: [escape, pet]\n"
    mazurka_rule.apply(str(tmp_path), True)
    t.unlink()
    assert mazurka_rule.apply(str(tmp_path), False) == []           # gone: forgotten, no error
    assert json.loads((tmp_path / "mazurka_rule.json").read_text())["files"] == []


def test_on_with_locked_file_skips_and_records_nothing(tmp_path, monkeypatch):
    t = tower(tmp_path)
    real = open
    def locked(path, mode="r", *a, **k):
        if "w" in mode and str(path).endswith("zone.yaml"):
            raise PermissionError("locked")
        return real(path, mode, *a, **k)
    monkeypatch.setattr("builtins.open", locked)
    assert mazurka_rule.apply(str(tmp_path), True) == []
    monkeypatch.undo()
    assert t.read_bytes() == b"misc: [escape, pet]\n"
    assert json.loads((tmp_path / "mazurka_rule.json").read_text())["added"] == {}
