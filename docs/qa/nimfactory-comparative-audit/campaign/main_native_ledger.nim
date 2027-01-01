import std/[os,json]
import nimfactory/budget/budget
let handle = openFileBudgetLedger(paramStr(1))
case paramStr(2)
of "init": handle.defineScope("run","100",4)
of "read": echo $handle.snapshot()
else:
  echo "READY"
  flushFile(stdout)
  discard stdin.readLine()
  try: echo $handle.reserve("run",paramStr(2),1,"70")
  except CatchableError as err: echo $(%*{"rejected":err.msg})
closeFileBudgetLedger(handle)
