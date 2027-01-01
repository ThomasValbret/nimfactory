import std/[httpclient, json, os, strutils]
import ./[contracts,store]

type Broker* = object
  db*: Store
  run*, epoch*: string
  replay*: JsonNode

proc obj(properties: JsonNode): JsonNode =
  var keys = newJArray()
  for k in properties.keys: keys.add %k
  %*{"type":"object","properties":properties,"required":keys,"additionalProperties":false}

proc arrayOf(items: JsonNode): JsonNode = %*{"type":"array","items":items}

let stringType = %*{"type":"string"}
let strings = arrayOf(stringType)

let StepSchema = obj(%*{"args":strings,"stdinText":stringType,"stdinHex":stringType,"stdoutText":stringType,
  "stderrText":stringType,"exit":{"type":"integer"}})
let WorkSchema = obj(%*{"name":stringType,"paths":strings,"dependencies":strings,"objective":stringType})
let PlanSchema* = obj(%*{"title":stringType,"intent":stringType,"question":stringType,
  "profile":stringType,"entry":stringType,"obligations":strings,"work":arrayOf(WorkSchema),
  "probes":arrayOf(obj(%*{"name":stringType,"steps":arrayOf(StepSchema)}))})
proc filesSchema*(paths: seq[string]): JsonNode =
  obj(%*{"files":arrayOf(obj(%*{"path":{"type":"string","enum":paths},"content":{"type":"string"}}))})
let ReviewSchema* = obj(%*{"issues":strings})

proc providerCost*(input,cached,output: int64): int64 =
  require(input in 0..400_000 and cached in 0..input and output in 0..128_000, "Compte d'usage invalide")
  ((input-cached)*30 + cached*3 + output*180 + 39) div 40

proc ask*(b: Broker; effect, systemText, userText: string; schema: JsonNode; cap: int): JsonNode =
  require(cap in 1..16000 and systemText.len+userText.len <= 200_000,"Contexte ou sortie hors profil")
  if b.replay != nil:
    require(b.replay.kind == JObject and b.replay.hasKey(effect),"Rejeu absent : " & effect)
    return b.replay[effect].copy()
  let key = getEnv("OPENAI_API_KEY")
  require(key.len > 20,"OPENAI_API_KEY requise pour une génération réelle")
  let payload = %*{
    "model":ModelName,"max_completion_tokens":cap,"reasoning_effort":"low",
    "store":false,"service_tier":"default",
    "messages":[{"role":"system","content":systemText},{"role":"user","content":userText}],
    "response_format":{"type":"json_schema","json_schema":{"name":"nf2_output","strict":true,"schema":schema}}}
  let upper = providerCost(400_000,0,cap)
  let cached = b.db.reserve(b.run,effect,b.epoch,digest($payload),upper)
  if cached.len > 0:
    let j = parseJson(cached)
    require(not j.hasKey("provider_error"),j.getOrDefault("provider_error").getStr())
    return parseJson(j["content"].getStr())
  var client = newHttpClient(timeout=120_000,maxRedirects=0)
  defer: client.close()
  client.headers = newHttpHeaders({"Authorization":"Bearer " & key,"Content-Type":"application/json"})
  var response: Response
  try:
    response = client.request("https://api.openai.com/v1/chat/completions",HttpPost,body = $payload)
  except CatchableError:
    raise newException(Invalid,"Transport OpenAI interrompu. Réservation conservée.")
  require(response.code == Http200,"OpenAI HTTP " & $response.code & ". Réservation conservée.")
  let raw = parseJson(response.body)
  let usage = raw["usage"]
  let i = usage["prompt_tokens"].getBiggestInt(-1)
  let o = usage["completion_tokens"].getBiggestInt(-1)
  let c = usage.getOrDefault("prompt_tokens_details").getOrDefault("cached_tokens").getBiggestInt()
  let amount = providerCost(i,c,o)
  let choice = raw["choices"][0]
  let reason = choice["finish_reason"].getStr()
  let content = choice["message"].getOrDefault("content").getStr()
  if reason != "stop" or content.len == 0:
    let error = "Réponse structurée indisponible, fin " & reason
    b.db.settle(b.run,effect,$(%*{"provider_error":error}),i,c,o,amount)
    raise newException(Invalid,error)
  b.db.settle(b.run,effect,$(%*{"content":content}),i,c,o,amount)
  require(amount <= upper,"Usage au-delà de la réservation")
  parseJson(content)
