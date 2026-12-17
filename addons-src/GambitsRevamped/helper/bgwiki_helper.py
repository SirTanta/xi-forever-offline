"""bgwiki_helper.py: the BG Wiki lookup helper bundled with Gambits Revamped (advisory, display only).

Run by the addon (gr_wiki_helper.lua) with the bundled embeddable Python in helper/python/, never with a system Python:

  python.exe -I -B bgwiki_helper.py --index <bg-wiki.sqlite> query <term> [--max 3]       JSON lines on stdout
  python.exe -I -B bgwiki_helper.py --index <bg-wiki.sqlite> --out F --format lua query <term>
  python.exe -I -B bgwiki_helper.py --index <bg-wiki.sqlite> check

Standard library only. Opens the player's local copy of the offline BG Wiki index (schema 1, built by a separate indexing step)
READ-ONLY (sqlite URI mode=ro, PRAGMA query_only). No network, no writes except the --out file, which
is written to a temporary name and renamed so the addon never reads half a file. The text it prints is BG Wiki text
(CC BY-SA, BG Wiki contributors): lossy excerpts, not private server authority.
"""

import argparse
import json
import os
import re
import sqlite3
import sys
import unicodedata

MAX_SNIP = 300
MAX_TERM = 80
FORMAT = 1


def squash(s):
    s = unicodedata.normalize("NFKD", str(s)).encode("ascii", "ignore").decode("ascii")
    return re.sub(r"[^a-z0-9]", "", s.lower())


def canon(s):
    return " ".join(unicodedata.normalize("NFKC", str(s)).replace("_", " ").split()).casefold()


def ascii_text(s):
    s = unicodedata.normalize("NFKD", str(s)).encode("ascii", "ignore").decode("ascii")
    return "".join(c if 32 <= ord(c) < 127 else " " for c in s)


def clean_lines(body):
    """Lossy plain text from the index's lossy section text: template fields become 'key: value'."""
    parts = []
    for raw in body.splitlines():
        ln = raw.strip()
        if not ln or ln.lower().startswith("category:") or re.search(r"\.(jpg|png|gif)\b", ln, re.I):
            continue
        m = re.match(r"^\|\s*([^=|]{1,40}?)\s*=\s*(.*)$", ln)
        if m:
            k, v = m.group(1).strip(), m.group(2).strip()
            if not v or k.lower() in ("image", "image size", "ffxidb"):
                continue
            ln = k + ": " + v
        ln = ln.lstrip("*#:; ").replace("|", " ")
        if ln:
            parts.append(ln)
    text = " ".join(ascii_text("; ".join(parts)).split())
    if len(text) > MAX_SNIP:
        cut = text[: MAX_SNIP - 3]
        sp = cut.rfind(" ")
        text = (cut[:sp] if sp > MAX_SNIP // 2 else cut) + "..."
    return text


def section_url(url, heading):
    from urllib.parse import quote

    return url if heading == "Overview" else url + "#" + quote(heading.replace(" ", "_"))


def open_index(path):
    from pathlib import Path

    db = sqlite3.connect(Path(path).resolve().as_uri() + "?mode=ro", uri=True)
    db.execute("PRAGMA query_only=ON")
    meta = dict(db.execute("SELECT k,v FROM metadata"))
    if meta.get("schema") != "1":
        raise ValueError("unknown index schema (want schema 1 from the indexing step)")
    return db, meta


def resolve(db, term):
    """(title, article id, revid, url, also) for a term: exact title, redirect, squashed title, then prefix / FTS."""
    c = canon(term)
    row = db.execute("SELECT id,title,revid,url FROM articles WHERE canon=? AND ns=0 ORDER BY title LIMIT 1", (c,)).fetchone()
    if not row:
        dst = db.execute("SELECT dst FROM redirects WHERE src=? ORDER BY dst LIMIT 1", (c,)).fetchone()
        if dst:
            row = db.execute("SELECT id,title,revid,url FROM articles WHERE canon=? AND ns=0 LIMIT 1", (dst[0],)).fetchone()
    k = squash(term)
    also = []
    if len(k) >= 2:
        like = "".join(ch for ch in c if ch.isalnum() or ch == " ")[:MAX_TERM]
        for aid, title, revid, url in db.execute(
            "SELECT id,title,revid,url FROM articles WHERE ns=0 AND canon LIKE ? ORDER BY length(title),title LIMIT 40",
            (like[:2] + "%",),
        ):
            sk = squash(title)
            if not title[:1].isalnum():
                continue
            if not row and sk == k:
                row = (aid, title, revid, url)
            elif sk.startswith(k) and (not row or title != row[1]) and title not in also:
                if not row:
                    row = (aid, title, revid, url)
                else:
                    also.append(title)
            if len(also) >= 5:
                break
    if not row:
        words = re.findall(r"[^\W_]+", c)[:6]
        if words:
            q = " ".join('"%s"' % w.replace('"', "") for w in words)
            hit = db.execute(
                "SELECT s.article FROM search JOIN sections s ON s.id=search.rowid WHERE search MATCH ? ORDER BY bm25(search) LIMIT 1",
                ("title: " + q,),
            ).fetchone()
            if hit:
                row = db.execute("SELECT id,title,revid,url FROM articles WHERE id=?", (hit[0],)).fetchone()
    return row, also


def query(db, meta, term, max_sections):
    term = " ".join(str(term).split())[:MAX_TERM]
    if not canon(term):
        return {"status": "absent", "term": term}
    row, also = resolve(db, term)
    if not row:
        return {"status": "absent", "term": term}
    aid, title, revid, url = row
    snips = []
    for heading, body in db.execute("SELECT heading,body FROM sections WHERE article=? ORDER BY ordinal LIMIT 12", (aid,)):
        t = clean_lines(body)
        if len(t) >= 12:
            h = ascii_text(heading)
            snips.append({"heading": h, "text": t, "url": section_url(url, h)})
        if len(snips) >= max_sections:
            break
    release = meta.get("release", "")
    return {
        "status": "found",
        "term": term,
        "title": title,
        "rev": revid,
        "url": url,
        "snippets": snips,
        "also": also[:5],
        "release": release,
        "attribution": "BG Wiki contributors (CC BY-SA), archive ffxi-dev/wiki-dumps " + release,
    }


def lua_value(v):
    if v is None:
        return "nil"
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, int):
        return str(v)
    if isinstance(v, str):
        return '"' + ascii_text(v).replace("\\", "\\\\").replace('"', '\\"') + '"'
    if isinstance(v, list):
        return "{ " + ", ".join(lua_value(x) for x in v) + " }"
    if isinstance(v, dict):
        return "{ " + ", ".join("%s = %s" % (k, lua_value(v[k])) for k in sorted(v) if re.fullmatch(r"[a-z_]+", k)) + " }"
    return "nil"


def write_out(path, data):
    tmp = path + ".part"
    with open(tmp, "w", encoding="ascii", newline="\n") as f:
        f.write(data)
    os.replace(tmp, path)


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("--index", required=True)
    p.add_argument("--out")
    p.add_argument("--format", choices=("json", "lua"), default="json")
    sub = p.add_subparsers(dest="cmd", required=True)
    q = sub.add_parser("query")
    q.add_argument("term", nargs="+")
    q.add_argument("--max", type=int, default=3)
    sub.add_parser("check")
    a = p.parse_args(argv)
    try:
        if not os.path.isfile(a.index):
            raise FileNotFoundError("index not found: " + a.index)
        db, meta = open_index(a.index)
        try:
            if a.cmd == "check":
                n = db.execute("SELECT count(*) FROM articles WHERE ns=0").fetchone()[0]
                res = {"status": "ok", "schema": meta.get("schema"), "release": meta.get("release", ""), "articles": n,
                       "python": sys.version.split()[0]}
            else:
                res = query(db, meta, " ".join(a.term), max(1, min(3, a.max)))
        finally:
            db.close()
    except (OSError, sqlite3.Error, ValueError) as e:
        res = {"status": "error", "why": str(e)[:200]}
    res["format"] = FORMAT
    text = ("return " + lua_value(res) + "\n") if a.format == "lua" else (json.dumps(res, ensure_ascii=True) + "\n")
    if a.out:
        write_out(a.out, text)
    else:
        sys.stdout.write(text)
    return 0 if res["status"] in ("found", "absent", "ok") else 1


if __name__ == "__main__":
    sys.exit(main())
