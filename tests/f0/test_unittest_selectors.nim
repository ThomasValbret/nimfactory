import std/[json, unittest]
import nimfactory/contracts/command_cases

proc probe(args: seq[string]): CommandCase =
  parseCommandCase(CommandCasePrefix & $(%*{"schema":CommandCaseSchema,
    "argv":args,"exit_code":0,"timeout_ms":5000}))

suite "local unittest selectors":
  test "explicit local module and verbosity retain exact argv":
    for args in [@["python3","-m","unittest","test_tool"],
                 @["python3","-m","unittest","-v","test_tool"],
                 @["python3","-m","unittest","test_tool","-q"]]:
      let parsed = probe(args)
      check parsed.ok
      check parsed.requiredFiles == @["test_tool.py"]
      check parsed.spec.cmd == args
      check not parsed.behavioral
  test "nested modules, files and discover remain local":
    check probe(@["python3","-m","unittest","tests.test_tool"]).requiredFiles == @["tests/test_tool.py"]
    check probe(@["python3","-m","unittest","tests/test_tool.py"]).requiredFiles == @["tests/test_tool.py"]
    let discovery = probe(@["python3","-m","unittest","discover","-s","tests","-v"])
    check discovery.ok
    check discovery.requiredDirs == @["tests"]
  test "discovery preserves Python subcommand and directory positions":
    for args in [@["python3","-m","unittest","discover","-s","tests"],
                 @["python3","-m","unittest","discover","-v","-s","tests"],
                 @["python3","-m","unittest","discover","-s","tests","-q"]]:
      let parsed = probe(args)
      check parsed.ok
      check parsed.spec.cmd == args
      check parsed.requiredDirs == @["tests"]
    for args in [@["python3","-m","unittest","-v","discover","-s","tests"],
                 @["python3","-m","unittest","discover","-s","-v","tests"],
                 @["python3","-m","unittest","discover","-s","-q","tests"]]:
      let parsed = probe(args)
      check not parsed.ok
      check parsed.reasonCode == "unittest_target"
  test "ambiguous or unsafe targets still fail closed":
    for target in ["../test_tool.py","/tmp/test.py","tests..test_tool",".test_tool", "tests/test_tool", "-k", "--help", "discover", "inject.test_tool"]:
      check not probe(@["python3","-m","unittest",target]).ok
    check not probe(@["python3","-m","unittest","-v"]).ok
    check not probe(@["python3","-m","unittest","-v","-q","test_tool"]).ok
    check not probe(@["python3","-m","unittest","discover","-s","../tests"]).ok
    check not probe(@["python3","-c","pass"]).ok
    check not probe(@["pytest","test_tool.py"]).ok
