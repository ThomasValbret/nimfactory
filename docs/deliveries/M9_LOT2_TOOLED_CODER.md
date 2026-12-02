# Livraison M9 Lot 2 — Agent code dans projectStep

Date : 2026-12-02  
Branche : `cursor/m9-lot2-tooled-coder-8e5b`  
Base : `3fcb7a30ab4c2bbeb133de1704c7aa4bbd841964` (main post Lot 1 / PR #26)  
Pins : NimAgent `2c8972af` (tag `v0.3.0`) / nimgraph `ea802b77` (tag `v0.2.2`) — `vendor/` porcelain vide, non modifié

## Objectif

Après bail + mandat dans `projectStep`, exécuter une session NimAgent outillée sur un candidat Git privé, avec messages structurés (plus de flatten Message → 2 strings comme seule voie), diff/portée Factory, chemin JSON-patch conservé en comparateur.

## Code

| Zone | Changement |
| :--- | :--- |
| `contracts/ports.nim` | `BrokerMessage` / `BrokerToolCall` / `BrokerRequestOptions` / `BrokerCancelToken` ; `BrokerRequest.messages` + `toolsSchema` + `options` ; `BrokerResponse.toolCalls` / `structured` ; `AgentResult` traces |
| `adapters/nimagent/broker_adapter.nim` | Chemin structuré : `provider.generate(messages, toolsSchema, opts)` ; legacy 2-strings conservé |
| `adapters/nimagent/agent_builder.nim` | Plus de flatten obligatoire ; `runTooledCoder` ; cancel/retries/timeout ; compteurs outils |
| `adapters/nimagent/work_tool_catalog.nim` | Bind `workSearch/Read/Edit/Command` (+ `workCreate`) sur candidat |
| `adapters/nimagent/tooled_coder_runner.nim` | Injection compose : bind outils + `runTooledCoder` (hors `project/`) |
| `project/coder_step.nim` | Domaine pur : base Git privée, candidat, scope, diff ; runner injecté via `TooledAgentRunner` |
| `project/pipeline.nim` | Branche tooled après mandat ; stub README désactivé si `coderMode=tooled` ; rôle depuis `assignedRole` |
| `application/compose.nim` | `withRequestCheckPorts` câble `tooledAgentRun` |
| `application/project_command.nim` | Decode `coder_mode` / `execution_mode` |
| `tests/project/test_m9_lot2_tooled_coder.nim` | Vecteurs offline (messages structurés, invocation même en échec, candidat privé) |
| CI / Wave B | Étape M9 Lot 2 + safety |

## Commandes / résultats observés

```text
nim c -r … tests/project/test_m9_lot2_tooled_coder.nim
→ structured_broker_messages / tooled_invoked_on_failure / tooled_private_candidate / json_patch_comparator_default
→ M9_LOT2_TOOLED_CODER_OK

nim c -r … tests/service/test_agent_builder_safety.nim
→ static_zero_direct_callTool / confirm_* / budget_ledger_lifecycle ok

nim c -r … tests/project/test_m9_lot1_closure.nim → ok
nim c -r … tests/project/test_witnesses_t1_t2_t3.nim → WITNESSES_GREEN
```

Pins observés : `2c8972af…` / `ea802b77…`. Aucune campagne fournisseur payante.

## Correctif pureté (CI PR #27)

Cause : `project/coder_step.nim` importait `adapters/nimagent/{agent_builder,work_tool_catalog}` → P2 `test_contracts_purity` (et cascade `offline-suites`).

Fix : déplacer le bind/run NimAgent vers `adapters/nimagent/tooled_coder_runner.nim` ; `project/` reçoit un `TooledAgentRunner` injecté (`ProjectRequest.tooledAgentRun` / `compose.withRequestCheckPorts`).

```text
nim c -r … tests/f0/test_contracts_purity.nim → test_contracts_purity: ok
nim c -r … tests/project/test_m9_lot2_tooled_coder.nim → M9_LOT2_TOOLED_CODER_OK
nim c -r … tests/service/test_agent_builder_safety.nim → ok
```

## Chemin de récupération de données (design)

Principe Factory : **alimenter le LLM seulement là où le déterminisme ne suffit pas**, sans sacrifier la qualité.

| Couche | Lot 2 (état) | Rôle |
| :--- | :--- | :--- |
| Factory / ports | Mandat, `files_likely`, critères, exclusions, bail, diff/portée post-candidat | Contexte structuré avant tout appel modèle |
| Outils (`work*`) | `workSearch`/`workRead` avant edit ; révisions exactes pour `workEdit` ; `workCommand` si `shell:` | Observation déterministe du candidat |
| Oracle / vérif | CheckRunner + critères hors arbre mutable ; verdict Factory, pas prose agent | Preuve hors modèle |
| LLM | Ambiguïté résiduelle (quoi éditer / comment formuler) une fois le contexte outillé | Pas de source de vérité |

**Qualité avant truncation :** le déterminisme-first est attendu, mais si filtrer/tronquer le résidu dégraderait le résultat, conserver l’évidence plus riche (ne pas couper pour « économie » seule).

Déjà partiellement vrai : prompt système « Prefer workSearch/workRead before edit » ; seed = objectif/mandat/portée structurés ; diff/scope Factory après gel du candidat ; JSON-patch reste comparateur Qual A.

**Écarts Lot 3+ (pas de redesign Lot 2)** : pas encore de pipeline « recovery pack » qui assemble d’abord artefacts Factory/outils/oracle puis n’envoie au LLM que le résidu ; reprise `resume_kind` consignés mais sans rejeu déterministe enrichi ; repair/recovery tooled converge encore vers verify Factory sans paquet de contexte résiduel typé ; politique explicite « richer evidence when truncation hurts » à encoder dans ce pack.

## Limites

- Opt-in : `coderMode=tooled`, `mandate.execution_mode=tooled`, ou `assignedRole` ∈ {coder, implementer_tooled, agent, tooled}.
- Chemin JSON-patch (Qual A) inchangé hors opt-in.
- `workCommand` seulement si critère `shell:` ; oracles restent sur CheckRunner externe.
- Reprise : `resume_kind` ∈ {recovered_result, reconcile_attempt, authorized_relaunch} consigné ; pas de relance Git indeterminate.
- Lot 3 (recette typée) / Lot 4 (course → amélioration) hors périmètre ; recovery pack résiduel → Lot 3+.
- Pas de bump SDK ; pin v0.3.0 suffisant (`work_*` présents).

## Covered vs hypothetical

| Claim | Status |
| :--- | :--- |
| Session outillée après bail+mandat | **Covered** |
| Candidat Git privé + checkout utilisateur préservé | **Covered** |
| Messages structurés + toolsSchema + cancel/options | **Covered** (fixture simulée) |
| Diff Factory + scope files_likely | **Covered** |
| JSON-patch comparateur + assert invocation même en échec | **Covered** |
| Stub README retiré du parcours tooled | **Covered** |
| Qual B live multi-fichier fournisseur réel | **Hypothetical** (hors enveloppe) |
| Lot 3/4 | **Out of scope** |
