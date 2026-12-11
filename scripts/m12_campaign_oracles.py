"""Independent held-out behavioral checks. Never put this module in candidate."""
import json
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

def sandbox_prefix(tree, scratch):
    # Minimal read-only runtime, no home, secrets or network. Probe before spend.
    args = ["bwrap", "--unshare-all", "--die-with-parent", "--new-session",
            "--clearenv", "--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp",
            "--ro-bind", str(tree), "/candidate", "--bind", str(scratch), "/scratch",
            "--chdir", "/candidate", "--setenv", "HOME", "/tmp",
            "--setenv", "PATH", "/usr/bin:/bin", "--setenv", "PYTHONDONTWRITEBYTECODE", "1",
            "--setenv", "GOTOOLCHAIN", "local", "--setenv", "GOPROXY", "off",
            "--setenv", "GOSUMDB", "off", "--setenv", "CGO_ENABLED", "0",
            "--setenv", "GO111MODULE", "off", "--setenv", "GOCACHE", "/scratch/gocache"]
    for p in ("/usr", "/bin", "/lib", "/lib64", "/etc/ld.so.cache"):
        if Path(p).exists(): args += ["--ro-bind", p, p]
    # Compiler installations outside /usr (CI/local toolchain cache).
    for name in ("nim", "go"):
        found = shutil.which(name)
        if found:
            compiler = Path(found).resolve()
            root = compiler.parent.parent
            if not str(root).startswith("/usr") and not str(root).startswith("/bin"):
                args += ["--ro-bind", str(root), str(root)]
    return args

def oracle(kind, tree):
    tree = Path(tree).resolve()
    results = []
    with tempfile.TemporaryDirectory(prefix="nf-oracle-") as tmp:
        scratch = Path(tmp)
        prefix = sandbox_prefix(tree, scratch)
        def run(argv, expected, rc=0, stdin="", as_json=False):
            p = subprocess.run(prefix + argv, input=stdin, text=True, capture_output=True, timeout=120)
            actual = p.stdout
            match = actual == expected
            if as_json:
                try:
                    def unique(pairs):
                        d = {}
                        for k,v in pairs:
                            if k in d: raise ValueError("duplicate key")
                            d[k]=v
                        return d
                    got = json.loads(actual, object_pairs_hook=unique)
                    match = type(got) is dict and all(type(v) is int for v in got.values()) and got == expected
                except (ValueError, TypeError): match=False
            results.append({"argv":argv,"input":stdin,"expected":expected,"actual":actual,
                            "exit":p.returncode,"expected_exit":rc,"stderr":p.stderr,
                            "ok":p.returncode == rc and match})
        py = ["/usr/bin/python3"]
        if kind == "greet":
            for name in ("Élodie", "Zed 42", "東京"):
                run(py+["greet.py",name], "Bonjour, "+name+"!\n")
            run(py+["greet.py"], "", 2)
            run(py+["greet.py","a","b"], "", 2)
        elif kind == "stdin":
            for data,n in [("alpha\tbêta\n  gamma",3),("",0),(" one  two\nthree\tfour ",4)]:
                run(py+["count.py"], str(n)+"\n", stdin=data)
        elif kind == "csv":
            for i,(data,out) in enumerate([("name,amount\nx,17\ny,-9\nz,0\n",{"rows":3,"total":8}),
                                          ("name,amount\né,41\n",{"rows":1,"total":41}),
                                          ("name,amount\n",{"rows":0,"total":0})]):
                file = scratch/("input"+str(i)+".csv"); file.write_text(data,encoding="utf-8")
                run(py+["tally.py","/scratch/"+file.name],out,as_json=True)
                if file.read_text(encoding="utf-8") != data: results[-1]["ok"]=False
            (scratch/"bad.csv").write_text("name,amount\nx,bad\n")
            run(py+["tally.py","/scratch/bad.csv"],"",2)
            run(py+["tally.py","/scratch/missing.csv"],"",2)
        elif kind == "package":
            for a,out in [(["9","-3","4"],"10\n"),(["-12"],"-12\n")]:
                run(py+["-m","statsapp"]+a,out)
            run(py+["-m","statsapp"],"",2)
            run(py+["-m","statsapp","oops"],"",2)
            run(py+["-c","from statsapp.core import sum_values; print(sum_values([8,-2,7]))"],"13\n")
        elif kind == "modify":
            for a,out in [(["add","17","-8"],"9\n"),(["mul","-7","6"],"-42\n")]:
                run(py+["calc.py"]+a,out)
            run(py+["calc.py","bad","1","2"],"",2)
            run(py+["calc.py","mul","a","2"],"",2)
            run(py+["-c","from calc import add,mul; print(add(6,5),mul(6,5))"],"11 30\n")
            results.append({"ok": sorted(p.name for p in tree.iterdir() if p.name!=".git") == ["calc.py"],
                            "check":"only calc.py"})
        elif kind in ("nim","go"):
            compiler = str(Path(shutil.which(kind)).resolve())
            cmd = ([compiler,"c","--hints:off","--nimcache:/scratch/nimcache","-o:/scratch/app","sum.nim"]
                   if kind=="nim" else [compiler,"build","-o","/scratch/app","main.go"])
            p = subprocess.run(prefix+cmd,text=True,capture_output=True,timeout=120)
            results.append({"ok":p.returncode==0,"check":"independent compile","stderr":p.stderr})
            if p.returncode==0:
                run(["/scratch/app","15","-9"],"6\n")
                run(["/scratch/app","-20","-7"],"-27\n")
                run(["/scratch/app"],"",2)
                run(["/scratch/app","bad","2"],"",2)
        else:
            raise ValueError("unknown oracle")
    return {"ok": bool(results) and all(x["ok"] for x in results), "checks":results}

SEED_CALC = """import sys
def add(a,b): return a+b
def main():
    if len(sys.argv)!=4 or sys.argv[1]!='add': return 2
    try: print(add(int(sys.argv[2]),int(sys.argv[3])))
    except ValueError: return 2
    return 0
if __name__=='__main__': sys.exit(main())
"""
