## Distinct opaque identifier types for NimFactory.
## Do not conflate ArtifactRef with handler/instruction registry refs.

type
  ArtifactRef* = distinct string
  HandlerRef* = distinct string
  InstructionRef* = distinct string
  SkillRef* = distinct string
  SchemaName* = distinct string
  CheckId* = distinct string
  TreeId* = distinct string
  MissionId* = distinct string
  StepId* = distinct string
  AttemptId* = distinct string
  ReservationId* = distinct string
  CommandId* = distinct string
  RoleId* = distinct string
  MandateRef* = distinct string
  ToolRef* = distinct string
  RecipeRef* = distinct string
  SnapshotRef* = distinct string
  FragmentId* = distinct string
  RequirementId* = distinct string
  SeedId* = distinct string
  TaskId* = distinct string
  RevisionId* = distinct string

  SchemaId* = object
    name*: string
    version*: string

proc `$`*(a: ArtifactRef): string = a.string
proc `$`*(a: HandlerRef): string = a.string
proc `$`*(a: InstructionRef): string = a.string
proc `$`*(a: SkillRef): string = a.string
proc `$`*(a: SchemaName): string = a.string
proc `$`*(a: CheckId): string = a.string
proc `$`*(a: TreeId): string = a.string
proc `$`*(a: MissionId): string = a.string
proc `$`*(a: StepId): string = a.string
proc `$`*(a: AttemptId): string = a.string
proc `$`*(a: ReservationId): string = a.string
proc `$`*(a: CommandId): string = a.string
proc `$`*(a: RoleId): string = a.string
proc `$`*(a: MandateRef): string = a.string
proc `$`*(a: ToolRef): string = a.string
proc `$`*(a: RecipeRef): string = a.string
proc `$`*(a: SnapshotRef): string = a.string
proc `$`*(a: FragmentId): string = a.string
proc `$`*(a: RequirementId): string = a.string
proc `$`*(a: SeedId): string = a.string
proc `$`*(a: TaskId): string = a.string
proc `$`*(a: RevisionId): string = a.string

proc artifactRef*(s: string): ArtifactRef = ArtifactRef(s)
proc handlerRef*(s: string): HandlerRef = HandlerRef(s)
proc instructionRef*(s: string): InstructionRef = InstructionRef(s)
proc skillRef*(s: string): SkillRef = SkillRef(s)
proc schemaName*(s: string): SchemaName = SchemaName(s)
proc checkId*(s: string): CheckId = CheckId(s)
proc treeId*(s: string): TreeId = TreeId(s)
proc missionId*(s: string): MissionId = MissionId(s)
proc stepId*(s: string): StepId = StepId(s)
proc attemptId*(s: string): AttemptId = AttemptId(s)
proc reservationId*(s: string): ReservationId = ReservationId(s)
proc commandId*(s: string): CommandId = CommandId(s)
proc roleId*(s: string): RoleId = RoleId(s)
proc mandateRef*(s: string): MandateRef = MandateRef(s)
proc toolRef*(s: string): ToolRef = ToolRef(s)
proc recipeRef*(s: string): RecipeRef = RecipeRef(s)
proc snapshotRef*(s: string): SnapshotRef = SnapshotRef(s)
proc fragmentId*(s: string): FragmentId = FragmentId(s)
proc requirementId*(s: string): RequirementId = RequirementId(s)
proc seedId*(s: string): SeedId = SeedId(s)
proc taskId*(s: string): TaskId = TaskId(s)
proc revisionId*(s: string): RevisionId = RevisionId(s)

proc `==`*(a, b: ArtifactRef): bool {.borrow.}
proc `==`*(a, b: HandlerRef): bool {.borrow.}
proc `==`*(a, b: InstructionRef): bool {.borrow.}
proc `==`*(a, b: SkillRef): bool {.borrow.}
proc `==`*(a, b: SchemaName): bool {.borrow.}
proc `==`*(a, b: CheckId): bool {.borrow.}
proc `==`*(a, b: TreeId): bool {.borrow.}
proc `==`*(a, b: MissionId): bool {.borrow.}
proc `==`*(a, b: StepId): bool {.borrow.}
proc `==`*(a, b: AttemptId): bool {.borrow.}
proc `==`*(a, b: ReservationId): bool {.borrow.}
proc `==`*(a, b: CommandId): bool {.borrow.}
proc `==`*(a, b: RoleId): bool {.borrow.}
proc `==`*(a, b: MandateRef): bool {.borrow.}
proc `==`*(a, b: ToolRef): bool {.borrow.}
proc `==`*(a, b: RecipeRef): bool {.borrow.}
proc `==`*(a, b: SnapshotRef): bool {.borrow.}
proc `==`*(a, b: FragmentId): bool {.borrow.}
proc `==`*(a, b: RequirementId): bool {.borrow.}
proc `==`*(a, b: SeedId): bool {.borrow.}
proc `==`*(a, b: TaskId): bool {.borrow.}
proc `==`*(a, b: RevisionId): bool {.borrow.}

proc schemaId*(name, version: string): SchemaId =
  SchemaId(name: name, version: version)

proc `$`*(s: SchemaId): string = s.name & "/" & s.version
