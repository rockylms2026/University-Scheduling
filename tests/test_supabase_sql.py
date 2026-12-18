"""supabase/setup.sql must survive editors that split statements without understanding comments."""
import re
from pathlib import Path

SETUP = Path(__file__).resolve().parent.parent / "supabase" / "setup.sql"


def split(text: str, comments: bool) -> list[str]:
    out, buf, i, quote, dollar = [], [], 0, False, None
    while i < len(text):
        ch = text[i]
        if dollar:
            if text.startswith(dollar, i):
                buf.append(dollar); i += len(dollar); dollar = None
                continue
        elif quote:
            if ch == "'":
                quote = False
        else:
            if comments and text.startswith("--", i):
                j = text.find("\n", i)
                i = len(text) if j < 0 else j
                continue
            m = re.match(r"\$[A-Za-z_]*\$", text[i:])
            if m:
                dollar = m.group(0); buf.append(dollar); i += len(dollar)
                continue
            if ch == "'":
                quote = True
            elif ch == ";":
                out.append("".join(buf).strip()); buf = []; i += 1
                continue
        buf.append(ch); i += 1
    return out


def test_comments_do_not_change_how_setup_splits():
    text = SETUP.read_text()
    strip = lambda s: re.sub(r"--[^\n]*", "", s).split()
    proper, naive = split(text, True), split(text, False)
    assert [strip(s) for s in proper] == [strip(s) for s in naive]


def test_functions_never_delete_or_update_without_where():
    # Supabase refuses a delete or update with no where clause when it comes through the app.
    import re
    from pathlib import Path
    sql = (Path(__file__).resolve().parent.parent / "supabase" / "schema.sql").read_text()
    bad = []
    for body in re.findall(r"create or replace function.*?\$\$(.*?)\$\$", sql, re.S | re.I):
        for stmt in re.findall(r"\b(?:delete from|update\s+(?!set\b)\S+\s+set)\b[^;]*;", body, re.I):
            if not re.search(r"\bwhere\b", stmt, re.I):
                bad.append(stmt.strip())
    assert not bad, bad
