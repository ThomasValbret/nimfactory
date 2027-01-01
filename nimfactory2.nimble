version = "0.1.0"
author = "NimFactory"
description = "Builder logiciel local et Studio Linux"
license = "Apache-2.0"
srcDir = "src"
binDir = "build"
bin = @["nf", "nfstudio"]
requires "nim >= 2.4.0"
switch("define", "ssl")

task test, "Qualification hors ligne":
  exec "bash tests/test.sh"
