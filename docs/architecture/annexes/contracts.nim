## Exemples de contrats de la branche de conception.
## Aucun adaptateur, envoi réseau ou stockage. Les empreintes sont calculées
## par le service de confiance avant l'entrée dans la décision pure.

type
  ProjectId* = distinct string
  RunId* = distinct string
  CommandId* = distinct string
  Digest* = distinct string
  Version* = distinct uint64
  MicroUsd* = distinct uint64
  Epoch* = distinct uint64
  Ms* = distinct int64
  ControlKind* = enum startRun, pauseRun
  Command* = object
    id*: CommandId
    project*: ProjectId
    expectedVersion*: Version
    case kind*: ControlKind
    of startRun:
      prompt*, target*: string
      ceiling*: MicroUsd
    of pauseRun:
      run*: RunId

  ProjectSpec* = object
    id*: ProjectId
    version*: Version
    head*, policy*, toolchain*: Digest
    target*: string
  Origin* = enum explicitText, userAnswer, approvedDefault, proposal
  Comparator* = enum exactBytes, jsonValue, processStatus, stateChange, uiAction
  Obligation* = object
    id*, text*: string
    revision*: Version
    origin*: Origin
    required*: bool
    source*: Digest
    startByte*, endByteExclusive*: int
    checkIds*: seq[string]
    comparison*: Comparator
  IntentSpec* = object
    version*: Version
    request*: Digest
    obligations*: seq[Obligation]
    openQuestions*: seq[string]
  CapabilityProfile* = object
    id*, version*, target*: string
    lock*: Digest
    capabilities*, rights*: seq[string]
  PortRef* = object
    producer*, name*, schema*, version*: string
    minItems*, maxItems*: int
  WorkItem* = object
    id*: string
    deps*, requiredIds*, reads*, writes*, tools*, checkIds*: seq[string]
    inputs*: seq[PortRef]
    ceiling*: MicroUsd
    timeout*: Ms
  PlanGraph* = object
    revision*: Version
    intent*, lock*: Digest
    items*: seq[WorkItem]
  ContextBundle* = object
    pinned*, selected*: seq[Digest]
    inputTokens*, reserveOutput*: int
    rights*: Digest
  AgentSpec* = object
    role*, model*, profile*, workId*: string
    context*: ContextBundle
    tools*, writes*: seq[string]
    maxSends*: int
  Candidate* = object
    attemptId*: string
    epoch*: Epoch
    base*, tree*, accessLog*: Digest
  Subject* = object
    mission*: Digest
    tree*, packageHash*: Digest
    target*: string
  CheckResult* = enum notRun, passed, failed, skipped, unavailable, checkError
  CheckSpec* = object
    id*: string
    checkHash*, fixtureHash*: Digest
  Evidence* = object
    check*: CheckSpec
    subject*: Subject
    status*: CheckResult
    observationId*: string
    trusted*: bool  ## issu du registre des exécuteurs, jamais du client
  RepairKind* = enum retryLocal, revisePlan, reviewCheck, requestInput, hold
  RepairDecision* = object
    kind*: RepairKind
    cause*, hypothesis*, nextObservation*: string
    kept*: Candidate
  DeliveryReceipt* = object
    releaseId*: string
    subject*: Subject
    evidenceIds*: seq[string]
  RunState* = enum planning, waitingInput, running, verifying, delivering,
    pausing, paused, reconciling, blocked, cancelled, done
  EffectState* = enum planned, reserved, dispatched, settled, unknown, released
  EffectIntent* = object
    id*, attempt*: string
    revision*: Version
    epoch*: Epoch
    request*: Digest
    upperBound*: MicroUsd
  Admission* = enum accepted, duplicate, staleVersion, conflict, denied
  BrokerPort* = object
    emitReserved*: proc(effect: EffectIntent): EffectState {.closure.}
  BudgetLedger* = object
    available*: proc(project: ProjectId): MicroUsd {.closure.}
  RunStore* = object
    admitAndReserve*: proc(cmd: Command, effects: seq[EffectIntent]): Admission {.closure.}

proc same(a, b: Digest): bool =
  string(a).len > 0 and string(a) == string(b)

proc matches*(e: Evidence, subject: Subject, check: CheckSpec): bool =
  ## Prédicat partiel. La clôture transactionnelle vérifie aussi la couverture,
  ## la pointe, l'absence de conflit et les obligations non résolues.
  e.trusted and e.observationId.len > 0 and e.status == passed and
    e.check.id == check.id and check.id.len > 0 and
    same(e.check.checkHash, check.checkHash) and
    same(e.check.fixtureHash, check.fixtureHash) and
    same(e.subject.mission, subject.mission) and same(e.subject.tree, subject.tree) and
    same(e.subject.packageHash, subject.packageHash) and
    subject.target.len > 0 and subject.target == e.subject.target

proc fits*(remaining, next, finalReserve: MicroUsd): bool =
  ## H12. La soustraction ne s'effectue qu'après le premier contrôle.
  uint64(next) <= uint64(remaining) and
    uint64(finalReserve) <= uint64(remaining) - uint64(next)

when isMainModule:
  let s = Subject(mission: Digest("i1"), tree: Digest("t1"),
    packageHash: Digest("p1"), target: "linux-amd64")
  let c = CheckSpec(id: "q", checkHash: Digest("c1"), fixtureHash: Digest("f1"))
  var e = Evidence(check: c, subject: s, status: passed,
    observationId: "evt1", trusted: true)
  doAssert matches(e, s, c)
  e.subject.tree = Digest("t2")
  doAssert not matches(e, s, c)
  e.subject = s
  e.status = notRun
  doAssert not matches(e, s, c)
  e.status = passed
  e.trusted = false
  doAssert not matches(e, s, c)
  doAssert fits(MicroUsd(100), MicroUsd(70), MicroUsd(30))
  doAssert not fits(MicroUsd(100), MicroUsd(75), MicroUsd(30))
  doAssert not fits(MicroUsd(1), MicroUsd(high(uint64)), MicroUsd(1))
  echo "CONTRACTS_OK"
