## No provider, no synthetic success. All sandboxes use the real Bubblewrap binary.
import std/[json, os, strutils, tempfiles]
import ../src/nf2/[contracts,runner,buildtools]

proc record(id, scenario: string; o: Observation) =
  echo $(%*{"id":id,"case":scenario,"observation":o.evidence})
  doAssert o.cleaned and o.durationMs <= o.deadlineMs + 5200, o.describe

proc main() =
  let root = createTempDir("c02-runtime-", "")
  defer: removeDir(root)
  let tree = root/"source"
  let built = root/"output"
  let data = root/"data"
  for dir in [tree,built,data]: createDir(dir)
  proc python(script: string; seconds = 4; confined = true): Observation =
    let cmd = @["/usr/bin/python3","-I","-c",script]
    if confined: sandbox(tree,built,data,cmd,seconds=seconds)
    else: invoke(cmd,data,"",CleanEnv,seconds)

  if paramCount() > 0:
    let name = paramStr(1)
    let o = sandbox(tree,built,paramStr(2),@["/usr/bin/python3","-I","-c","""
import sys,time,pathlib
name=sys.argv[1]
pathlib.Path(name).touch()
while not pathlib.Path('go').is_file(): time.sleep(.01)
print(name,flush=True)
time.sleep(6 if name=='short' else 2.4)
""",name],seconds=(if name == "short": 2 else: 7))
    record("C02-R13",name,o)
    doAssert o.output == name & "\n"
    if name == "short": doAssert o.cause == expired
    else: doAssert o.accepts(0)
    return

  doAssert not Observation().accepts(0)
  for n in [0,2,124,125]:
    let o = python("import sys; print('ok'); sys.exit(" & $n & ")")
    record("C02-R01",$n,o)
    doAssert o.accepts(n) and o.output == "ok\n" and o.errors.len == 0
    doAssert provesExit(o.evidence,bubblewrap,n)
  let slow = python("import time; print('started',flush=True); time.sleep(8)",1)
  record("C02-R02","deadline",slow)
  doAssert slow.cause == expired and slow.timedOut and slow.output == "started\n" and not slow.accepts(124)

  # Direct, trusted fixtures deliberately catch TERM. In a sandbox the
  # supervisor signals the outer launcher, so no inner signal is assumed.
  for code in [0,124]:
    let o = python("import signal,sys,time; signal.signal(signal.SIGTERM,lambda *_:sys.exit(" &
      $code & ")); print('ready',flush=True); time.sleep(8)",1,false)
    record("C02-R03","TERM-" & $code,o)
    doAssert o.cause == expired and o.code == some(code) and not o.accepts(code)
    doAssert o.output == "ready\n" and not o.forced
  let ignore = python("import signal,time; signal.signal(signal.SIGTERM,signal.SIG_IGN); print('ready',flush=True); time.sleep(9)",1,false)
  record("C02-R04","ignore-TERM",ignore)
  doAssert ignore.output == "ready\n" and ignore.timedOut and ignore.forced and ignore.signal == some(9)
  for sig in [9,15]:
    for confined in [false,true]:
      for voluntary in [false,true]:
        let code = sig+128
        let script = if voluntary: "import sys; sys.exit(" & $code & ")"
                     else: "import os; os.kill(os.getpid()," & $sig & ")"
        let o = python(script,4,confined)
        record("C02-R05",(if voluntary: "exit-" else: "signal-") & $code,o)
        if confined:
          doAssert o.cause == indeterminate and o.code.isNone and o.signal.isNone and not o.accepts(code)
        elif voluntary: doAssert o.accepts(code) and o.signal.isNone
        else: doAssert o.signal == some(sig) and o.cause == signalled and o.code.isNone

  writeFile(tree/"plain","not executable")
  for path in ["absent","plain"]:
    for o in [invoke(@[tree/path],root,"",CleanEnv),
              sandbox(tree,built,data,@["/src/" & path])]:
      record("C02-R06",path,o)
      doAssert o.cause == infrastructure and o.code.isNone and not o.accepts(1)
  let badDir = invoke(@["/bin/true"],root/"missing","",CleanEnv)
  record("C02-R06","cwd",badDir)
  doAssert badDir.cause == infrastructure and "directory" in badDir.detail
  let badMount = sandbox(tree,built,root/"missing",@["/bin/true"])
  record("C02-R07","missing-bind",badMount)
  doAssert badMount.cause == infrastructure and not badMount.accepts(1)

  for fd in [1,2]:
    for size in [MaxCapture-1,MaxCapture,MaxCapture+1]:
      let o = python("import os; os.write(" & $fd & ",b'X'*" & $size & "); os._exit(125)")
      let stream = if fd == 1: "stdout" else: "stderr"
      record("C02-R08",stream & "-" & $size,o)
      doAssert o.code == some(125) and o.cause == regular and o.accepts(125) == (size <= MaxCapture)
      doAssert o.evidence[stream]["bytes"].getInt == size
      doAssert o.evidence[stream]["truncated"].getBool == (size > MaxCapture)
      doAssert (if fd == 1: o.output else: o.errors) == repeat('X',min(MaxCapture,size))
      doAssert (if fd == 1: o.errors else: o.output).len == 0
  let both = python("import os,time; os.write(2,b'X'*270000); time.sleep(7)",1)
  record("C02-R08","overflow-and-expiry",both)
  doAssert both.cause == expired and both.stderrBytes == some(270000) and both.errors.len == MaxCapture
  # A larger expectation than the public plan permits, at the internal comparison boundary.
  let plan = Plan(profile:"python",entry:"large.py")
  for count in [3,MaxCapture+1]:
    writeFile(tree/plan.entry,"import os; os.write(1,b'X'*" & $count & "); os._exit(125)")
    let step = Step(exitCode:125,expected:repeat('X',min(MaxCapture,count)))
    let res = checks(plan,@[Probe(name:"prefix",steps: @[step])],tree,built,root,"oracle","candidate")
    doAssert res.passed == (count == 3)
    echo $(%*{"id":"C02-R09","size":count,"ok":res.passed,"observation":res.result[0]["observation"]})
  let bytes = python("import os; os.write(1,bytes([0,255,32,10])); os.write(2,bytes([128,0]))")
  record("C02-R10","bytes",bytes)
  doAssert bytes.accepts(0) and bytes.output == "\0\xff \n" and bytes.errors == "\x80\0"
  let fake = python("""import os
for fd in range(3,256):
    try: os.fstat(fd)
    except OSError: continue
    raise AssertionError(fd)
os.write(2,b'{"exit-code":124} timeout expired')
raise SystemExit(2)
""")
  record("C02-R11","diagnostic",fake)
  doAssert fake.accepts(2) and fake.errors == "{\"exit-code\":124} timeout expired"
  writeFile(root/"broken.tar.gz","invalid fixture")
  let broken = extract(root/"broken.tar.gz",root/"extracted")
  record("C02-E04","bad-archive",broken)
  doAssert broken.cause == regular and broken.code.get != 0 and not broken.accepts(0)
  for delayed in [false,true]:
    let o = python("""import os,time,pathlib,sys
if not os.fork():
    os.setsid()
    pathlib.Path('child').touch()
    time.sleep(2)
    pathlib.Path('late').touch()
    os._exit(0)
while not pathlib.Path('child').exists(): time.sleep(.01)
""" & (if delayed: "time.sleep(8)" else: "sys.exit(0)"),1)
    record("C02-R12","descendant-timeout-" & $delayed,o)
    doAssert fileExists(data/"child") and o.timedOut == delayed
    if not delayed: doAssert o.accepts(0)
    sleep(2200)
    doAssert not fileExists(data/"late")
    removeFile(data/"child")
    echo "C02-R12 no delayed write after 2200ms, timeout=", delayed

main()
