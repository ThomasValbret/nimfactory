# M7 Lot 4 — Transfer qualification kit

Gel (avant révélation des objectifs) :

- `source_sha` : voir `IDENTITY.txt` (`75cd2fcc…`)
- Empreintes : `FINGERPRINTS.txt`
- Binaires gelés runtime : `/tmp/m7_transfer/gel/` (reconstruire avec `nimble build` puis recopier si absents)

Oracles **externes** (jamais dans le cwd builder) : `oracles/mission_{a,b}/oracle_assert.py`

Lancer (nécessite `GEMINI_API_KEY` injectée au **démarrage** de l’agent) :

```bash
export NIMFACTORY_MODEL=gemini-3.8-flash
export NIMFACTORY_ALLOW_NETWORK=1
# rebuild gel if needed, then:
bash scripts/m7_transfer_run.sh
```

Reçu attendu : `docs/deliveries/M7_TRANSFER.md`
