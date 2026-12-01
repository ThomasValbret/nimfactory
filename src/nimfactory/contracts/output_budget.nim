## Effective provider output budget (Lot C).
## Shared by mission/provider (wire maxTokens) and project/step_sizing (plan bound).

import std/strutils

const
  DefaultProviderMaxOutputTokens* = 8192
  DefaultReasoningReserveTokens* = 2048
  ## Tuned so 2-file CSV-style steps stay under effective budgets
  ## (Gemini ~6144 / OpenAI ~7680) while 3+ full-file ChangeSets trip
  ## step_exceeds_output_budget.
  TokensPerEstimatedFile* = 2500
  StepOutputOverheadTokens* = 400
  ## Truncation path forces mono-file; plan-time uses the token estimate.
  MaxFilesPerStepBudget* = 1
  StepExceedsOutputBudgetCode* = "step_exceeds_output_budget"

proc providerMaxOutputTokens*(provider = ""; role = "implementer"): int =
  ## Ceiling attached to ModelBinding.maxTokens for BrokerPort calls.
  let p = provider.strip().toLowerAscii()
  let r = role.strip().toLowerAscii()
  if r in ["planner", "reviser", "ask", "revise"]:
    return 4096
  if p in ["gemini", "openai", "anthropic", "ollama", "lmstudio", "llamacpp"]:
    return DefaultProviderMaxOutputTokens
  DefaultProviderMaxOutputTokens

proc reasoningReserveTokens*(provider = ""; model = ""): int =
  let p = provider.strip().toLowerAscii()
  let m = model.strip().toLowerAscii()
  if p == "gemini" or "flash" in m or "thinking" in m or "reason" in m:
    return DefaultReasoningReserveTokens
  512

proc effectiveOutputBudgetTokens*(
    provider = "";
    model = "";
    maxOutputTokens = 0;
    reasoningReserve = -1;
    role = "implementer"): int =
  ## Usable completion budget after reserving reasoning headroom.
  let maxOut =
    if maxOutputTokens > 0: maxOutputTokens
    else: providerMaxOutputTokens(provider, role)
  let reserve =
    if reasoningReserve >= 0: reasoningReserve
    else: reasoningReserveTokens(provider, model)
  max(256, maxOut - reserve)

proc estimateStepOutputTokens*(fileCount: int; avgFileBytes = 0): int =
  let n = max(0, fileCount)
  if n == 0:
    return StepOutputOverheadTokens
  let perFile =
    if avgFileBytes > 0: max(TokensPerEstimatedFile, (avgFileBytes div 3) + 200)
    else: TokensPerEstimatedFile
  StepOutputOverheadTokens + n * perFile

proc stepExceedsOutputBudget*(
    fileCount: int;
    budget: int;
    avgFileBytes = 0;
    forceMonoFile = false): bool =
  ## Plan-time: token estimate vs effective budget.
  ## Truncation path may force mono-file (`forceMonoFile = true`).
  if forceMonoFile and fileCount > MaxFilesPerStepBudget:
    return true
  estimateStepOutputTokens(fileCount, avgFileBytes) > max(0, budget)
