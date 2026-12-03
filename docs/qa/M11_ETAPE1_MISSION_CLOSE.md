# M11 Étape 1 — Fermer la mission et préserver le candidat

Date : 2026-12-03  
Base : `6cf481724d8f9d909ab28f8f76109c4e2e312c19`  
Branche : `cursor/m11-etape1-mission-close-4028`  
Pins : NimAgent `2c8972af…` / nimgraph `ea802b77…` · Nim 2.4.2  
Offline uniquement (0 €).

## Périmètre réalisé

### 1.1 Contrat unique des contrôles
- Convention argv explicite `$NF_CANDIDATE_TREE` / `{candidate_tree}` (pas d’invention silencieuse d’arguments).
- Diagnostics classés : `config:` / `spawn:` / `timeout:` / `behavior:`.
- Échec de configuration sur verify typé → `next_action=fix_check_config`, **pas** de `revisePlanPending`.

### 1.2 Preuves et nœuds
- `files_likely` n’entre plus dans `criteriaForNode` (contexte codeur seulement).
- `collectControls` : prep typé → `prep_proof` / contexte legacy sans nil `attempt` (#37 préservé).
- `incompletePlanReason` ignore les `prep_proof` OK.
- Nœuds **verify** et **decision** typés : activations déterministes (0 POST / 0 outil mutateur).

### 1.3 Identité (partiel)
- `step_ceiling` : `next_action=revise_or_step` + rattache `acceptedTreeRef` depuis `tooledCandidate.candidate_root` si présent.
- Reçus verify/decision portent `accepted_tree_ref` / hash.

## Tableau tests

| ID | Interface | Scénario | Rouge initial | Résultat | Preuve |
| :--- | :--- | :--- | :--- | :--- | :--- |
| E1-TOK | UT | expand `$NF_CANDIDATE_TREE` | — | **VERT** | `test_m11_etape1_checks` |
| E1-ORA | UT CheckRunner | oracle sans root / avec token / input manquant / mauvais comportement | exit 2 campagne | **VERT** diagnostics distincts | idem |
| E1-PREP | UT collectControls | evidence:prep_pack → pas failed_legacy | failed_legacy audit | **VERT** `prep_proof` | idem |
| E1-FL | UT criteriaForNode | files_likely ≠ obligations | file_exists dans criteria | **VERT** | idem |
| E1-#37 | UT | nil attempt prep | SIGSEGV | **VERT** | `test_collect_controls_nil_attempt` |
| E1-T123 | témoins | T1/T2/T3 | — | **VERT** | `test_witnesses_t1_t2_t3` |
| E1-M10 | UT M10 A/B/C/D | lots | — | **VERT** | logs build |

## Commandes

```bash
export PATH=/root/.nimble/nimbinaries/nim-2.4.2/bin:$PATH
nim c -r --path:src --path:vendor/NimAgentLibrary/src --path:vendor/nimgraph/src \
  tests/project/test_m11_etape1_checks.nim
nim c -r … tests/project/test_collect_controls_nil_attempt.nim
nim c -r … tests/project/test_witnesses_t1_t2_t3.nim
```

## Limites restantes (→ étape 2+)

- Livraison auto cwd (`deliver_local` politique) = **étape 2**.
- Identité durable multi-révision / invalidation empreinte taille égale = à compléter en 1.3 suite si besoin.
- Fixture campagne `recipe.json` doit déclarer `cmd` avec `$NF_CANDIDATE_TREE` (convention) — pas de cas spécial `synth.py` dans le moteur.
- Scripts CSV shell toujours stale (étape 0).
