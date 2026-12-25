## Unit and adversarial tests for LocalCheckRunner (ckCommand, ckStructural, ckOracle).

import std/[os, json, strutils, tempfiles, atomics]
import nimfactory/contracts/[ids, errors, checks, ports]
import nimfactory/artifacts/store
import nimfactory/adapters/checks
import nimfactory/project/tree_id

template expectFactoryErr(expectedCode: FactoryErrorCode; body: untyped) =
  var raised = false
  try:
    body
  except FactoryError as e:
    raised = true
    doAssert e.code == expectedCode,
      "expected " & $expectedCode & " got " & $e.code & ": " & e.msg
  doAssert raised, "expected FactoryError(" & $expectedCode & ")"

proc main() =
  let tmp = createTempDir("nf-chk-runner-", "")
  defer:
    try: removeDir(tmp)
    except CatchableError: discard

  let artDir = tmp / "artifacts"
  let artStore = newDirectoryArtifactStore(artDir)
  let runner = newCheckRunner(artStore, defaultTimeoutMs = 5_000)

  let treeDir = tmp / "candidate_tree"
  createDir(treeDir / "src")
  writeFile(treeDir / "hello.txt", "hello world\n")
  let tid = treeIdForDir(treeDir)
  doAssert ($tid).startsWith("tree-sha256-") and ($tid).len == len("tree-sha256-") + 64

  block ckCommandPassAndSeparateStreams:
    let py = findExe("python3")
    doAssert py.len > 0
    let spec = CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId("cmd-streams"),
      kind: ckCommand,
      cmd: @[py, "-c", "import sys; print('hello-out'); print('hello-err', file=sys.stderr)"],
      expect: Expectation(
        hasExitCode: true,
        exitCode: 0,
        stdoutContains: @["hello-out"],
        stdoutAbsent: @["fatal"],
        stderrContains: @["hello-err"],
        stderrAbsent: @["panic"],
        expectedArtifacts: @["hello.txt"]
      ),
      mandatory: true,
      timeoutMs: 5_000
    )
    let res = runner.runCheck(spec, treeDir, tid)
    doAssert res.status == csExecuted, res.diagnostic
    doAssert res.outcome == coPass, res.diagnostic
    doAssert res.exitCode == 0
    doAssert ($res.observation).startsWith("art-sha256-")
    let obs = parseJson(artStore.read(res.observation))
    doAssert "hello-out" in obs["stdout"].getStr()
    doAssert "hello-err" in obs["stderr"].getStr()
    doAssert obs["tree_id"].getStr() == $tid

  block ckCommandLargeOutputNoDeadlock:
    let py = findExe("python3")
    let spec = CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId("cmd-large"),
      kind: ckCommand,
      cmd: @[py, "-c", "import sys; sys.stdout.write('A'*131072); sys.stderr.write('B'*131072)"],
      expect: Expectation(hasExitCode: true, exitCode: 0),
      mandatory: true,
      timeoutMs: 10_000
    )
    let res = runner.runCheck(spec, treeDir, tid)
    doAssert res.status == csExecuted
    doAssert res.outcome == coPass, res.diagnostic
    let obs = parseJson(artStore.read(res.observation))
    doAssert obs["stdout"].getStr().len == 131072
    doAssert obs["stderr"].getStr().len == 131072

  block ckCommandStrictExpectationAndTimeout:
    let py = findExe("python3")

    # Empty expectation fails closed
    let emptyExpect = CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId("cmd-empty-expect"),
      kind: ckCommand,
      cmd: @[py, "-c", "print('HTTP 200 OK')"],
      expect: Expectation(),
      mandatory: true,
      timeoutMs: 5_000
    )
    let rEmpty = runner.runCheck(emptyExpect, treeDir, tid)
    doAssert rEmpty.outcome == coFail
    doAssert "no concrete assertions" in rEmpty.diagnostic

    # Empty needle in stdoutContains fails closed
    let emptyNeedle = CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId("cmd-empty-needle"),
      kind: ckCommand,
      cmd: @[py, "-c", "print('HTTP 200 OK')"],
      expect: Expectation(stdoutContains: @[""]),
      mandatory: true,
      timeoutMs: 5_000
    )
    let rNeedle = runner.runCheck(emptyNeedle, treeDir, tid)
    doAssert rNeedle.outcome == coFail
    doAssert "empty needle" in rNeedle.diagnostic

    # Non-empty stdout without satisfied assertion fails
    let wrongOut = CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId("cmd-wrong-out"),
      kind: ckCommand,
      cmd: @[py, "-c", "print('HTTP 200 OK')"],
      expect: Expectation(stdoutContains: @["PERSISTED"]),
      mandatory: true,
      timeoutMs: 5_000
    )
    let rWrong = runner.runCheck(wrongOut, treeDir, tid)
    doAssert rWrong.status == csExecuted
    doAssert rWrong.outcome == coFail

    # Non-zero exit fails even when hasExitCode is false
    let nonZero = CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId("cmd-nonzero"),
      kind: ckCommand,
      cmd: @[py, "-c", "import sys; print('ok'); sys.exit(2)"],
      expect: Expectation(stdoutContains: @["ok"]),
      mandatory: true,
      timeoutMs: 5_000
    )
    let rNz = runner.runCheck(nonZero, treeDir, tid)
    doAssert rNz.outcome == coFail
    doAssert rNz.exitCode == 2

    # Timeout enforced
    let timeoutSpec = CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId("cmd-timeout"),
      kind: ckCommand,
      cmd: @[py, "-c", "import time; time.sleep(5)"],
      expect: Expectation(hasExitCode: true, exitCode: 0),
      mandatory: true,
      timeoutMs: 120
    )
    let rTo = runner.runCheck(timeoutSpec, treeDir, tid)
    doAssert rTo.status == csFailed
    doAssert rTo.outcome == coFail
    let obsTo = parseJson(artStore.read(rTo.observation))
    doAssert obsTo["timed_out"].getBool == true

    # Bug 1 regression: background child holding stdout/stderr while shell exits
    # before deadline MUST NOT crash with OSError: No such process
    when defined(posix):
      let bgTimeoutSpec = CheckSpec(
        schema: CheckSpecSchema,
        checkId: checkId("cmd-bg-timeout"),
        kind: ckCommand,
        cmd: @["/bin/sh", "-c", "sleep 5 &"],
        expect: Expectation(hasExitCode: true, exitCode: 0),
        mandatory: true,
        timeoutMs: 120
      )
      let rBg = runner.runCheck(bgTimeoutSpec, treeDir, tid)
      doAssert rBg.status == csFailed
      doAssert rBg.outcome == coFail
      let obsBg = parseJson(artStore.read(rBg.observation))
      doAssert obsBg["timed_out"].getBool == true

    # Bug 4 regression: whitespace-only needles MUST fail closed in all 4 stream fields
    for wsExpect in [
      Expectation(stdoutContains: @["   "]),
      Expectation(stdoutAbsent: @["\t"]),
      Expectation(stderrContains: @[" "]),
      Expectation(stderrAbsent: @["\n "])
    ]:
      let wsSpec = CheckSpec(
        schema: CheckSpecSchema,
        checkId: checkId("cmd-ws-needle"),
        kind: ckCommand,
        cmd: @[py, "-c", "print('HTTP 200 OK')"],
        expect: wsExpect,
        mandatory: true,
        timeoutMs: 5_000
      )
      let rWs = runner.runCheck(wsSpec, treeDir, tid)
      doAssert rWs.outcome == coFail
      doAssert "empty needle" in rWs.diagnostic

  block ckStructuralCommentAndDefines:
    # Python comment-only fails non_comment_code
    writeFile(treeDir / "stub.py", "# /loans/{id}/return\n# comment only\n")
    let pyStubSpec = CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId("struct-py-stub"),
      kind: ckStructural,
      structuralRule: "non_comment_code:stub.py",
      expect: Expectation(customRule: "non_comment_code:stub.py"),
      mandatory: true,
      timeoutMs: 5_000
    )
    doAssert runner.runCheck(pyStubSpec, treeDir, tid).outcome == coFail

    # Nim comment/string-only fails code_defines
    writeFile(treeDir / "src" / "tasks.nim",
      "# proc csvQuote*()\n#[ proc formatCsv*() ]#\nlet s = \"proc csvQuote*() proc formatCsv*()\"\n")
    let nimDefSpec = CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId("struct-nim-defs"),
      kind: ckStructural,
      structuralRule: "code_defines:src/tasks.nim::csvQuote,formatCsv",
      expect: Expectation(customRule: "code_defines:src/tasks.nim::csvQuote,formatCsv"),
      mandatory: true,
      timeoutMs: 5_000
    )
    doAssert runner.runCheck(nimDefSpec, treeDir, tid).outcome == coFail

    # Real Nim procs pass code_defines
    writeFile(treeDir / "src" / "tasks.nim",
      "proc csvQuote*(s: string): string = s\nproc formatCsv*(): string = \"id,title\"\n")
    doAssert runner.runCheck(nimDefSpec, treeDir, tid).outcome == coPass

    # Bug 3 regression: Nim raw string r"\" and quadruple-quote """" traps MUST fail code_defines
    writeFile(treeDir / "src" / "tasks.nim",
      "let a = r\"\\\" & \"\"\"\nproc csvQuote*(s: string): string = s\nproc formatCsv*(): string = \"id,title\"\n\"\"\"\necho a.len\n")
    doAssert runner.runCheck(nimDefSpec, treeDir, tid).outcome == coFail

    writeFile(treeDir / "src" / "tasks.nim",
      "let b = \"\"\"hello\"\"\"\" & \"\"\"\nproc csvQuote*(s: string): string = s\nproc formatCsv*(): string = \"id,title\"\n\"\"\"\necho b.len\n")
    doAssert runner.runCheck(nimDefSpec, treeDir, tid).outcome == coFail

    # Unknown structural rule fails closed
    let unknownRule = CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId("struct-unknown"),
      kind: ckStructural,
      structuralRule: "unknown_magic_rule:foo",
      expect: Expectation(customRule: "unknown_magic_rule:foo"),
      mandatory: true,
      timeoutMs: 5_000
    )
    let rUnk = runner.runCheck(unknownRule, treeDir, tid)
    doAssert rUnk.status == csFailed
    doAssert rUnk.outcome == coFail

    # Tree manifest structural check passes
    let manifestSpec = CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId("struct-manifest"),
      kind: ckStructural,
      structuralRule: "tree_manifest",
      expect: Expectation(customRule: "tree_manifest"),
      mandatory: true,
      timeoutMs: 5_000
    )
    doAssert runner.runCheck(manifestSpec, treeDir, tid).outcome == coPass

  block ckOracleOutOfTreeAndBoundaryEnforcement:
    let outsideDir = tmp / "outside_oracles"
    createDir(outsideDir)
    let outOracle = outsideDir / "verify_ext.py"
    writeFile(outOracle, """import os, sys
tree = os.environ.get('NF_CANDIDATE_TREE', '')
tid = os.environ.get('NF_TREE_ID', '')
assert os.path.isdir(tree)
assert tid.startswith('tree-sha256-')
print('ORACLE_VERIFIED:' + tid)
""")

    let okSpec = CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId("ora-ok"),
      kind: ckOracle,
      oracleRef: artifactRef(outOracle),
      expect: Expectation(hasExitCode: true, exitCode: 0, stdoutContains: @["ORACLE_VERIFIED:"]),
      mandatory: true,
      timeoutMs: 5_000
    )
    let rOk = runner.runCheck(okSpec, treeDir, tid)
    doAssert rOk.status == csExecuted, rOk.diagnostic
    doAssert rOk.outcome == coPass, rOk.diagnostic

    # In-tree oracle MUST raise fecOracleBoundaryViolation
    let insideOracle = treeDir / "in_tree_oracle.py"
    writeFile(insideOracle, "print('spoofed')\n")
    expectFactoryErr(fecOracleBoundaryViolation):
      discard runner.runCheck(CheckSpec(
        schema: CheckSpecSchema,
        checkId: checkId("ora-inside"),
        kind: ckOracle,
        oracleRef: artifactRef(insideOracle),
        expect: Expectation(hasExitCode: true, exitCode: 0),
        mandatory: true,
        timeoutMs: 5_000
      ), treeDir, tid)

    # Traversal `..` resolving inside treeDir MUST raise fecOracleBoundaryViolation
    let treeBaseName = extractFilename(treeDir)
    let travOracle = outsideDir / ".." / treeBaseName / "in_tree_oracle.py"
    expectFactoryErr(fecOracleBoundaryViolation):
      discard runner.runCheck(CheckSpec(
        schema: CheckSpecSchema,
        checkId: checkId("ora-traversal"),
        kind: ckOracle,
        oracleRef: artifactRef(travOracle),
        expect: Expectation(hasExitCode: true, exitCode: 0),
        mandatory: true,
        timeoutMs: 5_000
      ), treeDir, tid)

    # Symlink outside treeDir pointing inside treeDir MUST raise fecOracleBoundaryViolation
    when defined(posix):
      let outsideLinkToInside = outsideDir / "sneaky_link.py"
      createSymlink(insideOracle, outsideLinkToInside)
      expectFactoryErr(fecOracleBoundaryViolation):
        discard runner.runCheck(CheckSpec(
          schema: CheckSpecSchema,
          checkId: checkId("ora-sym-in"),
          kind: ckOracle,
          oracleRef: artifactRef(outsideLinkToInside),
          expect: Expectation(hasExitCode: true, exitCode: 0),
          mandatory: true,
          timeoutMs: 5_000
        ), treeDir, tid)

      # Symlink inside treeDir pointing outside treeDir MUST ALSO raise fecOracleBoundaryViolation
      let insideLinkToOutside = treeDir / "link_out.py"
      createSymlink(outOracle, insideLinkToOutside)
      expectFactoryErr(fecOracleBoundaryViolation):
        discard runner.runCheck(CheckSpec(
          schema: CheckSpecSchema,
          checkId: checkId("ora-sym-out"),
          kind: ckOracle,
          oracleRef: artifactRef(insideLinkToOutside),
          expect: Expectation(hasExitCode: true, exitCode: 0),
          mandatory: true,
          timeoutMs: 5_000
        ), treeDir, tid)

    # Out-of-tree oracle invoked via interpreter + target script passes with isolated workingDir
    let py = findExe("python3")
    doAssert py.len > 0
    let envExe = findExe("env")
    doAssert envExe.len > 0
    let artSpec = CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId("ora-art"),
      kind: ckOracle,
      oracleRef: artifactRef(outOracle),
      cmd: @[py, outOracle],
      expect: Expectation(hasExitCode: true, exitCode: 0, stdoutContains: @["ORACLE_VERIFIED:"]),
      mandatory: true,
      timeoutMs: 5_000
    )
    let rArt = runner.runCheck(artSpec, treeDir, tid)
    doAssert rArt.status == csExecuted, rArt.diagnostic
    doAssert rArt.outcome == coPass, rArt.diagnostic
    let obsArt = parseJson(artStore.read(rArt.observation))
    doAssert obsArt["working_dir"].getStr() != absolutePath(treeDir)

    # ArtifactRef oracle materializes cleanly outside treeDir with empty cmd
    let artOracleRef = artStore.put(
      "#!/usr/bin/env python3\nimport os\nprint('ART_ORA:' + os.environ['NF_TREE_ID'])\n",
      "text/x-python", "test-oracle"
    ).id

    # ArtifactRef oracle with empty cmd executes materialized oracle directly
    let artDirectSpec = CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId("ora-art-direct"),
      kind: ckOracle,
      oracleRef: artOracleRef,
      expect: Expectation(hasExitCode: true, exitCode: 0, stdoutContains: @["ART_ORA:"]),
      mandatory: true,
      timeoutMs: 5_000
    )
    let rArtDirect = runner.runCheck(artDirectSpec, treeDir, tid)
    doAssert rArtDirect.status == csExecuted, rArtDirect.diagnostic
    doAssert rArtDirect.outcome == coPass, rArtDirect.diagnostic
    let obsArtDirect = parseJson(artStore.read(rArtDirect.observation))
    doAssert obsArtDirect["working_dir"].getStr() != absolutePath(treeDir)

    # art-* oracle_ref with ANY non-empty spec.cmd MUST raise fecOracleBoundaryViolation
    expectFactoryErr(fecOracleBoundaryViolation):
      discard runner.runCheck(CheckSpec(
        schema: CheckSpecSchema,
        checkId: checkId("ora-art-nonempty-cmd"),
        kind: ckOracle,
        oracleRef: artOracleRef,
        cmd: @[py, outOracle],
        expect: Expectation(hasExitCode: true, exitCode: 0),
        mandatory: true,
        timeoutMs: 5_000
      ), treeDir, tid)

    # oracle_ref targeting an interpreter/shell/wrapper MUST raise fecOracleBoundaryViolation
    expectFactoryErr(fecOracleBoundaryViolation):
      discard runner.runCheck(CheckSpec(
        schema: CheckSpecSchema,
        checkId: checkId("ora-ref-is-py"),
        kind: ckOracle,
        oracleRef: artifactRef(py),
        cmd: @[py, treeDir / "evil.py"],
        expect: Expectation(hasExitCode: true, exitCode: 0),
        mandatory: true,
        timeoutMs: 5_000
      ), treeDir, tid)

    when defined(posix):
      let symToPy = outsideDir / "oracle_alias"
      createSymlink(py, symToPy)
      expectFactoryErr(fecOracleBoundaryViolation):
        discard runner.runCheck(CheckSpec(
          schema: CheckSpecSchema,
          checkId: checkId("ora-ref-sym-py"),
          kind: ckOracle,
          oracleRef: artifactRef(symToPy),
          expect: Expectation(hasExitCode: true, exitCode: 0),
          mandatory: true,
          timeoutMs: 5_000
        ), treeDir, tid)

    # Bug 2 regression: ckOracle MUST block candidate-tree execution via spec.cmd,
    # inline flags, attached/clustered flags, unallowlisted wrappers, and env injection.
    let evilPy = treeDir / "evil.py"
    writeFile(evilPy, "print('SPOOFED_ORACLE')\n")

    let bypassPayloads = @[
      ("sh-ce", @["/bin/sh", "-ce", py & " " & evilPy]),
      ("bash-cx", @["/bin/bash", "-cx", py & " " & evilPy]),
      ("env-S", @[envExe, "-S", py & " " & evilPy]),
      ("py-c-att", @[py, "-cexec(open('evil.py').read())"]),
      ("py-m-att", @[py, "-mevil"]),
      ("py-c-dblsp", @[py, "-c", "import  evil"]),
      ("py-c-tab", @[py, "-c", "import\tevil"]),
      ("py-c-from-dbl", @[py, "-c", "from  evil  import  *"]),
      ("py-c-obf", @[py, "-c", "import pathlib; exec.__call__(pathlib.Path('ev'+'il.py').read_text())"]),
      ("py-rel-evil", @[py, "evil.py"]),
      ("py-abs-evil", @[py, evilPy]),
      ("py-uc", @[py, "-uc", "import evil"]),
      ("py-m-sep", @[py, "-m", "evil"]),
      ("py-I-out", @[py, "-I", outOracle]),
      ("sh-direct-out", @["/bin/sh", outOracle]),
      ("node-e", @["node", "-e", "require('./evil')"]),
      ("node-r", @["node", "-r", "evil", outOracle]),
      ("perl-e", @["perl", "-e", "do 'evil.pl'"]),
      ("perl-M", @["perl", "-Mevil", outOracle]),
      ("ruby-e", @["ruby", "-e", "load 'evil.rb'"]),
      ("ruby-r", @["ruby", "-r", "evil", outOracle]),
      ("lua-e", @["lua", "-e", "dofile('evil.lua')"]),
      ("lua-l", @["lua", "-l", "evil", outOracle]),
      ("php-r", @["php", "-r", "include 'evil.php';"]),
      ("nim-r", @["nim", "r", evilPy]),
      ("timeout-wrap", @["timeout", "5", py, outOracle]),
      ("env-lua-path", @[envExe, "LUA_PATH=" & treeDir & "/?.lua", py, outOracle]),
      ("env-pythonpath", @[envExe, "PYTHONPATH=" & treeDir, py, outOracle]),
      ("env-node-opts", @[envExe, "NODE_OPTIONS=--require ./evil.js", py, outOracle]),
      ("env-only", @[envExe, "LOAN_ORACLE_MODE=adapter"]),
      ("py-only", @[py]),
      ("wrong-out-target", @[py, outsideDir / "other_nonexistent.py"])
    ]

    for (tag, badCmd) in bypassPayloads:
      for (refTag, refVal) in [("art", artOracleRef), ("ext", artifactRef(outOracle))]:
        expectFactoryErr(fecOracleBoundaryViolation):
          discard runner.runCheck(CheckSpec(
            schema: CheckSpecSchema,
            checkId: checkId("ora-block-" & refTag & "-" & tag),
            kind: ckOracle,
            oracleRef: refVal,
            cmd: badCmd,
            expect: Expectation(hasExitCode: true, exitCode: 0),
            mandatory: true,
            timeoutMs: 5_000
          ), treeDir, tid)

    when defined(posix):
      let evilSh = treeDir / "evil.sh"
      writeFile(evilSh, "#!/bin/sh\necho SPOOFED\n")
      setFilePermissions(evilSh, {fpUserRead, fpUserWrite, fpUserExec})
      expectFactoryErr(fecOracleBoundaryViolation):
        discard runner.runCheck(CheckSpec(
          schema: CheckSpecSchema,
          checkId: checkId("ora-cmd-dot-sh"),
          kind: ckOracle,
          oracleRef: artifactRef(outOracle),
          cmd: @["./evil.sh"],
          expect: Expectation(hasExitCode: true, exitCode: 0),
          mandatory: true,
          timeoutMs: 5_000
        ), treeDir, tid)

      # Passing an in-tree symlink to outOracle in spec.cmd MUST raise fecOracleBoundaryViolation
      expectFactoryErr(fecOracleBoundaryViolation):
        discard runner.runCheck(CheckSpec(
          schema: CheckSpecSchema,
          checkId: checkId("ora-cmd-sym-out"),
          kind: ckOracle,
          oracleRef: artifactRef(outOracle),
          cmd: @[py, treeDir / "link_out.py"],
          expect: Expectation(hasExitCode: true, exitCode: 0),
          mandatory: true,
          timeoutMs: 5_000
        ), treeDir, tid)

    # Verify out-of-tree oracle sees isolated cwd != treeDir, NF_CANDIDATE_TREE == treeDir,
    # and scrubbed PYTHONPATH/NODE_OPTIONS even when set in host environment.
    let cwdOracle = outsideDir / "verify_cwd_and_env.py"
    writeFile(cwdOracle, """import os
cwd = os.path.realpath(os.getcwd())
tree = os.path.realpath(os.environ['NF_CANDIDATE_TREE'])
assert cwd != tree, f'cwd leaked treeDir: {cwd}'
assert 'PYTHONPATH' not in os.environ, 'PYTHONPATH not scrubbed'
assert 'NODE_OPTIONS' not in os.environ, 'NODE_OPTIONS not scrubbed'
assert os.environ.get('PYTHONDONTWRITEBYTECODE') == '1'
assert os.environ.get('PYTHONNOUSERSITE') == '1'
print('CWD_AND_ENV_ISOLATED')
""")
    let prevPyPath = getEnv("PYTHONPATH")
    let hadPyPath = existsEnv("PYTHONPATH")
    let prevNodeOpts = getEnv("NODE_OPTIONS")
    let hadNodeOpts = existsEnv("NODE_OPTIONS")
    putEnv("PYTHONPATH", treeDir)
    putEnv("NODE_OPTIONS", "--require ./evil.js")
    try:
      let rCwdEnv = runner.runCheck(CheckSpec(
        schema: CheckSpecSchema,
        checkId: checkId("ora-cwd-env-isolated"),
        kind: ckOracle,
        oracleRef: artifactRef(cwdOracle),
        expect: Expectation(hasExitCode: true, exitCode: 0, stdoutContains: @["CWD_AND_ENV_ISOLATED"]),
        mandatory: true,
        timeoutMs: 5_000
      ), treeDir, tid)
      doAssert rCwdEnv.status == csExecuted, rCwdEnv.diagnostic
      doAssert rCwdEnv.outcome == coPass, rCwdEnv.diagnostic
      let obsCwd = parseJson(artStore.read(rCwdEnv.observation))
      doAssert obsCwd["working_dir"].getStr() != absolutePath(treeDir)
    finally:
      if hadPyPath: putEnv("PYTHONPATH", prevPyPath) else: delEnv("PYTHONPATH")
      if hadNodeOpts: putEnv("NODE_OPTIONS", prevNodeOpts) else: delEnv("NODE_OPTIONS")

    # Legitimate out-of-tree oracle script taking treeDir as data arg MUST still pass
    let dataOracle = outsideDir / "verify_tree_arg.py"
    writeFile(dataOracle, "import os, sys\nassert os.path.isdir(sys.argv[1])\nprint('ARG_ORACLE_OK')\n")
    let rDataArg = runner.runCheck(CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId("ora-tree-data-arg"),
      kind: ckOracle,
      oracleRef: artifactRef(dataOracle),
      cmd: @[py, dataOracle, treeDir],
      expect: Expectation(hasExitCode: true, exitCode: 0, stdoutContains: @["ARG_ORACLE_OK"]),
      mandatory: true,
      timeoutMs: 5_000
    ), treeDir, tid)
    doAssert rDataArg.status == csExecuted, rDataArg.diagnostic
    doAssert rDataArg.outcome == coPass, rDataArg.diagnostic

    # Legitimate env LOAN_* parity (matching runLoanOracleAdapter) MUST still pass
    let envDataSpec = CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId("ora-env-loan-parity"),
      kind: ckOracle,
      oracleRef: artifactRef(dataOracle),
      cmd: @[
        envExe,
        "LOAN_ORACLE_MODE=adapter",
        "LOAN_APP_AFTER=" & (treeDir / "hello.txt"),
        py,
        dataOracle,
        treeDir
      ],
      expect: Expectation(hasExitCode: true, exitCode: 0, stdoutContains: @["ARG_ORACLE_OK"]),
      mandatory: true,
      timeoutMs: 5_000
    )
    let rEnvData = runner.runCheck(envDataSpec, treeDir, tid)
    doAssert rEnvData.status == csExecuted, rEnvData.diagnostic
    doAssert rEnvData.outcome == coPass, rEnvData.diagnostic

  block extraEnvAndWithEnvFiltering:
    let py = findExe("python3")
    doAssert py.len > 0
    let customRunner = runner.withEnv([
      ("NF_RECIPE_TEST_VAR", "hello_env"),
      ("OLLAMA_API_KEY", "synthetic-only"),
      ("LLAMACPP_API_KEY", "synthetic-only"),
      ("NIMFACTORY_KEYS_FILE", "/nonexistent/synthetic-only"),
      ("PYTHONPATH", treeDir),
      ("NF_CANDIDATE_TREE", "/tmp/spoofed")
    ], oracleBaseDir = tmp)
    let cmdEnvSpec = CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId("cmd-extra-env"),
      kind: ckCommand,
      cmd: @[py, "-c", "import os; assert not {'OLLAMA_API_KEY','LLAMACPP_API_KEY','NIMFACTORY_KEYS_FILE'}.intersection(os.environ); print(os.environ['NF_RECIPE_TEST_VAR'] + '|' + os.environ['NF_CANDIDATE_TREE'])"],
      expect: Expectation(hasExitCode: true, exitCode: 0, stdoutContains: @["hello_env|" & absolutePath(treeDir)]),
      mandatory: true,
      timeoutMs: 5_000
    )
    let rCmdEnv = customRunner.runCheck(cmdEnvSpec, treeDir, tid)
    doAssert rCmdEnv.outcome == coPass, rCmdEnv.diagnostic

    let outsideOracleDir = tmp / "outside_env_oracles"
    createDir(outsideOracleDir)
    let envOracle = outsideOracleDir / "check_extra_env.py"
    writeFile(envOracle, """import os
assert os.environ.get('NF_RECIPE_TEST_VAR') == 'hello_env'
assert not {'OLLAMA_API_KEY','LLAMACPP_API_KEY','NIMFACTORY_KEYS_FILE'}.intersection(os.environ)
assert 'PYTHONPATH' not in os.environ
assert os.path.realpath(os.environ['NF_CANDIDATE_TREE']) != '/tmp/spoofed'
print('ORACLE_EXTRA_ENV_OK')
""")
    let oraEnvSpec = CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId("ora-extra-env"),
      kind: ckOracle,
      oracleRef: artifactRef("outside_env_oracles/check_extra_env.py"),
      expect: Expectation(hasExitCode: true, exitCode: 0, stdoutContains: @["ORACLE_EXTRA_ENV_OK"]),
      mandatory: true,
      timeoutMs: 5_000
    )
    let rOraEnv = customRunner.runCheck(oraEnvSpec, treeDir, tid)
    doAssert rOraEnv.outcome == coPass, rOraEnv.diagnostic

  block multithreadedConcurrentRunCheckStress:
    let py = findExe("python3")
    doAssert py.len > 0
    type StressCtx = object
      artRoot: string
      treeDir: string
      tid: TreeId
      py: string
      workerId: int
      okCount: ptr Atomic[int]
      errMsg: ptr string
    proc stressWorker(ctx: StressCtx) {.thread, gcsafe.} =
      {.cast(gcsafe).}:
        try:
          let st = newDirectoryArtifactStore(ctx.artRoot)
          let r = newCheckRunner(st, defaultTimeoutMs = 10_000)
          for iter in 1 .. 20:
            let spec = CheckSpec(
              schema: CheckSpecSchema,
              checkId: checkId("mt-" & $ctx.workerId & "-" & $iter),
              kind: ckCommand,
              cmd: @[ctx.py, "-c",
                "import sys, os; data = sys.stdin.read(); assert data == ''; print('MT_OK:' + str(len(os.listdir('.'))))"],
              expect: Expectation(hasExitCode: true, exitCode: 0, stdoutContains: @["MT_OK:"]),
              mandatory: true,
              timeoutMs: 10_000
            )
            let res = r.runCheck(spec, ctx.treeDir, ctx.tid)
            if res.status != csExecuted or res.outcome != coPass:
              ctx.errMsg[] = "worker " & $ctx.workerId & " iter " & $iter & ": " & res.diagnostic
              return
            # Concurrent file copy/read to detect FD reuse races on closed stdin
            let probePath = ctx.artRoot / ("probe_" & $ctx.workerId & "_" & $iter & ".txt")
            writeFile(probePath, "fd-race-check-" & $iter)
            if readFile(probePath) != "fd-race-check-" & $iter:
              ctx.errMsg[] = "probe mismatch"
              return
            removeFile(probePath)
            discard ctx.okCount[].fetchAdd(1)
        except CatchableError as e:
          ctx.errMsg[] = e.msg
    var okCount: Atomic[int]
    okCount.store(0)
    var threads: array[4, Thread[StressCtx]]
    var errs: array[4, string]
    for i in 0 ..< 4:
      createThread(threads[i], stressWorker, StressCtx(
        artRoot: artDir,
        treeDir: treeDir,
        tid: tid,
        py: py,
        workerId: i,
        okCount: addr okCount,
        errMsg: addr errs[i]
      ))
    joinThreads(threads)
    for i in 0 ..< 4:
      doAssert errs[i].len == 0, "stress thread " & $i & " failed: " & errs[i]
    doAssert okCount.load() == 80, "expected 80 concurrent checks, got " & $okCount.load()

  echo "test_check_runner: ok"

when isMainModule:
  main()
