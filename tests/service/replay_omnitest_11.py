"""Rehearse the public packs against a loopback server and a synthetic tariff.

Pass the clean NimFactory CLI and the exact Omnitest card. The card supplies
the experimental settings. The only endpoint is WireFixture's local socket.
"""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace

import test_campaign_cli as fixtures
from test_campaign_cli import REPO, PLAN, WireFixture, hermetic_environment, recovery_fixture, write_json

sys.path.insert(0, str(REPO / "scripts/qa"))
import omnitest_campaign as recipe


def plan(goal, files, test):
    data = json.loads(PLAN)
    data["summary"] = data["mandate_sketch"]["goal"] = data["objective_contract"]["goal"] = goal
    data["mandate_sketch"]["files_likely"] = data["objective_contract"]["expected_files"] = files
    case = {"schema":"nimfactory.command-case/0.1", "argv":["python3",test],
            "exit_code":0, "stdout_exact":"ok\n", "timeout_ms":9000}
    checks = ["file_exists:" + path for path in files] + ["command_case:" + json.dumps(case,separators=(",",":"))]
    data["steps"] = [{"id":"all", "title":goal, "target_files":files, "depends_on":[],
                      "postconditions":checks}]
    data["final_criteria"] = data["objective_contract"]["checks"] = checks
    return json.dumps(data)


def tool(name, path, **arguments):
    return {"name":name, "arguments":dict(path=path, **arguments)}


def responses(pack):
    def create(path, content):
        return tool("workCreate", path, content=content)

    totals = """def aggregate(rows):
    if not isinstance(rows, list):
        raise ValueError()
    sums = {}
    for row in rows:
        if not isinstance(row, dict):
            raise ValueError()
        key, value = row.get('category'), row.get('amount')
        if not isinstance(key, str) or not key or type(value) is not int:
            raise ValueError()
        sums[key] = sums.get(key, 0) + value
    return sums
"""
    reader = """import json
import sys

def read_rows():
    return json.load(sys.stdin)
"""
    main = """import json
from reader import read_rows
from totals import aggregate

if __name__ == '__main__':
    try:
        print(json.dumps(aggregate(read_rows())))
    except ValueError:
        raise SystemExit(2)
"""
    tests = """from totals import aggregate
assert aggregate([dict(category='a', amount=3), dict(category='a', amount=-2)]) == {'a':1}
assert aggregate([]) == {}
for wrong in [None, {}, [dict(category='a', amount=False)], [dict(category='',amount=0)]]:
    try:
        aggregate(wrong)
    except ValueError:
        continue
    raise AssertionError()
print('ok')
"""
    prev = (pack/'seed-modify/main.py').read_text()
    new = """import sys
from stats import total
from statistics import median

if __name__ == '__main__':
    args = sys.argv[1:]
    func = total
    if args and args[0] == '--median':
        func = median
        args = args[1:]
    if not args:
        sys.exit(2)
    try:
        values = [int(x) for x in args]
        print(func(values))
    except ValueError:
        sys.exit(2)
"""
    regression = """import sys, subprocess
from stats import total
assert total([1, 5]) == 6
for argv,expected in [(['2','9'],11),(['--median','2','9'],5.5),(['--median','7','5','-1'],5)]:
    got = subprocess.check_output([sys.executable,'-B','main.py']+argv)
    assert float(got) == expected
assert subprocess.run([sys.executable,'-B','main.py','--median','error']).returncode != 0
print('ok')
"""
    _, recovery = recovery_fixture()
    gates = [PLAN, create("hello.py","print('bonjour')\n"), "livré", recovery[0]]
    aggregate = plan("Agrégation JSON et tests", ["totals.py","main.py","reader.py","test_totals.py"],
                     "test_totals.py")
    median = plan("Étendre le CLI aux médianes et vérifier total", ["main.py","test_stats.py"],
                  "test_stats.py")
    mains = [aggregate, create("totals.py", totals), create("reader.py", reader),
             create("main.py", main), create("test_totals.py", tests), "tests prêts",
             median, tool("workRead","main.py"), tool("workEdit","main.py",oldText=prev,
             newText=new,expectedRevision=hashlib.sha256(prev.encode()).hexdigest()),
             create("test_stats.py",regression), tool("workRead","test_stats.py"),
             tool("workRead","main.py"), "voici les changements", *recovery[1:]]
    return gates, mains


def interval_responses():
    source = """def merge_intervals(intervals):
    if not isinstance(intervals, list):
        raise ValueError()
    for pair in intervals:
        if (not isinstance(pair, list) or len(pair) != 2 or
                any(type(x) is not int for x in pair) or pair[0] > pair[1]):
            raise ValueError()
    merged = []
    for lo, hi in sorted(intervals):
        if merged and lo <= merged[-1][1]:
            merged[-1][1] = max(merged[-1][1], hi)
        else:
            merged.append([lo, hi])
    return merged
"""
    main = """import json, sys
from intervals import merge_intervals

if __name__ == '__main__':
    try:
        print(json.dumps(merge_intervals(json.load(sys.stdin))))
    except ValueError:
        raise SystemExit(2)
"""
    tests = """import unittest
from intervals import merge_intervals

class Regression(unittest.TestCase):
    def test_overlap(self):
        self.assertEqual(merge_intervals([[3,8],[1,3]]), [[1,8]])
    def test_adjacent(self):
        self.assertEqual(merge_intervals([[1,2],[3,4]]), [[1,2],[3,4]])
    def test_invalid(self):
        with self.assertRaises(ValueError):
            merge_intervals([[True,3]])

if __name__ == '__main__':
    result = unittest.main(exit=False).result
    if not result.wasSuccessful():
        raise SystemExit(1)
    print('ok')
"""
    return [plan("Fusionner les intervalles et vérifier l'API",
                 ["intervals.py","main.py","test_intervals.py"],"test_intervals.py"),
            tool("workCreate","intervals.py",content=source),
            tool("workCreate","main.py",content=main),
            tool("workCreate","test_intervals.py",content=tests),
            "livré"]


def rehearse(binary, card, interrupt=False):
    if interrupt and card["number"] != 16:
        raise ValueError("the isolated interruption witness requires card 16")
    provider = "ollama-cloud"
    params = card["recipe"]["parameters"]
    if card["number"] not in (11, 12, 13, 14, 15, 16) or params["provider"] != provider or card["budget_usd"] != 5:
        raise ValueError("unexpected card")
    pack = REPO / "tests/fixtures/campaigns/omnitest"
    pack2 = pack.parent/"omnitest-recovery"
    assert params["pack"] == str(pack.relative_to(REPO))
    assert params["recovery-pack"] == str(pack2.relative_to(REPO))
    extra = pack.parent/"omnitest-generalization" if card["number"] in (13, 14, 15, 16) else None
    if extra:
        assert params["extra-pack"] == str(extra.relative_to(REPO))
    paired = card["number"] == 16
    cases_expected = 72 if paired else 56 if extra else 48
    sends_expected = 256 if paired else 208 if extra else 168
    options = SimpleNamespace(**{key.replace("-","_"):value for key,value in params.items()},
                              budget_usd=5, local_only="no")
    kit = SimpleNamespace(read_json=lambda p: json.loads(p.read_text()), budget_micros=lambda b:int(b)*1_000_000)
    with tempfile.TemporaryDirectory(prefix="nf-dual-") as tmp, WireFixture(provider) as wire:
        base = Path(tmp)
        env = hermetic_environment(tmp)
        env[wire.key_env] = "synthetic-campaign-key"
        version = json.loads(subprocess.check_output([binary,"campaign","version"],env=env))
        sha = version["candidate_sha"]
        if not version["build_clean"] or sha != card["version"]:
            raise ValueError("wrong binary or source tree")
        catalog = fixtures.priced_catalog(provider,wire.base_url)
        pricing = catalog["models"][0]
        catalog["models"] = [dict(pricing,id=model) for model in (options.model,options.compare_model)]
        write_json(base/"catalog.json",catalog)
        spec = recipe.manifest(kit,pack,sha,options,base/"catalog.json",wire.base_url,
                               recovery_pack=pack2,extra_pack=extra)
        assert [x["id"] for x in spec["targets"]] == ["a1","b1","b2","a2","b3","a3","a4","b4"]
        budget = dict(spec["budget"])
        if paired:
            series = budget.pop("series")
            assert sum(int(s["ceiling_microusd"]) for s in series) == 5_000_000
            assert sum(s["max_sends"] for s in series) == 448
            assert [s["scenario_id"] for s in series] == [s["id"] for s in spec["scenarios"]]
            for i,j in ((0,7),(3,8)):
                original = spec["scenarios"][i]
                assert spec["scenarios"][j] == dict(original,id=original["id"]+"-patch",coder_mode="json_patch")
        assert budget == {"max_sends":448 if extra else 384,"ceiling_microusd":"5000000"}
        manifest = base/"input.json"
        write_json(manifest,spec)
        gates, mains = responses(pack)
        if card["number"] in (12, 13, 14, 15, 16):
            # One strategy delta replaces the old full-plan response.
            # All other responses and all independent oracles stay fixed.
            mains[-3] = json.dumps({
                "schema":"nimfactory.strategy-revision/0.1",
                "plan_version":1, "step_id":"repair",
                "task_goal":"Exposer aggregate au niveau module et appeler cette fonction depuis la CLI.",
                "change_notes":"Réparer le symbole manquant sans changer le mandat."})
        if extra:
            mains[-4:-4] = interval_responses()
        if card["number"] in (15, 16):
            blocks = {"aggregate":mains[:6], "modify":mains[6:13], "merge-intervals":mains[13:-4],
                      "recovery-median":mains[-4:-3], "recovery-aggregation":mains[-3:]}
            order = ["aggregate","merge-intervals","recovery-median","recovery-aggregation","modify"]
            if paired:
                gates += [PLAN,fixtures.STEP]
                order.insert(2,"merge-intervals-patch")
                reference = blocks["merge-intervals"]
                # Same plan, bytes and oracle. The patch coder splits this
                # multi-file step into three ordered single-file writers.
                patches = [json.dumps({"decision":"write target","target_file":item["arguments"]["path"],
                                       "patched_content":item["arguments"]["content"]})
                           for item in reference[1:-1]]
                blocks["merge-intervals-patch"] = [reference[0],*patches]
            assert spec["scenario_rounds"] == order
            phases = [gates] + [blocks[key] for key in order]
        else:
            phases = [gates,mains]
        wire.responses = [item for phase in phases for _ in spec["targets"] for item in phase]
        expected = [t["model"] for phase in phases for t in spec["targets"] for _ in phase]

        if interrupt:
            # One failed exchange after the first tool edit. No responses exist
            # for later slots of this series. The other series stay unchanged.
            start = 8 * (len(gates) + len(blocks["aggregate"]))
            assert wire.responses[start + 1]["name"] == "workCreate"
            wire.fail_at[start+2] = 500
            wire.responses[start+2:start+8*len(reference)] = ["lost"]
            del expected[start+3:start+8*len(reference)]

        def invoke(*args):
            proc = subprocess.run([binary,"campaign",*args,"--input",manifest,"--out",base/"campaign"],
                                  env=env,capture_output=True,text=True,timeout=1200)
            report = json.loads(proc.stdout)
            if interrupt and args[0]=="run":
                assert proc.returncode and report["status"]=="unknown"
            elif proc.returncode:
                raise RuntimeError([(r["scenario_id"],r.get("reason")) for r in report.get("cases",[])
                                    if not r["qualified"]])
            return report

        prepared = invoke("prepare")
        assert not wire.records and prepared["admitted"] and len(prepared["cases"]) == cases_expected
        assert prepared["inference_calls_this_command"] == 0
        frozen = {"source_sha":sha,"binary_sha256":prepared["binary_sha256"],
                  "native_fingerprint":prepared["fingerprint"],"jobs":recipe.campaign_jobs(spec)}
        previous = None
        for attempt in ("first","replay"):
            report = invoke("run","--authorize-candidate",sha,"--allow-paid")
            public = recipe.projection(report,frozen)
            rows = public["cases"]
            if paired:
                assert public["budget"]["sends_spent"] == len(expected) - int(interrupt)
                assert [r["series"] for r in rows] == list(range(1,10))*8
                for r in rows:
                    if r["status"]=="blocked": continue
                    sub = r["series_budget_after"]
                    assert sub["sends_spent"]+sub["sends_reserved"]<=sub["max_sends"]
                    assert int(sub["spent_microusd"])+int(sub["reserved_microusd"])<=int(sub["ceiling_microusd"])
                assert all(r["qualified"] and r["oracle_outcome"]=="pass" and
                           r["coder_mode"]=="json_patch" and r["persisted_progress"]["step_counts"]["done"]==3
                           for r in rows if r["series"]==9)
            if interrupt:
                stopped = [r for r in rows if r["series"]==4]
                assert [r["status"] for r in stopped] == ["unknown"] + ["blocked"]*7
                assert stopped[0]["transport"]["http_status"]==500 and stopped[0]["owner_work_preserved"]
                assert all(r["failure_reason"]=="series_interrupted" for r in stopped[1:])
                assert all(r["qualified"] and r["oracle_outcome"]=="pass" and r["trace_complete"]
                           for r in rows if r["series"]!=4)
                assert not wire.errors and [x["body"]["model"] for x in wire.records]==expected
                assert len(wire.records)==219 and public["budget"]["sends_reserved"]==1
                assert previous is None or previous==public["budget"]
                previous = public["budget"]
                print(attempt, "qualified=64 interrupted=1 blocked=7 reserved=1 synthetic_sends_total=219 paid_sends=0", flush=True)
                continue
            if card["number"] in (15, 16):
                scheduled = sorted(report["cases"],key=lambda r:r["schedule_position"])
                assert [r["scenario_id"] for r in scheduled[24 if paired else 16:]] == [key for key in order for _ in range(8)]
                assert [r["schedule_position"] for r in rows] == [r["schedule_position"] for r in report["cases"]]
                spent = 0
                for index, row in enumerate(scheduled,1):
                    assert row["schedule_position"] == index
                    assert row["budget_before"]["sends_spent"] == spent
                    spent += row["metrics"]["physical_exchanges"]
                    assert row["budget_after"]["sends_spent"] == spent
                assert spent == sends_expected
            assert all(r["qualified"] and r["trace_complete"] and r["owner_work_preserved"]
                       and r["destination_delivered"] for r in rows)
            assert all(r["verification_scope"] == "delivered_destination" and
                       r["oracle_status"] == "executed" and r["oracle_outcome"] == "pass" and
                       r["unresolved_invocation"] is None and r["trace_issue"] is None for r in rows)
            assert all(r["oracle"]["outcome"] == "pass" for r in report["cases"])
            assert not wire.errors and [x["body"]["model"] for x in wire.records] == expected
            assert len(expected) == public["budget"]["sends_spent"] == sends_expected
            assert public["budget"]["sends_reserved"] == 0
            assert public["budget"]["ceiling_microusd"] == "5000000"
            assert not any(key in json.dumps(public) for key in
                           ["initial_content","test_stats.py","synthetic-campaign-key","totals.py"])
            assert sum(r["track"] == "recovery" for r in rows) == 24
            assert sum(r["metrics"]["local_repairs"] for r in rows) == 16
            assert sum(r["metrics"]["auto_revisions"] for r in rows) == 8
            if card["number"] in (12, 13, 14, 15, 16):
                observed = [r for r in report["cases"] if r["scenario_id"] == "recovery-aggregation"]
                assert len(observed) == 8
                for row in observed:
                    assert any(i.get("diagnostic",{}).get("revision_format") == "strategy_delta"
                               for c in row["commands"] for i in c["interventions"])
            if extra:
                novel = [r for r in report["cases"] if r["scenario_id"] == "merge-intervals"]
                assert len(novel) == 8 and all(r["qualified"] for r in novel)
                assert all(r["verification_scope"] == "delivered_destination" and
                       r["oracle_status"] == "executed" and r["oracle_outcome"] == "pass" and
                       r["unresolved_invocation"] is None and r["trace_issue"] is None for r in rows)
                assert all(r["oracle"]["outcome"] == "pass" for r in novel)
            assert all(r["observed_challenge"] == r["challenge"] for r in rows if r["track"] == "recovery")
            assert previous is None or rows == previous
            previous = rows
            print(attempt, f"qualified={cases_expected} local=16 revisions=8 "
                  f"synthetic_sends_total={sends_expected} paid_sends=0", flush=True)


if __name__ == "__main__":
    rehearse(Path(sys.argv[1]).resolve(strict=True),json.loads(Path(sys.argv[2]).read_text()),
             interrupt="--interrupt" in sys.argv[3:])
