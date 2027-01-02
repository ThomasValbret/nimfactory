import std/[os, strutils, posix, algorithm, json]
import ./[contracts,store,drafts,supervision]

proc invoke*(argv: seq[string]; work, input: string; env: seq[string]; seconds = 30): Observation =
  observe(argv,work,input,env,seconds)

const CleanEnv* = @["PATH=/opt/nim-2.4.2/bin:/usr/bin:/bin","HOME=/tmp","LANG=C.UTF-8","TZ=UTC"]
proc sandbox*(tree, output, data: string; args: seq[string]; stdin = ""; seconds = 30): Observation =
  # Negative integration fixture. It can only prevent execution.
  const launcher = when defined(c02MissingBwrap): "/dev/null/bwrap" else: "/usr/bin/bwrap"
  var cmd = @[launcher,"--unshare-all","--die-with-parent","--new-session",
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
  observe(cmd,tree,stdin,CleanEnv,seconds,sandboxed=true)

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
