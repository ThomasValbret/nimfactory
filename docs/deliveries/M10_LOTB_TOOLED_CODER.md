# Livraison M10 Lot B — Codeur NimAgent conditions réelles

Date : 2026-12-03  
Branche : `cursor/m10-lotb-tooled-coder-c5bb`  
Base : `59a68d5b33b38a6ed797ed705da439594bcd55b4` (main post Lot A / PR #30)  
Pins : NimAgent `2c8972af2daab88616e9e2a824a171e227248229` (v0.3.0) / nimgraph `ea802b771f04369fd9227ddc15984e25f15f5a81` (v0.2.2) — `vendor/` RO, non modifié  
SDK bump : **non**  
Nim : `Nim Compiler Version 2.4.2 [Linux: amd64]`  
Campagne payée : **non**

## Objectif

Lot B uniquement (B1 + B2 + B3). Lots C/D hors périmètre.

## Code

| Zone | Changement |
| :--- | :--- |
| `project/coder_step.nim` | Prompt découverte-first (pas de noms de fichiers) ; politique d’effets partiels ; candidat durable (`stableCandidateName` / reopen) ; `treeFingerprint` ; `effect_status` ; scope budget `default/<project>/<step>` |
| `project/pipeline.nim` | Persistance `tooled_candidate` avant/après session ; `broker_sends` / compta dans le reçu ; attempt/priorCandidate injectés |
| `project/types.nim` | Champ `tooledCandidate` sérialisé |
| `contracts/ports.nim` | `AgentResult.brokerSends` / `costKnown` / `accountingKind` |
| `adapters/nimagent/agent_builder.nim` | Remplit envois physiques + compta après settle/markUnknown ; `attempt_id` unique (mono ticks + Atomic) |
| `budget/file_ledger.nim` | `reserve` refuse une reprise sur tentative déjà terminale (anti-collision same-ms) |
| `adapters/checks/check_runner.nim` | Strip secrets env ; réseau fermé par défaut (`unshare -n` si dispo, `NF_CHECK_NETWORK=open` pour ouvrir) ; `stripDangerEnv` sur `ckCommand` |
| `tests/project/test_m10_lotb_tooled_coder.nim` | Vecteurs B1+B2+B3 offline sur `projectStep` / ledger / leases |
| CI / `scripts/test_wave_b_m1.sh` | Inclut la suite M10 Lot B |

## Tableau de qualification

| Critère | Entrée | Commande | Résultat | Preuve |
| :--- | :--- | :--- | :--- | :--- |
| B1 dépôt existant — découvrir/modifier 2 fichiers non nommés ; outils+révisions+diff+contrôle | `projectStep` tooled + DualEditBroker | `nim c -r … tests/project/test_m10_lotb_tooled_coder.nim` | **OK** | `b1_discover_edit_two_files` (calls=6, 2 fichiers, checkout user préservé) |
| B1 dossier vide — ≥2 fichiers mode natif | empty dir + workCreate | idem | **OK** | `b1_empty_folder_create` |
| B1 mods locales / untracked préservés | local_mod + untracked.dat | idem | **OK** | assertions dans `b1_discover_edit_two_files` |
| B1 refus hors mandat / révision périmée / symlink hors racine ; empreinte inchangée | RefuseBroker ×3 | idem | **OK** | `b1_refuse_*` |
| B1 vérif : pas de secret env ; timeout kill ; réseau fermé | CheckRunner production | idem | **OK** (réseau soft-skip si `unshare` indisponible) | `b1_check_runner_isolation` |
| B2 édition groupée 2 fichiers ; POST≠outils ; ledger réconcilié | DualEdit + FileBudgetLedger | idem | **OK** | `b2_grouped_edit_accounting` (sends=6 tools=5) |
| B2 création groupée + 429 puis succès | createMode + RateLimitThenOk | idem | **OK** | `b2_create_and_429` |
| B2 usage absent → unknown ; cut après recv ; pas de renvoi silencieux | MissingUsage / cut broker | idem | **OK** | `b2_unknown_and_cut` |
| B2 deux tâches ≠ même réservation | scopes taskA/taskB | idem | **OK** | `b2_two_tasks_distinct_reservations` |
| B2 limite avant prochain envoi | max_sends=1 | idem | **OK** (régression CI #31 / same-ms) | `b2_ceiling_blocks` back-to-back |
| B3 candidat durable / reconcile | priorCandidate reopen | idem | **OK** | `b3_candidate_durable` |
| B3 bail 2 workers ; abort public ; pas de double clôture | acquire/heartbeat/abort | idem | **OK** | `b3_lease_abort` |
| B3 indéterminé avant réécriture | tooled_candidate effect_status | idem | **OK** | `b3_indeterminate_before_rewrite` |
| B3 politique effets partiels formalisée | system prompt | idem | **OK** | `b3_partial_effect_policy` |
| Pureté `project/` | F0 | `tests/f0/test_contracts_purity.nim` | **OK** | |
| Non-régression M9 Lot2 / T1–T3 / check_runner / agent_builder_safety | suites existantes | commandes ci-dessous | **OK** | |

## Commandes / résultats observés

```text
nim c -r … tests/project/test_m10_lotb_tooled_coder.nim → M10_LOTB_TOOLED_CODER_OK
nim c -r … tests/f0/test_contracts_purity.nim → test_contracts_purity: ok
nim c -r … tests/project/test_m9_lot2_tooled_coder.nim → M9_LOT2_TOOLED_CODER_OK
nim c -r … tests/project/test_witnesses_t1_t2_t3.nim → WITNESSES_GREEN
nim c -r … tests/project/test_check_runner.nim → test_check_runner: ok
nim c -r … tests/service/test_agent_builder_safety.nim → ok
```

## Limites / non qualifié

| Item | Statut |
| :--- | :--- |
| Réseau fermé via `unshare -n` | **soft-skip** si user-netns indisponible dans l’environnement ; strip secrets + timeout restent durs |
| Compteur POST HTTP réel (MockOpenAiServer) pour tooled tool_calls | **non qualifié** en E2E HTTP — observateur indépendant = CountingBroker / `broker_sends` (même autorité BrokerPort) ; Mock serveur déjà utilisé ailleurs pour plan/ask |
| Kill OS mid-edit puis reprise interface publique bout-en-bout CLI | **partiel** — identité candidat + reconcile_attempt + leases atomiques couverts ; scénario SIGKILL processus CLI reporté comme antériorité M2a (`test_atomic_step_attribution`) hors tooled |
| Lots C/D | hors lot |
| Campagne fournisseur payée | non lancée |

## Correctifs CI (PR #31 / offline-suites)

### 1. `b2_ceiling_blocks` / `max_sends` — **régression prod** (pas un flake)

Cause : `attempt_id` basé sur `epochTime()*1000` collisionnait en back-to-back ; `reserve` idempotent rouvrait une tentative déjà `settled` et contournait `max_sends=1`.  
Fix : ids uniques (`getMonoTime` + `Atomic`) + refus de `reserve` si état terminal. Stress local ×8 : OK. Lot B unit vert en CI après ce fix.

### 2. `E2E-T4-FA1-002` Go — **régression Lot B** (pas un flake)

Repro locale tip `fe2bca8` : même message CI (`verify_failed`, `main.go` / `main_test.go` absents).  
Bisect : restaurer `check_runner` de main → PASS ; `closeNetwork` seul → PASS ; `stripDangerEnv=true` + `sanitizeTreeDir` sur `ckCommand` → FAIL.  
Cause : Lot B a appliqué le sanitizer d’**oracle** (`stripDangerEnv`) aux checks commande courants — PATH/HOME/toolchain cassés pour `go test` / `node` → vérif échoue → arbre non promu.  
Fix : `ckCommand` garde strip **secrets** (déjà inconditionnel dans `runProcessCaptured`) + `closeNetwork=true` ; `stripDangerEnv` reste réservé aux oracles.  
Preuve locale : `E2E-T4-FA1-002` / `E2E-T4-FA1-001` PASS ; `M10_LOTB_TOOLED_CODER_OK` (isolation secrets OK).

## SHA

| Ref | SHA |
| :--- | :--- |
| Base main | `59a68d5b33b38a6ed797ed705da439594bcd55b4` |
| Tip testé | `532eb0994492fb25083ade9c496f493175de8564` |
| NimAgentLibrary | `2c8972af2daab88616e9e2a824a171e227248229` |
| nimgraph | `ea802b771f04369fd9227ddc15984e25f15f5a81` |
