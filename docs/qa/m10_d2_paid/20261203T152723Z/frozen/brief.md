# M10 D2 paid — brief gelé (avant première dépense)

Date UTC gel: see stamp dir
SHA code: 38eed22e3d1717e23238b1c851ee5e8f4551bf1e
Pins: NimAgent 2c8972af… / nimgraph ea802b77…
Provider: openai (Gemini key absente sur hôte ; binding M6 Gemini indisponible)
Model: gpt-6.1-terra (OpenAI; reasoning effort medium = défaut documenté; demandé « terra reflexion medium »)
Plafond enveloppe cumulée: 4,00 EUR = 4_000_000 micro-USD (prior gpt-4o-mini ≈16806 µUSD + probe terra ≈37 µUSD)
NF_PROJECT_ROUTE: api (point d'entrée public CLI)

## Mission (adaptée sous 4 EUR)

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

## Correction oracle (avant reprise B/C)
- sample chars: 23 (pas 21); holdout chars: 14 (pas 15)
- recipe oracle cmd=[] (moteur fournit la cible)
- reprise B/C hors arbre git factory (évite pollution git worktree parent)
