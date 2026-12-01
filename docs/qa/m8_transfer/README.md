# M8 Lot F — Transfer qualification kit

Gel (avant révélation / série) :

- `source_sha` : voir `IDENTITY_M8_LOTF.txt` (tip `main` ~`b51e4d1` + branche `cursor/m8-lotF-transfer`)
- Empreintes : `FINGERPRINTS_M8_LOTF.txt`
- Binaires gelés runtime : `/tmp/m8_transfer/gel/`

Oracles **externes** (jamais dans le cwd builder) :

- M7 A/B : `docs/qa/m7_transfer/oracles/mission_{a,b}/` → `/tmp/m8_transfer/eval/mission_{a,b}/`
- M8 C (JS inconnu) : `docs/qa/m8_transfer/oracles/mission_c/` → `/tmp/m8_transfer/eval/mission_c/`

Lancer (nécessite `GEMINI_API_KEY`) :

```bash
export PATH="$HOME/.cache/toolchains/nim-2.4.2/bin:$PATH"
export NF_TOOLCHAIN_ROOT="$HOME/.cache/toolchains"
export TRANSFER_ROOT=/tmp/m8_transfer
export NIMFACTORY_MODEL=gemini-3.8-flash
export NIMFACTORY_ALLOW_NETWORK=1
bash scripts/m8_transfer_run.sh
bash scripts/m8_transfer_human_gate.sh
```

Reçu attendu : `docs/deliveries/M8_TRANSFER.md`  
Tag `v0.2.0` : **propriétaire uniquement** (noter le SHA).
