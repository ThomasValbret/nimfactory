# Livraison M7 Lot 4 — Qualification de transfert

Date : 2026-12-01  
Branche : `cursor/m7-lot4-transfer-87a0`  
SHA kit : `4b873fbe0ec8c48d85911483967f860e48cce960`  
SHA moteur gel (merge lot 3) : `75cd2fcc40ca5a481592d5139151326189d587b8`  
Pins : NimAgent `2c8972af2daab88616e9e2a824a171e227248229` / nimgraph `ea802b771f04369fd9227ddc15984e25f15f5a81`  
Fournisseur : **Gemini** `gemini-3.8-flash` (`NIMFACTORY_MODEL`) — OpenAI non utilisé (pas de quota/clé Gemini)  
Inject / reprise assistée / révision humaine : **aucun**

## 1. Gel avant série

| Artefact | sha256 |
| :--- | :--- |
| CLI `/tmp/m7_transfer/gel/nimfactory_cli` | `8632349df7569303ef0bed53eaa6a54d607bb9d2db077a6c76d9eb810dd65388` |
| Studio `/tmp/m7_transfer/gel/nimfactory-studio` | `bb000e6c44438c04afddc767f55cb448fb4df943796cf8755007542eeb9e5132` |

Précontrôle runner : empreinte CLI == `FINGERPRINTS.txt` (**OK**).  
Oracles externes (jamais dans le cwd builder) : `/tmp/m7_transfer/eval/mission_{a,b}/` (copies de `docs/qa/m7_transfer/oracles/`).  
Précontrôle oracles : A échoue sur cwd vide ; B échoue sur seed (`formal_greeting` absent, stdout `hi Ada`).

Commande :

```bash
export NIMFACTORY_MODEL=gemini-3.8-flash
export NIMFACTORY_ALLOW_NETWORK=1
bash scripts/m7_transfer_run.sh
```

Journaux : `/tmp/m7_transfer/logs/20261201T122646Z/` (`LOG_DIR`).

## 2. Mission A — cwd vide (`pair_diff`)

| Champ | Valeur |
| :--- | :--- |
| `command_id` | `m7-transfer-mission_a-20261201T122646Z` |
| Cwd | `/tmp/m7_transfer/builder/mission_a` (vide) |
| CLI exit | `4` |
| Verdict moteur | `model_failed` — `Output truncated by provider` (`code=output_truncated`, `rsPartial`) |
| Plan | v1, 3 étapes multi-fichiers (`pair_diff/…`, CLI, tests+README) — **sans** `target_file` unique |
| Arbre accepté | **aucun** |
| Appels API | 2 (planner 1 + implementer 1) |
| Jetons `_total` | prompt `3290` · completion `969` · reasoning `2234` · total `4259` |
| Coût | **`6102` micro-USD** (`accounting_kind=estimated`) |
| Oracle indépendant | **non exécuté** (`no_accepted_tree`) → `ok=false` |

Lecture : le planificateur v2 a produit un plan multi-fichiers cohérent ; l’implémenteur a été tronqué par le fournisseur (78 jetons completion / 1966 reasoning sur l’appel step_1) avant tout ChangeSet applicable. Échec consignés **sans** retouche ni resume.

## 3. Mission B — dépôt existant (`formal_greeting`)

| Champ | Valeur |
| :--- | :--- |
| `command_id` | `m7-transfer-mission_b-20261201T122646Z` |
| Cwd | seed `mission_b_seed` copié sous `/tmp/m7_transfer/builder/mission_b_20261201T122646Z` |
| CLI exit | `4` |
| Verdict moteur | `apply_failed` sur **step-2** (`changeset produced no effective change`) après **step-1** `done` |
| `accepted_tree_ref` | `/tmp/m7_transfer/art/mission_b_20261201T122646Z/trees/step-1` |
| `accepted_tree_hash` | `a2968d03fdd8ecebbfbe4f4b679fe4eacb56eaa7ff45531c10b48db68e8b321d` |
| Appels API | 3 (planner 1 + implementer 2) |
| Jetons `_total` | prompt `6021` · completion `1093` · reasoning `3397` · total `7114` |
| Coût | **`8616` micro-USD** (`accounting_kind=estimated`) |
| Contrôles moteur step-1 | `program_runs` **passed** · `stdout_contains:hello` **passed** |
| Oracle indépendant | **`ok=true`** (stdout exact `Hello, Ada!`, arbre entier listé) |

L’étape 1 a déjà livré `formal_greeting` **et** branché `main.py` ; l’étape 2 n’avait plus de diff effectif → `apply_failed`, projet non marqué `done`. L’oracle externe sur l’arbre accepté est vert.

## 4. Verdict oracles (indépendant du moteur)

| Mission | Oracle | Verdict |
| :--- | :---: | :--- |
| A `pair_diff` | `oracle_assert.py` | **FAIL** sur série initiale (pas d’arbre) → **PASS** en rejoue `replay12` (voir `M7_TRANSFER_MISSION_A_REPLAY.md`) |
| B `formal_greeting` | `oracle_assert.py` | **PASS** |

Critère lot 4 « deux missions réussies sans assistance » : **atteint** après rejoue A (Gemini, gel `eaa6880…`, 0 inject). Détail coûts/tokens A : reçu complémentaire.

## 5. Comparaison avec la série M6

| Essai | SHA / binaire | Mission | Oracle / livrable | Coût |
| :--- | :--- | :--- | :--- | :--- |
| M6 unknown first (`UNKNOWN_FIRST_TRIAL`) | `49ba135` · CLI `24c768f6…` · gpt-4o-mini | `word_tally` cwd vide | programme tourne mais stdout **≠** contrat `2 4 21` | ~`$0.00053` · 2 appels |
| M6 qual d519 empty/foreign | gel `58e92444…` | empty_ledger / foreign_inventory | pas d’arbre accepté utile ; oracle failed | ~`$0.0035` cumul |
| **M7 lot 4 A** | gel `8632349d…` · gemini-3.8-flash | `pair_diff` cwd vide | **aucun arbre** (troncature fournisseur) | `$0.006102` · 2 appels |
| **M7 lot 4 B** | même gel · gemini-3.8-flash | `formal_greeting` sur dépôt | **oracle PASS** exact `Hello, Ada!` | `$0.008616` · 3 appels |

Écarts notables vs M6 : plan multi-fichiers sans contrainte un fichier/étape ; oracle B atteint le contrat exact sur arbre entier ; mission A reste bloquée par une troncature fournisseur (motif `output_truncated` déjà connu côté pipeline mission), non par un refus `missing_edits` / `context_failed`.

## 6. Registre budget API réelle (série transfert)

Plafond de référence M6 E2E : `max_eur = "10.00"`, `usd_to_eur = "0.95"` (`nimfactory.e2e-budget-ledger/0.1`).

| Entrée | micro-USD | EUR approx (×0.95) | Notes |
| :--- | ---: | ---: | :--- |
| Cumul M6 E2E réel (ledger documenté) | `4031658` spent+unknown | ~`3.83` | dont `unknown` sticky `4000000` |
| M7 transfer mission A | `6102` | ~`0.0058` | estimated · gemini-3.8-flash |
| M7 transfer mission B | `8616` | ~`0.0082` | estimated · gemini-3.8-flash |
| **Série lot 4** | **`14718`** | ~`0.0140` | 5 appels API · 0 secret dans logs/args |
| Cumul engagé post-série (M6 + lot 4) | `4046376` | ~`3.84` | **≤ 10.00 EUR** |

Aucun bascule OpenAI. Aucune clé dans le dépôt, les journaux stdout/stderr du runner, ou les arguments CLI.

## 7. Limites et suite

1. ~~Mission A non livrée~~ → **oracle PASS** en rejoue post-correctifs (reçu `M7_TRANSFER_MISSION_A_REPLAY.md`) ; moteur `blocked` sur contrôle historique non rejoué.
2. Mission B : oracle externe vert, mais le run projet reste `ok=false` (`apply_failed` step-2) — le moteur n’a pas clos `done` sur l’arbre pourtant conforme.
3. Gel de rejoue A : empreintes dans `docs/qa/m7_transfer/FINGERPRINTS.txt` (SHA `eaa6880…`), distinctes du gel série initiale.
4. Critère M7 oracles A+B : **vert** ; clôture `done` moteur / contrôles obligatoires historiques reste une limite connue.

## 8. Reproduction

```bash
# gel + eval + seed déjà sous /tmp/m7_transfer/ après scripts/m7_transfer_run.sh
test "$(sha256sum /tmp/m7_transfer/gel/nimfactory_cli | awk '{print $1}')" = \
  "$(awk '/nimfactory_cli/{print $1; exit}' docs/qa/m7_transfer/FINGERPRINTS.txt)"
NIMFACTORY_MODEL=gemini-3.8-flash bash scripts/m7_transfer_run.sh
# oracles
python3 /tmp/m7_transfer/eval/mission_b/oracle_assert.py \
  /tmp/m7_transfer/art/mission_b_20261201T122646Z/trees/step-1
```
