# Journal de préqualification M12-R6 — session du 2026-12-11

Opérateur : agent QA. Worktree dédié `/home/work/nimFactoryWork/tests/r6-engine` @ `2d93321` (main, PR #84), branche locale `qa/m12-r6-dedicated-ollama-url` (`0a0fe26`, voir §2). Sorties privées `tests/r6-out` (umask 077). Aucun secret dans ce document.

## 1. Gates L0 (réseau) — tous verts
| Gate | Résultat |
|---|---|
| CI Offline Qualification sur `2d93321` | completed / **success** |
| Modèle payé épinglé `gpt-4o-mini-2024-07-18` | disponible (GET /v1/models → 200) |
| EUR/USD (ECB Frankfurter) | 1,08 → **plafond all-in retenu 1,32** (marge TVA 20 % + ~2 % frais) |
| Self-test relay `--self-test` | **NF_R6_CAMPAIGN_GUARD_OK** (réservation 40 192 µUSD, refus modèle/n/tools/tier, relay 400/429) |
| Dry-run | 12 scénarios listés (4 préqual + 8 main), aucun appel |

## 2. Colocalisation Ollama (décision opérateur)
L'opérateur **vit sur Ollama cloud** (27 modèles `:cloud` sur le daemon systemd 11434) → interdiction de le toucher. Incident évité : un drop-in `OLLAMA_NO_CLOUD=1` posé puis **supprimé immédiatement** (daemon restauré, 27 cloud visibles).
Solution retenue : **second Ollama dédié** en parallèle — `127.0.0.1:11435`, `OLLAMA_NO_CLOUD=1` **sur ce processus seulement**, store partagé (blobs déjà téléchargés), home/logs isolés (`tests/ollama-r6/`, pid noté). Modèle : **`qwen3:8b`** (5,2 Go, tools natifs vérifiés : `tool_calls` correct, thinking séparé dans son champ, CPU ~27 s/réq). `qwen2.5:7b` téléchargé puis supprimé (obsolète, doublon).
**Modification du module (autorisée)** : `scripts/m12_campaign.py` + option `--ollama-url` (défaut `http://127.0.0.1:11434` **inchangé**), appliquée aux 2 points codés en dur (env du cas + check `/api/tags`). Commit local `0a0fe26`, 7 blocs, syntaxe vérifiée. Runner lancé avec `--ollama-url http://127.0.0.1:11435`.

## 3. RAM (avant lancement) — 22 Gi utilisés → 11 Gi
Tués sur ordre : 2 `agy remote-control serve` (nimblue **7,1 Gi / 47 threads** vs nimFactory 2,9 Gi / 20 threads → différentiel = charge interne, même binaire, même jour de démarrage 29 nov.) ; 6 `omp --model ollama/…:cloud`. Non touchés : `llmserve` Qwen3-Coder-30B (9,1 Gi, service), `omp` Talevyr (services lot74-qualif), ollama résident. **Aucun swap** sur la machine.

## 4. P0 (gratuit) — séquence du runner
| Étape | Résultat |
|---|---|
| 0 pins | VENDOR_PINS_OK (SDK `7c8ce92`, nimgraph `ea802b7`) |
| 1 qualification profils | OK, rapport écrit |
| 2 verrou strict | **PROFILE_LOCK_OK profiles=8** + 9 négatifs |
| 3 Wave A | **WAVE_A_TESTS_OK count=21** |
| 4 Wave B M1 | **56 bancs OK** puis **ÉCHEC `test_m10_lota_studio`** |

Première tentative avortée par un `build/` résiduel (mkdir sans exist_ok) → nettoyé, relance propre.

## 5. Diagnostic de l'échec Wave B — défaut réel, pas environnement
1. Symptôme : `chromium_exit=1`, 6 `pageerror: Cannot read properties of null (reading 'kind')`, `server_error_http: 400 / unsupported_command` sur l'action **`run`** du Studio (create/ask_plan/CLI replay/stale revision passent avant).
2. Fausse piste éliminée : driver Playwright Node manquant sur la machine (`/usr/share/nodejs/playwright/cli.js` absent, paquet Debian inexistant sur Kali) → réparé via `npm i -g playwright@1.55.0` + symlink `/usr/share/nodejs/playwright` + `playwright install chromium` (Chromium 140.0.7339.16). Le banc échoue **encore 2/2** après réparation → pas un flake.
3. **Contre-épreuve décisive** : même banc compilé sur `b2235d5` (même machine, même Chromium) → `[OK] HTTP create + ask_plan…`, `test_m10_lota_studio: ok`. Sur `2d93321` → `[FAILED]`. **Régression introduite entre b2235d5 et 2d93321** (46 commits R0b→R6), côté serveur Studio (`unsupported_command` sur `run`) + client JS (null.kind non géré).
4. Le banc soft-skippe en CI sans Playwright (`SKIP_CHROMIUM_MISSING`) → la CI verte sur `2d93321` **ne couvre pas** ce chemin UI ; ma campagne avait marqué L16 NOT_OBSERVABLE : le défaut est désormais observé localement.

## 6. État d'avancement de la préqual
- L0 ✓, L1 P0 : 4/5 étapes vertes, **bloqueur P0 : régression Studio `run` → `unsupported_command`** (le runner s'arrête : `blocker: offline step 4`).
- P00-crash, P01/P02 (Ollama), P03/P04 (OpenAI payant) : **non atteints** — zéro euro dépensé, aucune clé exposée.
- Sorties : `tests/r6-out/{offline-0..4.log, summary.json, probe}`, logs `tests/r6-runner.log`, `tests/ollama-r6/`.
- Worktree de comparaison `/tmp/nf-base-b2235d5` (banc base) — à retirer après analyse.

## 7. Suites
- Analyse précise du `unsupported_command` (payload du bouton `run` côté Studio vs route serveur) pour PR `fix/` ciblée ; la qualification doit être relancée après correction (nouveau SHA + CI).
- Le protocole interdit de modifier les tests pour les faire passer : la correction doit être côté moteur/client Studio, puis requalification complète.
- Ollama dédié 11435 à laisser tourner (ou à arrêter) selon décision ; le daemon cloud 11434 n'a jamais été coupé.

## 8. Autorisation opérateur (2026-12-11)
> « essaye de fixer : si c'est un branchement qui manque ou peu de chose, fixe le, note que tu as été autorisé dans ton journal, et continue, sinon récupère tout et envoie sur la branche de récupération »
Mandat : diagnostic + fix minimal **si trivial** (branchement manquant), sinon restitution sur `experimental`. Toute modification sera tracée ici (fichier, lignes, commit).

## 9. Fix appliqué (mandat §8) — tracé
**Défaut** : `src/nimfactory/studio/client.nim:597` — `statusStrip` lit `wf{"engine_verdict"}.kind` sans guard nil. `resetProjectContext` (l.365) fait `model = newJObject()` puis `render()` avant tout snapshot → `workflow`/`engine_verdict` null → `TypeError: Cannot read properties of null (reading 'kind')` (stack Chromium : `statusStrip → render → handleAction`). Les 4 autres accès `.kind` de la fonction étaient déjà gardés ; celui-ci manquait.
**Portée réelle** : code **identique sur b2235d5** (blame 84249cd, 29 nov.) — défaut client préexistant, pas une régression R6 ; visible uniquement avec Chromium (CI soft-skip → `SKIP_CHROMIUM_MISSING`). Ma campagne M12 avait marqué L16 NOT_OBSERVABLE : défaut désormais observé **et corrigé**.
**Fix** (1 ligne) : `if not ev.isNil and ev.kind == JObject and ev{"output_incorrect"}.getBool:`
**Preuve** : Studio rebuild, `test_m10_lota_studio` → `chromium_exit=0`, `page_errors: []`, `[OK] HTTP create + ask_plan; CLI replay; second same id; stale revision`. Aucune assertion de test modifiée.
Commit suivant sur `qa/m12-r6-dedicated-ollama-url` (worktree r6-engine). La préqual est relancée depuis P0 avec le binaire corrigé (le runner recompile le CLI depuis le worktree).

## 10. Progression après fix Studio + 2e ajustement runner (mandat §8)
- **P0 complet ✓** (`offline_ok: True`) : pins, profils, verrou (8), Wave A (21), **Wave B M1 OK (29)** — le banc Studio passe désormais dans la suite.
- **P00-crash ✓** : SIGKILL CLI sur mock bloqué → exit -9, 1 POST observé, 1 réservation non résolue, **audit refuse** (un crash n'est jamais audité propre). Aucune clé réelle, 0 €.
- **P01 ✗ (api_unavailable)** : POST Ollama timeout 120 s — qwen3:8b génère à 12,7 tok/s et consomme le budget en *thinking* caché (956 tokens générés, réponse utile non atteinte). Corps capturé : `think` absent du POST.
  Cause : le SDK n'émet `"think": false` **que si `reasoningEffort == "none"`** (`ollama.nim:159`). Levier moteur existant : `NIMFACTORY_REASONING_EFFORT=none` (même levier documenté en G6).
  **Ajustement runner (tracé)** : ajout de `NIMFACTORY_REASONING_EFFORT=none` **uniquement pour les cas Ollama** (commit suivant). Moteur non modifié.
- Tentative 1 archivée : `tests/r6-out-archive/attempt1-offline4-studio/`. Relance P01.

## 11. Note d'exploitation
Les suites Wave A/B réécrivent des fixtures suivies dans docs/qa/ (m1_resume*, m1_pipe*) ; le runner exige un worktree suivi propre AVANT le lancement → 'git checkout -- docs/qa/' avant chaque relance (artefacts de tests, aucun contenu unique).

## 12. P01 : 2e échec, cause = contention CPU (pas le modèle seul)
- `think:false` est désormais bien envoyé (corps capturé : `'think': False`) — le thinking n'est plus en cause.
- Temps mesurés sur l'instance dédiée : prompt ~2 900 tokens traités en ~30 s (0,54 à 15,6 s), puis génération à **12,6 tok/s** → ~900 tokens ≈ 70 s → total **> 120 s** (timeout fixe du broker, non modifiable sans toucher au moteur).
- **Cause de la lenteur : `ollama/llama-server` du daemon cloud (11434, root) à ~492 % CPU** pendant mes essais (génération pour un autre usage de la machine) → mon instance dédiée (11435) ne dispose que de ~3 cœurs sur 8. À charge cloud nulle, qwen3:8b répondrait en ~30–50 s.
- Options conformes (sans modifier le moteur ni le runner au-delà des mandats) : (a) relancer P01/P02 à un moment de faible charge cloud ; (b) utiliser un modèle local plus rapide (qwen3:4b ≈ 2,6 Go, ~25 tok/s CPU) ; (c) augmenter `num_thread` de l'instance dédiée (Ollama utilise par défaut tous les cœurs, il partage déjà). Aucun essai payant OpenAI n'a été fait à ce stade (0 €).

## 13. Diagnostic final de la lenteur (lecture /proc + benchmarks dédiés)
- CPU bien exploité : `system_info` = AVX512 / VBMI / VNNI / BF16 / REPACK tous à 1 (ma lecture tronquée initiale était une erreur de grep). llama.cpp 1.1.0-dev, Ollama 0.40.21.
- Machine = **VM KVM 8 vCPU** (hôte EPYC 9354P 32 cœurs) → vitesse pure de qwen3:8b (4,7 Go Q4_K_M) : prompt ~61 tok/s, génération ~13 tok/s. Keep-alive OK (reload 0 s après 1er chargement de 9 s).
- Les 492 % CPU vus à 13:18 = génération cloud sur le daemon 11434 (root), ponctuelle, pas une fuite. CPU 97 % idle hors de ces pics.
- Timeout broker **120 s fixe** (`provider.nim`, aucune variable d'env) — non modifiable sans toucher au moteur (interdit par le protocole).
- **Bench dédié (prompt ~1 660 tok + 300 générés)** : qwen3:8b = 50 s ; **qwen3:4b = 36 s** (prompt 106 tok/s, gen 18 tok/s). Pour le prompt planner ~2 900 tok : qwen3:8b dépassait 120 s en charge ; qwen3:4b tient ~55 s avec marge.
- **Décision** : modèle dédié R6 = **`qwen3:4b`** (2,6 Go, outils natifs, même famille). qwen3:8b conservé en local (pas supprimé : tu peux le vouloir). Relance de la préqual avec `--ollama-model qwen3:4b`.
- 6 clients CLI `ollama` root orphelins (21 h) repérés, non touchés.

## 14. P01 avec qwen3:4b — échec de compétence (format), pas d'infrastructure
- `plan_failed: invalid command_case: unexpected token` — admission R3a (R2a CheckSpec strict) **refuse avant publication** : qwen3:4b a émis `command_case:argv=['python3','greet.py','Alice']` (syntaxe python-like) au lieu de `command_case:{"schema":"nimfactory.command-case/0.1","argv":[...],"exit_code":0,...}`. 1 appel, 0 plan, 0 €. **Le garde-fou fonctionne exactement comme prévu.**
- Trace **réconciliée ✓** (`trace_ok: True`), route ✓, contre-épreuves négatives ✓, crash-probe ✓, P0 ✓ — toute la plomberie R6 est qualifiée ; seul le modèle local ne produit pas le format.
- Bench même-prompt planner (CPU idle) : **qwen3:8b = 94,6 s** pour 600 tok **sans plan complet** (dépasse 120 s en réel) ; **qwen3:4b = 43 s** plan complet mais format non strict.
- **Conclusion** : sur cette VM (8 vCPU, 13 tok/s en génération pour 8B), aucun des deux modèles locaux ne satisfait * simultanément * (a) format command_case strict et (b) timeout 120 s fixe. Ce n'est pas un défaut moteur ni de config. Options hors mandat : modèle local plus rapide ET plus capable (impossible ici), lever le timeout (modifier le moteur — interdit), ou faire P01/P02 sur une machine plus rapide. P03/P04 (OpenAI payant) non tentés : la préqual exige P01/P02 d'abord.
- 0 € dépensé sur toute la session.
