# M10 D2 paid — brief gelé gpt-4.1 (avant première dépense)

Date UTC gel: 20261203T154028Z
SHA code: 64168a097abbf749fe6bf159e3053cbeb561bbea (main post PR #34)
Pins: NimAgent 2c8972af… / nimgraph ea802b77…
Provider: openai
Model: gpt-4.1 (PlannedApiModel) — préflight /v1/models OK
Référence mission/oracles/holdout: stamp 20261203T142417Z (mêmes fichiers, mêmes SHA)
Plafond cumulé enveloppe: 4,00 EUR = 4_000_000 micro-USD
Déjà dépensé (gpt-4o-mini + terra): ≈ 48002 micro-USD / 0,048 EUR
Reste alloué cette passe: ≈ 3,951998 EUR
NF_PROJECT_ROUTE: api (point d'entrée public CLI)
PR #35 terra max_completion_tokens: non requis pour gpt-4.1 (non dépendant)

## Mission (identique stamp 20261203T142417Z)

Forme Lot C (CLI de synthèse JSON) réduite :
Créer un programme Python `synth.py` à la racine du dépôt candidat tel que :

```text
python3 synth.py <fichier_texte>
```

écrive **exactement une ligne** JSON sur stdout :

```json
{"words": <int>, "chars": <int>}
```

où `words` = nombre de mots séparés par blancs, `chars` = nombre de caractères du fichier (y compris espaces/newlines).
Exit code 0. Pas d'autre sortie sur stdout.

## Tracks (même brief / même seed / mêmes oracles / mêmes plafonds)

- A — `coder_mode=json_patch` (chemin historique ChangeSet)
- B — `coder_mode=tooled` + préparation déterministe (recette typée attach/publish)
- C — même base que B ; spécialiste RO seulement si ambiguïté réelle déclenchée ; sinon constater non-déclenchement

## Interdits

preload résultat, écriture banc dans l'arbre, inject SQLite, faux Studio, forcer statut, inject route.
