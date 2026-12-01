# Livraison M7 Lot 1 — Bascule des pins figés et hygiène

Date : 2026-12-01  
Branche : `cursor/m7-engine-lots-87a0`  
Base M6 de référence : `84249cd` (`docs/deliveries/M6_FINAL_DELIVERY.md`)  
Tip de départ : `92771db` (`main`)

## Pins figés (lecture seule)

| Dépendance | Tag | SHA | Statut vendor |
| :--- | :--- | :--- | :--- |
| `NimAgentLibrary` | `v0.3.0` | `2c8972af2daab88616e9e2a824a171e227248229` | `git status --porcelain` vide |
| `nimgraph` | `v0.2.2` | `ea802b771f04369fd9227ddc15984e25f15f5a81` | `git status --porcelain` vide |

Mises à jour : `SOURCE_REVISION`, `scripts/fetch_sdk.sh`, `scripts/test_wave_a.sh`, `scripts/test_wave_b_m1.sh`, `scripts/m1_*.sh`, commentaire `nimfactory.nimble`.

## Fidélité codec Message

- Sur le pin figé `2c8972af`, `protocol` / `parts` / `counterPresence` sont déjà présents.
- `tests/f0/test_message_codec_fidelity.nim` : le skip informatif (`linked nimagent lacks…`) est **retiré** ; la présence des champs est exigée (`doAssert hasExtendedMessage`) et la ronde factory + baseline SDK **passe** (`ok`).
- Correctif amont fusionné : PR NimAgentLibrary [#65](https://github.com/ThomasValbret/NimAgentLibrary/pull/65) → `f980ca260f15acb366446fc750511e414790bf87` (implémenter / verrouillage additif, vecteurs JSON + registre).
- **Divergence ouverte (non bloquante)** : les vecteurs JSON amont et le registre du lot #65 ne sont **pas** dans le pin figé M7 `2c8972af` (v0.3.0). Re-pin optionnel sur `f980ca26` non exigé par le mandat ; la porte d’acceptation locale reste la sonde de fidélité ci-dessus.

## Adaptateurs / divergences nommées

| Id | Constat | Action |
| :--- | :--- | :--- |
| `D-CODEC-VECTORS` | Vecteurs JSON amont absents du pin `2c8972af` | Consigné ; pas de contournement ; pin conservé |
| `D-DEFAULT-GEMINI` | `DefaultGeminiModel` était `gemini-2.5-flash` alors que l’hôte / live exige `gemini-3.8-flash` | Aligné sur `gemini-3.8-flash` (`mission/provider.nim`, repli broker, fallback E2E) ; tests de prix nomment encore explicitement un modèle |

Aucune divergence d’adaptateur M6 → contrats figés n’a forcé de correctif hors modèle / fidélité : CLI + Studio compilent contre les nouveaux pins.

## CI hors ligne

Ajout `.github/workflows/ci.yml` : contrats purs, install des vendors pinés, `nimble testf0`, Wave A, Wave B M1, build CLI/Studio/`run_e2e`, self-test E2E, suite E2E hors ligne `--verify-coverage --strict-binaries`. Aucune clé, aucun appel fournisseur.

## Empreintes SHA-256 (artefacts compilés)

```text
09115164dad67341e22ca737942ca214997dad380a30f2490627e3ffde9576d8  build/nimfactory_cli
1f16b9450ebb153c54855d08fa2ecabec03815f81a04de32bed771e2196a3b26  build/nimfactory-studio
d7f8ddeabb6b729ccdeaaad73618c066cb3008e001c5afe2163d61736399d872  build/run_e2e
```

## Qualification exécutée

| Commande | Statut | Sortie clé |
| :--- | :---: | :--- |
| `nimble testf0` (après `nimble install` des vendors) | **OK** | 8/8 F0 (`test_message_codec_fidelity: ok`) |
| `bash scripts/test_wave_a.sh` | **OK** | `WAVE_A_TESTS_OK count=17 sdk=2c8972af… pin_verified=yes` |
| `bash scripts/test_wave_b_m1.sh` | **OK** | `WAVE_B_M1_OK count=10 sdk=2c8972af…` ; `WITNESSES_GREEN` |
| `tests/service/test_broker_gemini_pricing.nim` | **OK** | `test_broker_gemini_pricing: ok` |
| `build/run_e2e --self-test --json` | **OK** | `{"ok": true, "returncode": 0}` |
| `build/run_e2e --verify-coverage --strict-binaries --json --json-out build/e2e_offline_summary.json` | **OK** | `run_id=e2e_09579992d3`, `coverage.passed=true`, `PASS=98`, `SKIP_REAL_API_DISABLED=2`, `0 FAIL` |

## Limites

- Pas de campagne API réelle dans ce lot (budget inchangé ; hors périmètre lot 1).
- Vecteurs JSON amont post-`f980ca26` non consommés tant que le pin M7 reste `2c8972af`.
