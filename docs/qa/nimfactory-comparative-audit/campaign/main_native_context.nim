import std/[os,json,monotimes,times,strutils]
import nimfactory/project/plan_context
let start=getMonoTime()
let ctx=buildAskContext(paramStr(1),paramStr(2))
let ns=(getMonoTime()-start).inNanoseconds
var entries:seq[string]
for a in ctx.repoMap.entries: entries.add a.path
var rss=""
for l in readFile("/proc/self/status").splitLines:
  if l.startsWith("VmHWM:"): rss=l.splitWhitespace()[1]
echo $(%*{"ok":ctx.ok,"error":ctx.error,"ns":ns,"peak_kib":rss,
   "selected":ctx.sourceIds,"map":entries,"map_est_tokens":ctx.repoMap.usedTokens,
   "truncated":ctx.repoMap.truncated,"system_bytes":ctx.systemPrompt.len,"user_bytes":ctx.userPrompt.len,
   "instructions":loadScopedAgentsMd(paramStr(1),@["z/ledger.py"])})
