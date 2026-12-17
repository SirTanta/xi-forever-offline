"""House-rule changes to the game's item data (FFXI Offline kit). The launcher runs apply() before it starts the servers.

  python house_rules.py     apply them now (the map server must be stopped; it reads item data when it starts)

Experience bands, as on HorizonXI (2026-11-29; the rest of their rules are in modules/custom/late/exp_band.lua):
  Empress Band 10 charges, 15 minutes between uses; Emperor Band 5 charges, 1 hour; Chariot Band 3 charges, 16 hours.
Forever Ring (Kupofried's Ring, 2026-11-29): 3 charges (modules/custom/lua/forever_ring.lua).
"""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))

# (sql, params, what) - each one safe to run again
RULES = [
    ("UPDATE item_usable SET maxCharges = ?, reuseDelay = ? WHERE itemid = ?", (10, 15 * 60, 15762),
     "Empress Band: 10 charges, 15 minutes between uses"),
    ("UPDATE item_usable SET maxCharges = ?, reuseDelay = ? WHERE itemid = ?", (5, 3600, 15763),
     "Emperor Band: 5 charges, 1 hour between uses"),
    ("UPDATE item_usable SET maxCharges = ?, reuseDelay = ? WHERE itemid = ?", (3, 16 * 3600, 15761),
     "Chariot Band: 3 charges, 16 hours between uses"),
    ("UPDATE item_usable SET maxCharges = ? WHERE itemid = ?", (3, 15840),
     "Forever Ring (Kupofried's Ring): 3 charges, never recharged"),
    # (2026-12-12, Hurami) the Fisher's Torque is a level 81 item on retail; this world stops at 75 (the game file: fishers_torque.py)
    ("UPDATE item_equipment SET level = ? WHERE itemId = ? AND level = ?", (75, 10925, 81),
     "Fisher's Torque: level 75"),
]


def load_config(here=HERE):
    with open(os.path.join(here, "config.json"), "r", encoding="utf-8-sig") as f:
        return json.load(f)


def connect(cfg):
    import mariadb

    return mariadb.connect(host=cfg.get("db_host", "127.0.0.1"), port=int(cfg.get("db_port", 3306)),
                           user=cfg["db_user"], password=cfg["db_pass"], database=cfg["db_name"])


def apply(cfg, conn=None):
    """Returns the rules that changed something."""
    own = conn is None
    conn = conn or connect(cfg)
    changed = []
    try:
        cur = conn.cursor()
        for sql, params, what in RULES:
            cur.execute(sql, params)
            if cur.rowcount:
                changed.append(what)
        conn.commit()
        cur.close()
        try:                # (2026-12-08, Torvo) RULES > Comforts "Dynamis currency on the auction house" (dyna_ah.py)
            import dyna_ah
            import launcher_core
            on = bool(launcher_core.load_rates(HERE).get("dyna_currency_ah", False))
            if dyna_ah.apply_db(conn, on):
                changed.append("Dynamis currency: " + ("can go on" if on else "kept off") + " the auction house")
        except ImportError:
            pass
        try:                # RULES > Comforts "Mazurka wherever retail allows it" (mazurka_rule.py): zone files, no database
            import mazurka_rule
            n = len(mazurka_rule.apply(HERE))
            if n:
                changed.append("Mazurka: %s in %d zone files" % ("allowed" if mazurka_rule.wanted(HERE) else "removed again", n))
            changed.extend(mazurka_rule.LOG)        # files it left alone because they changed since its edit
        except ImportError:
            pass
        cur = conn.cursor()
        cur.close()
    finally:
        if own:
            conn.close()
    return changed


if __name__ == "__main__":
    done = apply(load_config())
    print("\n".join(done) if done else "Already applied - nothing to change.")
    sys.exit(0)
