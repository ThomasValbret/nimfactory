<img src="https://raw.githubusercontent.com/ThomasValbret/ThomasValbret/4230ac3aebfb220a2c186a7b709fa870a9024b19/images/nimfactory.webp" width="100%" alt="Une ligne de montage transforme des plans en ordinateurs">

# NimFactory

[Build et tests](#build-et-tests) · [Studio](#studio) · [Campagnes](#campagnes-de-qualification)

NimFactory conduit un projet logiciel de la demande en langage naturel jusqu'au
livrable exécutable (plan, agents, implémentation, vérification, révision,
livraison), dans plusieurs langages. Deux surfaces partagent le même moteur :

- **Builder** — enchaînement autonome borné par des critères d'acceptation
  vérifiés (preuve avant verdict).
- **Studio** — IDE de contrôle de workflow (pause, révision de plan, reprise,
  comparaison), projection des mêmes commandes et reçus que la CLI.

Contrainte transverse : économie de tokens préparée et mesurée, jamais alléguée.

## Toolchain

- Nim **≥ 2.4.0**, Nimble (vérifié : Linux x86_64, Nim 2.4.0, GCC 13.3.0).
- Dépendances amont **épinglées en lecture seule** sous `vendor/` (ne pas
  modifier). Pins consignés dans [`SOURCE_REVISION`](SOURCE_REVISION) :

| Dépendance | Tag | SHA |
| :--- | :--- | :--- |
| [NimAgentLibrary](https://github.com/ThomasValbret/NimAgentLibrary) | `0.5.1` | `7c8ce9233034fec7aa9743d30cd2a341a764c23a` |
| [nimgraph](https://github.com/ThomasValbret/nimgraph) | `v0.2.2` | `ea802b771f04369fd9227ddc15984e25f15f5a81` |

Installer les pins locaux :

```bash
nimble setup   # ou : bash scripts/fetch_sdk.sh
```

`config.nims` pointe vers `vendor/NimAgentLibrary/src` et `vendor/nimgraph/src`.

## Build et tests

```bash
nimble build      # binaires CLI + Studio
nimble testf0     # contrats F0
nimble test       # suite hors ligne (Wave A + vecteurs d'acceptation)
nimble studio     # serveur Studio + client navigateur embarqué
```

Équivalents utiles :

```bash
bash scripts/test_wave_a.sh
# Après build : suite E2E hors ligne (voir CI)
# build/run_e2e --verify-coverage --strict-binaries
```

Aucune clé fournisseur n'est requise pour la suite hors ligne. Tout test payant
(API réelle) exige une enveloppe explicite du propriétaire.

## Studio

Le Studio ouvre un projet créé par la CLI. Serveur natif et client navigateur
sont en Nim ; le binaire embarque ses ressources. SQLite système est requis à
l'exécution. La projection Studio ne calcule jamais un verdict.

```bash
nimble studio
# ou binaire build/nimfactory-studio avec --store / --project-id / --port …
```

CLI et Studio partagent les mêmes commandes métier (`project snapshot`,
`revise`, etc.).

## Fournisseurs, modèles et tarifs

Le catalogue distingue le fournisseur, son endpoint et le protocole d'appel.
Ollama Cloud possède un preset dédié ; les services compatibles OpenAI peuvent
être sélectionnés par leur identité ou par un endpoint explicite.

```bash
build/nimfactory_cli providers list
build/nimfactory_cli providers refresh --provider ollama-cloud
build/nimfactory_cli providers inspect --provider ollama-cloud
```

Ces commandes lisent des métadonnées et ne lancent aucune inférence.
`refresh` enregistre `./.nimfactory/provider-catalog.json` ; le moteur et
l'onglet **Fournisseurs** de Studio consultent le même catalogue. Les prix
inconnus ou périmés restent inconnus. La disponibilité des méthodes automatiques
et la configuration des clés par fournisseur sont détaillées dans
[docs/PROVIDERS.md](docs/PROVIDERS.md).

## Campagnes de qualification

La CLI native exécute une matrice de configurations fournisseur et de missions
avec préqualification, oracle externe, traces et budget partagés avec le moteur.
Tous les presets du registre sont sélectionnables ; une sélection ne vaut pas
homologation du modèle. Le mode strict est le défaut.

```bash
build/nimfactory_cli campaign version
build/nimfactory_cli campaign prepare --input campagne.json --out ./campagne-resultats
build/nimfactory_cli campaign inspect --out ./campagne-resultats
```

Ces trois commandes n'envoient aucune inférence. `campaign run` exige le SHA
autorisé ; une cible sans attestation locale exige aussi `--allow-paid` et une
enveloppe explicite. Voir [docs/CAMPAIGNS.md](docs/CAMPAIGNS.md) pour le manifeste,
les commandes d'exécution, les preuves et la reprise sans rejeu d'une issue inconnue.

Pour évaluer la destination Git effectivement livrée, utiliser
`verify_delivery` et le [protocole du lot 4](docs/CAMPAIGNS.md#protocole-réservé-du-lot-4).
Le [rapport du banc](docs/deliveries/LOT4_GENERALIST_2026-12-25.md) décrit les
contrôles hors ligne et deux diagnostics locaux. La qualification des trois
missions avec un modèle représentatif reste à faire.

## Documents

- [AGENTS.md](AGENTS.md) — cadre agents et invariants
- [docs/WORKING_DOCUMENT.md](docs/WORKING_DOCUMENT.md) — document de travail
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
- [docs/PROVIDERS.md](docs/PROVIDERS.md) — modèles, prix, sources et limites
- [docs/CAMPAIGNS.md](docs/CAMPAIGNS.md) — campagnes natives, préqualification et reprise
- [docs/deliveries/](docs/deliveries/) — reçus de livraison

## État

Mandat **M7** clos sur `main` (`251955d`) : pins ci-dessus figés ; oracles de
transfert A+B **PASS** (critère lot 4). Voir
[docs/deliveries/M7_TRANSFER.md](docs/deliveries/M7_TRANSFER.md).

Capacités M0–M6 conservées. Limites connues consignées dans `AGENTS.md`
(ex. E2E navigateur headless absent → `SKIP_BROWSER_MISSING` ; clôture `done`
moteur pouvant rester `blocked` malgré oracle vert).

## Licence

NimFactory est sous [Apache License 2.0](LICENSE) (`nimfactory.nimble` :
`license = "Apache-2.0"`). Les dépendances sous `vendor/` conservent leurs
licences propres (`SOURCE_REVISION`). La source NimAgentLibrary est privée
provisoirement côté publication du produit ; le pin local reste la référence
de build.
