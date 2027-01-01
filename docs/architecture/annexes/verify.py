"""Qualification des exemples documentaires uniquement. Aucun accès réseau."""
from concurrent.futures import ThreadPoolExecutor
from decimal import Decimal
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Barrier
import csv
import json
import re
import sqlite3
import subprocess
import sys
import jsonschema

HERE = Path(__file__).resolve().parent
DOCS = HERE.parent

def load(name):
    return json.loads((HERE / name).read_text(encoding="utf-8"))

def commands():
    schema = load("command.schema.json")
    jsonschema.Draft202012Validator.check_schema(schema)
    validator = jsonschema.Draft202012Validator(schema)
    cases = load("commands.json")
    assert len(cases) == 4 and sum(v["valid"] for v in cases) == 2
    for v in cases:
        assert validator.is_valid(v["message"]) == v["valid"]
    print("JSON_SCHEMA_OK 4")

def compile_examples(tmp):
    for name in ("contracts", "n01", "mutation"):
        src = HERE / ("contracts.nim" if name == "contracts" else "n01.nim")
        mode = ["-d:mutationLf"] if name == "mutation" else []
        subprocess.run(["nim", "c", "-d:release", "--skipUserCfg:on", "--skipParentCfg:on",
                        "--skipProjCfg:on", "--hints:off", *mode,
                        "--nimcache:" + str(tmp / ("cache_" + name)),
                        "-o:" + str(tmp / name), str(src)], cwd=tmp, check=True, timeout=90)
    subprocess.run([tmp/"contracts"], check=True, cwd=tmp, timeout=5)
    cases = load("cli-cases.json")
    for case in cases:
        for name in ("n01", "mutation"):
            proc = subprocess.run([tmp/name], cwd=tmp, capture_output=True,
                                  input=bytes.fromhex(case["stdinHex"]), timeout=5)
            assert proc.returncode == case["exit"] and proc.stderr.hex() == case["stderrHex"]
            expected = bytes.fromhex(case["stdoutHex"])
            if name == "n01":
                assert proc.stdout == expected
            else:
                assert proc.stdout != expected and proc.stdout == expected + b"\n"
    print("N01_OK", len(cases), "MUTATIONS_REJECTED", len(cases))

def admission(tmp):
    path = tmp/"test.sqlite"
    def db():
        conn = sqlite3.connect(path, timeout=5, isolation_level=None)
        conn.execute("PRAGMA foreign_keys=ON")
        return conn
    conn = db()
    conn.executescript((HERE/"admission.sql").read_text())
    conn.execute("INSERT INTO projects(project,revision,ceiling) VALUES ('p',0,1)")
    conn.close()
    barrier = Barrier(2)
    def attempt(key, fingerprint, sync=False):
        c = db()
        try:
            if sync:
                barrier.wait(timeout=5)
            c.execute("BEGIN IMMEDIATE")
            existing = c.execute("SELECT body_hash,receipt FROM commands WHERE project='p' AND command_id=?", (key,)).fetchone()
            if existing:
                c.rollback()
                return existing[1] if existing[0] == fingerprint else "conflict"
            updated = c.execute("""UPDATE projects SET held=held+1,revision=revision+1
                                WHERE project='p' AND ceiling-spent-held>=1""")
            if updated.rowcount != 1:
                c.rollback()
                return "denied"
            c.execute("INSERT INTO commands VALUES ('p',?,'actor',?,?)", (key,fingerprint,key))
            c.execute("INSERT INTO effects VALUES (?,'p',?,0,1,1,'reserved')", (key,key))
            c.commit()
            return key
        finally:
            c.close()
    with ThreadPoolExecutor(2) as pool:
        a, b = [pool.submit(attempt, k, "h", True) for k in ("a", "b")]
        result = [a.result(), b.result()]
    assert result.count("denied") == 1
    winner = next(x for x in result if x != "denied")
    assert attempt(winner,"h") == winner
    assert attempt(winner,"modified") == "conflict"
    conn = db()
    assert conn.execute("SELECT revision,held,spent FROM projects").fetchone() == (1,1,0)
    assert conn.execute("SELECT count(*) FROM effects").fetchone() == (1,)
    conn.close()
    print("SQLITE_OK 2 contenders, 1 reservation, 1 receipt")

def measurements():
    data = load("../reference/resultats.json")
    with (DOCS/"reference/cas.csv").open(newline="", encoding="utf-8") as f:
        rows = list(csv.DictReader(f))
    assert len(rows) == len({(r["passage"],r["lot"],r["scenario"]) for r in rows}) == 48
    assert sum(int(x["cost_microusd"]) for x in rows) == int(data["total"]["cost_microusd"]) == 1036891
    cases = [c for run in data["runs"] for c in run["cases"] if c["group"] == "autonomous"]
    assert len(cases) == 28 and sum(c["status"]=="qualified" for c in cases)==7
    after = [c for c in cases if c["status"]!="qualified" and c["commands"][0]["plan_version"]>0]
    assert len(after)==12 and sum(c["metrics"]["physical_exchanges"] for c in after)==239
    assert sum(c["metrics"]["physical_exchanges"] for c in cases)==292
    assert sum(int(c["metrics"]["cost_microusd"]) for c in cases)==899431
    print("REFERENCE_OK 48, 7/28, 239/292")
    x = Decimal
    restaurant = x(".20")*(x(6)/8+x(5)/6)+x(".15")*(x(".25")+x(".25")+x(".5")+1)
    assert restaurant.quantize(x(".0001")) == x(".6167")
    assert 20+30-(30+4+x(".1")*20) == 14
    assert (3000*750000+1000*75000+500*4500000)//1000000 == 4575
    assert round((20000+x(".30")*60000)/(x(".70")+x(".30")*x(".80"))) == 40426
    assert x(21+14+3+2+9)/70 == x(".70")
    print("FORMULAS_OK H01 H04 H11 PRICE COHORT")

def docs():
    files = sorted(DOCS.rglob("*.md"))
    assert len(list(DOCS.glob("[0-9][0-9]_*.md"))) == 23
    assert len(list((DOCS/"work-packages").glob("[0-9][0-9][ABC].md"))) == 42
    for path in files:
        body = path.read_text(encoding="utf-8")
        assert body.startswith("# ") and body.count("```") % 2 == 0
        for link in re.findall(r"\]\(([^)#]+)",body):
            if not link.startswith(("https://","http://")):
                assert (path.parent/link).exists(), (path,link)
        for block in re.findall(r"```json\n(.*?)```",body,re.S):
            json.loads(block)
    print("DOCS_OK", len(files))

if __name__ == "__main__":
    if not __debug__:
        sys.exit("Réactiver les assertions Python.")
    with TemporaryDirectory() as directory:
        tmp = Path(directory)
        commands()
        admission(tmp)
        measurements()
        compile_examples(tmp)
        docs()
