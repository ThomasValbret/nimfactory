## Process-wide, non-expiring controller exclusion for the campaign ledger.
## The lock descriptor stays open until close; it is never inherited by exec.
import std/[os, strutils]
import nimfactory/contracts/errors

when defined(posix):
  import std/posix
  var
    LockExclusive {.importc: "LOCK_EX", header: "<sys/file.h>".}: cint
    LockNonblocking {.importc: "LOCK_NB", header: "<sys/file.h>".}: cint
    LockUnlock {.importc: "LOCK_UN", header: "<sys/file.h>".}: cint
    OpenNoFollow {.importc: "O_NOFOLLOW", header: "<fcntl.h>".}: cint
  proc fileLock(fd, operation: cint): cint {.importc: "flock", header: "<sys/file.h>".}

type CampaignLock* = ref object
  root*: string
  descriptor: cint
  held: bool

proc closeCampaignLock*(lock: CampaignLock) =
  if lock.isNil or not lock.held: return
  when defined(posix):
    discard fileLock(lock.descriptor, LockUnlock)
    discard posix.close(lock.descriptor)
  lock.held = false
  lock.descriptor = -1

proc acquireCampaignLock*(root: string): CampaignLock =
  if root.len == 0 or root != root.strip or '\0' in root:
    raise newFactoryError(fecValidationFailed, "invalid campaign root", phase = "campaign")
  when not defined(posix):
    raise newFactoryError(fecUnsupportedCapability,
      "campaign process exclusion requires POSIX flock", phase = "campaign")
  else:
    let absolute = absolutePath(normalizedPath(root))
    createDir(absolute)
    # Resolve symlink parents before choosing both the lock and the journal.
    let physical = expandFilename(absolute)
    let path = physical / "campaign.lock"
    let fd = posix.open(path.cstring, O_CREAT or O_RDWR or OpenNoFollow, Mode(0o600))
    if fd < 0:
      raise newFactoryError(fecLeaseConflict, "cannot open campaign controller lock",
        phase = "campaign", refs = @[physical])
    var acquired = false
    try:
      var info: Stat
      if fstat(fd, info) != 0 or not S_ISREG(info.st_mode) or info.st_nlink != 1:
        raise newFactoryError(fecLeaseConflict, "campaign controller lock must be a regular file with one link",
          phase = "campaign", refs = @[physical])
      if fcntl(fd, F_SETFD, FD_CLOEXEC) < 0:
        raise newFactoryError(fecUnsupportedCapability, "cannot protect campaign lock across exec",
          phase = "campaign", refs = @[physical])
      if fileLock(fd, LockExclusive or LockNonblocking) != 0:
        raise newFactoryError(fecLeaseConflict, "campaign already owned by another controller",
          phase = "campaign", refs = @[physical])
      acquired = true
      result = CampaignLock(root: physical, descriptor: fd, held: true)
    finally:
      if not acquired: discard posix.close(fd)
