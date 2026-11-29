## NimFactory CLI entrypoint (F16 / F-08).
import std/os
import nimfactory/cli

when defined(posix):
  import std/posix
  proc posixExit(status: cint) {.importc: "_exit", header: "<unistd.h>", noReturn.}
  proc handleSigInt(sig: cint) {.noconv.} =
    ## Nim 2.4 clamps quit(>127) to 127; POSIX _exit(130) preserves exact 128+SIGINT=130.
    posixExit(130)

when isMainModule:
  when defined(posix):
    var sa: Sigaction
    sa.sa_handler = handleSigInt
    discard sigemptyset(sa.sa_mask)
    sa.sa_flags = 0
    discard sigaction(SIGINT, sa, nil)
  quit(runCli(commandLineParams()))
