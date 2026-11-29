# M0 — Carnet de base et amorçage hors ligne (`env_bootstrap`)

Date : 2026-11-28  
SHA source de référence (`HEAD`) : `72dbd5ba6943f9b6d2dc82396ef280900904995a`  
Licence dépôt : `Apache-2.0` (`nimfactory.nimble`)  
Appels LLM payants durant M0 : **0** (suite 100 % hors ligne)

---

## 1. Chaînes d'outils open-source installées (`/home/nimFactory/.cache/toolchains/`)

Script d'environnement : `scripts/env_toolchains.sh` (ajoute les chaînes au `PATH` et configure `NIMBLE_DIR=/home/nimFactory/.cache/nimble` lorsque `$HOME` est en lecture seule dans le bac à sable).

| Outil / Langage | Version vérifiée | Licence | Emplacement |
| --- | --- | --- | --- |
| Nim | `Nim Compiler Version 2.4.2 [Linux: amd64]` (`b27dcb4f70883978e984e427cc24b64eeb7c875f`) | MIT | `/home/nimFactory/.cache/toolchains/nim-2.4.2/bin/nim` |
| Nimble | `nimble v0.26.2` | BSD-3-Clause | `/home/nimFactory/.cache/toolchains/nim-2.4.2/bin/nimble` |
| GCC | `gcc (Debian 16.2.0-1) 16.2.0` | GPL-3.0-or-later | `/usr/bin/gcc` |
| Python 3 | `Python 3.14.7` | PSF-2.0 | `/usr/bin/python3` |
| Go | `go version go1.27.4 linux/amd64` | BSD-3-Clause | `/home/nimFactory/.cache/toolchains/go/bin/go` |
| Node.js / npm | `v26.13.1` / `11.20.0` | MIT / Artistic-2.0 | `/home/nimFactory/.cache/toolchains/node/bin/{node,npm}` |
| SQLite CLI | `3.53.4` (`bf7c7f30031888f4e796e429ab3978879485813aaca6f641c7b33e4e0945alt1`) | Domaine public | `/home/nimFactory/.cache/toolchains/sysroot/usr/bin/sqlite3` |

---

## 2. Dépendances épinglées en lecture seule (`SOURCE_REVISION`)

Les deux dépôts tiers sont clonés dans `vendor/` en checkout détaché, strictement en lecture seule (`git status --porcelain` vide) :

| Dépôt | URL amont | SHA épinglé | Licence | Chemin local |
| --- | --- | --- | --- | --- |
| `NimAgentLibrary` | `https://github.com/ThomasValbret/NimAgentLibrary.git` | `bf22665ece77d7149dbe61df959a6024bf6b26f3` | `Apache-2.0` | `vendor/NimAgentLibrary` |
| `nimgraph` | `https://github.com/ThomasValbret/nimgraph.git` | `436d079f1a172d6732a9be5f2cf93b32d309e608` | `MIT` | `vendor/nimgraph` |

Note de conformité (R3 / F-02) : le commit amont `4ff0a71` de `NimAgentLibrary` porte une licence propriétaire (`Proprietary`) et est donc explicitement écarté au profit de `bf22665ece77d7149dbe61df959a6024bf6b26f3` (`Apache-2.0`).

---

## 3. Hygiène sécurité et licence

- `.keys` est présent dans `.gitignore` (ligne 46 : `.keys`), non suivi par Git (`git ls-files .keys` vide), et jamais lu ni exposé.
- `nimfactory.nimble` conserve `license = "Apache-2.0"`.
- Audit automatisé (`tests/e2e/lib/security_checks.py`) :
  - `SEC-KEYS-01 keys_gitignore_untracked_history`: `PASS`
  - `SEC-SDK-02 sdk_readonly_unmodified`: `PASS`
  - `SEC-OSS-03 oss_license_compliance`: `PASS`

---

## 4. Empreintes des binaires compilés (`nimble build`)

```text
f5103e4f588f4da5024e9db5b651aa9f8ab003f22b77dbba2d247ab297defc21  build/nimfactory_cli
cf0676f90401f0f34c6cf6674d166c12aed9c515c93f2c11b468a46dd8657c94  build/nimfactory-studio
db90a3b872ed4c2d44953de54189ebc0659727d5242316e2a4adfac5c4d08557  build/studio/client.js
```

---

## 5. Suites hors ligne et reproduction

Toutes les commandes ci-dessous s'exécutent dans le bac à sable après `source scripts/env_toolchains.sh` :

| Commande | Verdict | Sortie clé observée |
| --- | --- | --- |
| `source scripts/env_toolchains.sh && nimble build` | **OK** (exit 0) | `build/studio/client.js`, `build/nimfactory-studio`, `build/nimfactory_cli` générés |
| `source scripts/env_toolchains.sh && nimble test` | **OK** (exit 0) | `WAVE_A_TESTS_OK count=14 sdk=bf22665ece77d7149dbe61df959a6024bf6b26f3 pin_verified=yes` |
| `source scripts/env_toolchains.sh && nimble testf0` | **OK** (exit 0) | `test_contracts: ok`, `test_message_roundtrip: ok`, `test_message_codec_fidelity: ok`, `test_fixture_consumers: ok`, `test_validation_strict: ok` |
| `source scripts/env_toolchains.sh && bash scripts/test_wave_b_m1.sh` | **OK** (exit 0) | `WAVE_B_M1_OK count=8 sdk=bf22665ece77d7149dbe61df959a6024bf6b26f3 pin_verified=yes` (`M1_RESUME_RECIPE_OK`, `M1_PIPE_BACKPRESSURE_CLI_OK`, `M1_RESUME3_REGRESSION_OK`) |
| `source scripts/env_toolchains.sh && nim c -r tests/project/test_loan_adapter.nim` | **OK** (exit 0) | 5/5 cas `[OK]` (`comment-only`, `HTTP 200 without SQLite mutation`, `aborted transaction`, `CURRENT_DATE`, `initial correct patch`) |
| `python3 -m unittest tests.project.test_loan_oracle -v` | **OK** (exit 0) | `Ran 1 test in 6.318s — OK` |

---

## 6. Vecteurs rouges T1 / T2 / T3 (`tests/project/test_witnesses_t1_t2_t3.nim`)

Ce test permanent reproduit les trois défauts actifs de la pointe M0 (`72dbd5b`). Sur M0, il **doit échouer** (code de sortie `1`), matérialisant la cible rouge-vers-vert du jalon M1 (`F-05`) :

```bash
source scripts/env_toolchains.sh
nim c -r --hints:off --warnings:off tests/project/test_witnesses_t1_t2_t3.nim
```

Sortie exacte observée (exit code `1`) :

```text
[RED T1] comment-only code falsely accepted: csvHelpersPresent=true verifyGenericProgram.ok=true msg=exit=0 stdout=
[RED T2] HTTP 200 / non-empty stdout accepted without Expectation/ckOracle: ok=true msg=rule=contains expected= observed=HTTP 200 OK comparison=contains_nonempty
[RED T3] SqliteRunStore committed verdict=done without finalTree or executed checks
WITNESSES_RED count=3 failed=@["T1", "T2", "T3"]
```

---

## 7. Écarts documentaires constatés (`WORKING_DOCUMENT.md` §11)

- `WORKING_DOCUMENT.md` §11 mentionne `/opt/NimAgentLibrary` et `4ff0a71` : dans cet environnement, `/opt/NimAgentLibrary` est absent et `4ff0a71` est sous licence `Proprietary`. Conformément à l'exigence R3 (100 % code libre), `vendor/NimAgentLibrary` est épinglé sur `bf22665ece77d7149dbe61df959a6024bf6b26f3` (`Apache-2.0`) et `nimble.paths`, `scripts/build_studio.nims`, `scripts/fetch_sdk.sh`, `scripts/e2e_project_run.sh` et `nimfactory.nimble` ont été mis à jour pour pointer vers `vendor/NimAgentLibrary/src`.
- `WORKING_DOCUMENT.md` §10.1 évoque une demande de changement de licence : `nimfactory.nimble` reste sous `Apache-2.0`.
