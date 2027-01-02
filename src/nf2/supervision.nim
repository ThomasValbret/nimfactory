## Linux. Each command has a private subreaper outside the sandbox. Never wait
## for another invocation's children, even in concurrent calls.
import std/[os, posix, monotimes, times, strutils, json, tempfiles]
import ./outcomes

proc prctl(option: cint): cint {.importc, varargs, header:"<sys/prctl.h>".}
proc closeRange(first, last: cuint; flags: cint): cint {.importc:"close_range",header:"<unistd.h>".}
var
  Subreaper {.importc:"PR_SET_CHILD_SUBREAPER",header:"<sys/prctl.h>".}: cint
  ParentDeath {.importc:"PR_SET_PDEATHSIG",header:"<sys/prctl.h>".}: cint
  CloseExec {.importc:"CLOSE_RANGE_CLOEXEC",header:"<linux/close_range.h>".}: cint
  FileLimit {.importc:"RLIMIT_FSIZE",header:"<sys/resource.h>".}: cint
  SpaceLimit {.importc:"RLIMIT_AS",header:"<sys/resource.h>".}: cint

type
  Stage = enum ready, parentGuard, childReaper, spawn, processGroup, directory, limits,
    redirection, descriptors, execute, waiting
  Failure = object
    stage: Stage
    error: cint
  Report = object
    status: cint
    waited, expired, forced, cleaned, late: bool
    failure: Failure

proc writeRecord(fd: cint; data: pointer; size: int) =
  var n: int
  while true:
    n = posix.write(fd,data,size)
    if n >= 0 or errno != EINTR: break
  if n != size: exitnow(1)

proc protect(parent: Pid): bool =
  prctl(ParentDeath,SIGKILL,0,0,0) == 0 and getppid() == parent

proc limit(resource: cint; bound: int): bool =
  var value: RLimit
  if getrlimit(resource,value) != 0: return false
  # Do not raise a pre-existing, stricter ceiling.
  let cap = min(cast[uint](value.rlim_cur),uint(bound)).int
  value.rlim_cur = cap
  value.rlim_max = cap
  setrlimit(resource,value) == 0

proc launch(args, env: cstringArray; cwd: cstring; files: array[5,cint];
            parent: Pid; sandboxed: bool) {.noreturn.} =
  template check(ok: bool; step: Stage) =
    if not ok:
      var failure = Failure(stage:step,error:errno)
      writeRecord(files[3],addr failure,sizeof(failure))
      exitnow(1)
  check(protect(parent),parentGuard)
  check(setpgid(0,0) == 0,processGroup)
  check(chdir(cwd) == 0,directory)
  check(limit(FileLimit,33554432) and limit(SpaceLimit,4294967296.int) and
        limit(RLIMIT_NOFILE,256),limits)
  check(closeRange(3,high(cuint),CloseExec) == 0,descriptors)
  for i in 0..2:
    check(dup2(files[i],cint(i)) >= 0,redirection)
  if sandboxed:
    check(fcntl(files[4],F_SETFD,0) == 0,descriptors)
  discard execve(args[0],args,env)
  check(false,execute)

proc collect(pid: Pid; status: var cint): Pid =
  while true:
    result = waitpid(pid,status,WNOHANG)
    if result >= 0 or errno != EINTR: break

proc sweep(): bool =
  # --new-session can detach the inner group. --die-with-parent kills
  # namespace init. Reap any adopted processes, including direct tool children.
  let endTime = getMonoTime() + initDuration(seconds=2)
  var status: cint
  while getMonoTime() < endTime:
    let pid = collect(-1,status)
    if pid < 0: return errno == ECHILD
    if pid == 0:
      # No concurrent waiter in this subreaper. A child PID cannot be reused
      # between this read and kill before we reap it.
      for id in readFile("/proc/thread-self/children").splitWhitespace:
        let child = parseInt(id)
        if child > 0: discard kill(Pid(child),SIGKILL)
      discard usleep(3000)

proc supervise(args, env: cstringArray; cwd: cstring; files: array[5,cint];
               parent: Pid; sandboxed: bool; deadline: MonoTime): Report =
  template failed(step: Stage) =
    result.failure = Failure(stage:step,error:errno)
    return
  if not protect(parent): failed(parentGuard)
  if prctl(Subreaper,1,0,0,0) != 0: failed(childReaper)
  let self = getpid()
  let pid = fork()
  if pid < 0: failed(spawn)
  if pid == 0: launch(args,env,cwd,files,self,sandboxed)
  var cutoff = deadline
  while true:
    let observed = collect(pid,result.status)
    if observed == pid:
      result.waited = true
      # Polling cannot date a completion first seen after the deadline.
      # Do not claim an expiry we did not trigger, or a timely exit.
      result.late = not result.expired and getMonoTime() > deadline
      break
    if observed < 0:
      result.failure = Failure(stage:waiting,error:errno)
      break
    let now = getMonoTime()
    if now >= cutoff:
      if result.forced:
        result.failure = Failure(stage:waiting,error:ETIMEDOUT)
        break
      let sig = if result.expired: SIGKILL else: SIGTERM
      result.forced = result.expired
      result.expired = true # latch the decision before signalling
      if kill(-pid,sig) < 0: discard kill(pid,sig)
      cutoff = now + initDuration(seconds=2)
    discard usleep(4000)
  try: result.cleaned = sweep()
  except CatchableError: result.cleaned = false

proc interpret(o: var Observation; report: Report; temp: string) =
  if report.waited: o.rawStatus = some(int(report.status))
  o.timedOut = report.expired
  o.forced = report.forced
  o.cleaned = report.cleaned
  var failure = report.failure
  let start = readFile(temp/"launch")
  if start.len == sizeof(failure): copyMem(addr failure,unsafeAddr start[0],sizeof(failure))
  elif start.len != 0: raise newException(IOError,"Rapport de lancement incomplet")
  if failure.stage != ready:
    o.cause = infrastructure
    o.detail = $failure.stage & " errno=" & $failure.error
  elif WIFSIGNALED(report.status):
    if o.layer == direct:
      o.cause = signalled
      o.signal = some(int(WTERMSIG(report.status)))
    else:
      o.cause = infrastructure
      o.detail = "Bubblewrap interrompu"
  elif WIFEXITED(report.status):
    let code = int(WEXITSTATUS(report.status))
    if o.layer == direct:
      o.code = some(code)
      o.cause = regular
    else:
      var started = false
      for line in lines(temp/"status"):
        let item = parseJson(line)
        if item.hasKey("child-pid"): started = item["child-pid"].getInt > 0
        if item.hasKey("exit-code"):
          if not started or o.sandboxStatus.isSome: raise newException(IOError,"Statut Bubblewrap ambigu")
          o.sandboxStatus = some(item["exit-code"].getInt(-1))
      if o.sandboxStatus != some(code):
        o.cause = infrastructure
        o.detail = "Bubblewrap : configuration ou exec non confirmé"
      elif code >= 128:
        o.detail = "Statut de shell ambigu (sortie ou signal)"
      else:
        o.code = some(code)
        o.cause = regular
  if report.late:
    o.detail = "Fin observée hors délai sans décision d'expiration"
    o.cause = indeterminate
  if not o.cleaned:
    o.detail.add " Nettoyage non confirmé"
    if o.cause != infrastructure: o.cause = indeterminate
  if o.timedOut: o.cause = expired

proc capture(path: string; size: var Option[int]): string =
  let n = getFileSize(path).int
  var f = open(path,fmRead)
  defer: f.close()
  result.setLen(min(n,MaxCapture))
  if result.len > 0 and f.readBuffer(addr result[0],result.len) != result.len:
    raise newException(IOError,"Lecture incomplète")
  size = some(n)

proc observe*(argv: seq[string]; work, input: string; env: seq[string]; seconds: int;
              sandboxed = false): Observation =
  let started = getMonoTime()
  result.layer = if sandboxed: bubblewrap else: direct
  result.deadlineMs = int64(seconds)*1000
  defer: result.durationMs = (getMonoTime()-started).inMilliseconds
  try:
    if argv.len == 0 or seconds <= 0: raise newException(IOError,"Commande ou délai absent")
    let temp = createTempDir("nf2-io-", "")
    defer: removeDir(temp)
    writeFile(temp/"in",input)
    var files = [-1.cint,-1,-1,-1,-1]
    defer:
      for fd in files:
        if fd >= 0: discard posix.close(fd)
    for i,name in ["in","out","err","launch","status"]:
      let mode = if i == 0: O_RDONLY else: O_CREAT or O_WRONLY
      files[i] = posix.open((temp/name).cstring,mode or O_CLOEXEC,Mode(0o600))
      if files[i] < 3: raise newException(IOError,"Descripteur de collecte indisponible")
    let cmd = if sandboxed:
      @[argv[0],"--json-status-fd",$files[4]] & argv[1..^1]
    else: argv
    let args = allocCStringArray(cmd)
    let vars = allocCStringArray(env)
    defer:
      deallocCStringArray(args)
      deallocCStringArray(vars)
    let parent = getpid()
    let helper = fork()
    if helper < 0: raiseOSError(osLastError())
    if helper == 0:
      try:
        # The report is opened only after the monitored process is gone.
        var report = supervise(args,vars,work.cstring,files,parent,sandboxed,
                               started + initDuration(seconds=seconds))
        let fd = posix.open((temp/"report").cstring,O_CREAT or O_WRONLY,Mode(0o600))
        writeRecord(fd,addr report,sizeof(report))
        exitnow(0)
      except CatchableError: exitnow(1)
    var status: cint
    # Outer guard on the private monitor itself. A missing report never
    # establishes an application timeout, even if this guard had to fire.
    let guard = started + initDuration(seconds=seconds+8)
    while true:
      let done = collect(helper,status)
      if done == helper: break
      if done < 0: raiseOSError(osLastError())
      if getMonoTime() >= guard:
        discard kill(helper,SIGKILL)
        while waitpid(helper,status,0) < 0 and errno == EINTR: discard
        raise newException(IOError,"Superviseur hors délai, résultat inconnu")
      discard usleep(4000)
    if status != 0: raise newException(IOError,"Superviseur interrompu")
    let bytes = readFile(temp/"report")
    var report: Report
    if bytes.len != sizeof(report): raise newException(IOError,"Rapport incomplet")
    copyMem(addr report,unsafeAddr bytes[0],sizeof(report))
    result.interpret(report,temp)
    result.output = capture(temp/"out",result.stdoutBytes)
    result.errors = capture(temp/"err",result.stderrBytes)
  except CatchableError as err:
    result.cause = if result.timedOut: expired else: infrastructure
    result.detail = err.msg
