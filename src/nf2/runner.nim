import std/[os, strutils, tempfiles, posix, algorithm, json]
import ./[contracts,store,drafts]

proc invoke*(argv: seq[string]; work, input: string; env: seq[string]; seconds = 30): Observation =
  let temp = createTempDir("nf2-io-", "")
  defer: removeDir(temp)
  writeFile(temp/"in",input)
  var cmd = @["/usr/bin/timeout","--kill-after=2s",$seconds & "s",
    "/usr/bin/prlimit","--fsize=33554432","--as=4294967296","--nofile=256","--"] & argv
  let cargs = allocCStringArray(cmd)
  let cenv = allocCStringArray(env)
  defer:
    deallocCStringArray(cargs)
    deallocCStringArray(cenv)
  let fdIn = posix.open((temp/"in").cstring,O_RDONLY)
  let fdOut = posix.open((temp/"out").cstring,O_CREAT or O_WRONLY,Mode(0o600))
  let fdErr = posix.open((temp/"err").cstring,O_CREAT or O_WRONLY,Mode(0o600))
  defer:
    for fd in [fdIn,fdOut,fdErr]:
      if fd >= 0: discard posix.close(fd)
  require(fdIn >= 0 and fdOut >= 0 and fdErr >= 0, "E/S temporaire inaccessible")
  let pid = fork()
  require(pid >= 0, "Création du processus impossible")
  if pid == 0:
    if chdir(work.cstring) != 0 or dup2(fdIn,0) < 0 or dup2(fdOut,1) < 0 or dup2(fdErr,2) < 0: quit(126)
    for fd in [fdIn,fdOut,fdErr]: discard posix.close(fd)
    discard execve(cargs[0],cargs,cenv)
    quit(127)
  var status: cint
  while waitpid(pid,status,0) < 0:
    require(osLastError().int == EINTR.int,"Attente du processus impossible")
  result.code = if WIFEXITED(status): WEXITSTATUS(status).int else: 128 + WTERMSIG(status).int
  const maxOut = 256 * 1024
  for f in ["out","err"]:
    var file = open(temp/f)
    let flags = getFileSize(temp/f) > maxOut
    var content = newString(maxOut)
    content.setLen(file.readBuffer(addr content[0],maxOut))
    file.close()
    if flags: result.code = 125
    if f == "out": result.output = content
    else: result.errors = content

const CleanEnv* = @["PATH=/opt/nim-2.4.2/bin:/usr/bin:/bin","HOME=/tmp","LANG=C.UTF-8","TZ=UTC"]
proc sandbox*(tree, output, data: string; args: seq[string]; stdin = ""; seconds = 30): Observation =
  require(fileExists("/usr/bin/bwrap"),"Bubblewrap indisponible")
  var cmd = @["/usr/bin/bwrap","--unshare-all","--die-with-parent","--new-session",
    "--cap-drop","ALL","--proc","/proc","--dev","/dev","--tmpfs","/tmp"]
  let nimExe = findExe("nim")
  if nimExe.len > 0:
    let install = expandFilename(nimExe).parentDir().parentDir()
    if install.startsWith("/opt/") and dirExists(install): cmd.add @["--ro-bind",install,install]
  for d in ["/usr","/lib","/lib64","/bin","/etc/alternatives","/etc/nim","/etc/fonts"]:
    if dirExists(d): cmd.add @["--ro-bind",d,d]
  cmd.add @["--ro-bind",tree,"/src","--bind",output,"/out","--bind",data,"/data",
    "--chdir","/data","--setenv","NF_DATA_DIR","/data","--setenv","XDG_DATA_HOME","/data","--setenv","GSK_RENDERER","cairo",
    "--setenv","GTK_A11Y","none","--setenv","GDK_BACKEND","x11",
    "--setenv","GOPATH","/tmp/go","--setenv","GOCACHE","/tmp/go-cache",
    "--setenv","GOPROXY","off","--setenv","CGO_ENABLED","0","--setenv","GOTOOLCHAIN","local","--"] & args
  invoke(cmd,tree,stdin,CleanEnv,seconds)

proc snapshot*(root: string; prefix = ""; maxBytes = MaxSource; external = false): seq[FileData] =
  require(root.dirExists and not symlinkExists(root),"Répertoire source inaccessible")
  var count = 0
  var bytes = 0
  for p in walkDirRec(root, yieldFilter = {pcFile,pcLinkToDir,pcLinkToFile}):
    let rel = p.relativePath(root)
    if rel.split('/')[0] in [".git","bin","build","nimcache",".nf2","node_modules"]: continue
    require(not symlinkExists(p) and pathValid(rel),"Chemin non portable : " & rel)
    if external: externalPath(p)
    var info: Stat
    require(lstat(p.cstring,info) == 0 and S_ISREG(info.st_mode),"Type de fichier non admis : " & rel)
    bytes += getFileSize(p).int
    inc count
    require(bytes <= maxBytes and count <= 96,"Instantané trop grand")
    result.add FileData(path:prefix & rel,content:readFile(p))
  result.sort(proc(a,b: FileData): int = cmp(a.path,b.path))

proc putFiles*(root: string; files: openArray[FileData]) =
  for f in files:
    require(pathValid(f.path),"Chemin hors projet")
    let dest = root/f.path
    createDir(dest.parentDir)
    writeFile(dest,f.content)

proc manifest*(root: string): JsonNode =
  var paths: seq[string]
  for p in walkDirRec(root, yieldFilter={pcFile,pcLinkToDir,pcLinkToFile}):
    require(not symlinkExists(p),"Lien interdit dans le paquet")
    paths.add p.relativePath(root)
  paths.sort()
  result = newJArray()
  for p in paths:
    let path = root/p
    result.add %*{"path":p,"sha256":digest(readFile(path)),"size":getFileSize(path),
      "executable":fpUserExec in getFilePermissions(path)}
