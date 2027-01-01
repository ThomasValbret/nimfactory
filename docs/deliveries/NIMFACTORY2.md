# NimFactory 2 · Reçu de livraison du 1er janvier 2027

Le moteur et Studio sont écrits en Nim. Le pilote a été construit et exercé sur Linux x86-64, Nim 2.4.2, avec Bubblewrap et GTK4. La cible dépend des bibliothèques Linux installées sur le poste. [Guide de lancement](../../README.md).

| Binaire | SHA-256 |
|---|---|
| `nf` | `5731337655fc442df10a017ab5a52a6e70bee6b046ab0d180c4004951b0bcb57` |
| `nfstudio` | `abdfd1124818d993eebd0150aad9ba5970a528b4b8eef2174ca9dff6072ef4a5` |

L'arbre Git de qualification `a4276395867f520a3ec5cd83776c1fd578c168c4` identifie les sources du candidat et le banc initial. Le reçu et les tests ajoutés en clôture se trouvent dans la copie de travail.

## Essais réels sur le candidat livré

| Mission | Résultat | Durée, s | Envois OpenAI | Étapes d’oracle réussies à la livraison |
|---|---|---:|---:|---:|
| Amendement vers les majuscules | Livré | 8.723 | 3 | 2 |
| Gestionnaire de tâches GTK4 | Livré | 67.934 | 6 | 8 |
| Rang dans les entiers distincts Go | Livré | 12.899 | 3 | 4 |
| Conversion binaire Nim | Livré | 13.221 | 4 | 2 |
| Fusion d’intervalles Nim | Refusé à la compilation | 25.045 | 6 | 0 |
| Tri et validation JSON Node.js | Livré | 8.724 | 3 | 4 |
| Modules Nim parallèles | Livré | 9.576 | 4 | 2 |
| Stock Python et SQLite | Livré | 19.213 | 5 | 7 |

Les deux exports d’hexadécimal ont été exercés après l’amendement. L’ancien répond toujours `ff` à l’octet `ff`. Le suivant répond `FF`. Le graphe à trois travaux a engagé les deux producteurs indépendants avant l’intégration. Les contrôles sont réexécutés sur le contenu extrait.

Le gestionnaire GTK4 a été testé sur son paquet extrait. AT-SPI a saisi et ajouté une tâche, puis a utilisé le bouton de clôture. La CLI puis la fenêtre redémarrée ont retrouvé la tâche terminée. Le contrôle automatique du moteur vérifie aussi la présence d’une fenêtre visible. [Capture de la tâche terminée](nimfactory2/taches-verifie.png) · [Manifeste](nimfactory2/taches-manifeste.json).

Le cas de fusion d’intervalles du dernier passage reste en échec. La génération n’a pas résolu un appel Nim incorrect à `toUgly`. Aucun paquet n’a été scellé pour cette position. Des passages antérieurs ont réussi sur la même demande. La [table complète](nimfactory2/cas.csv) garde les succès, les refus et les échecs des itérations précédentes.

## Comptabilité de tous les essais

| Grandeur | Valeur |
|---|---:|
| Positions répertoriées | 46 |
| Échanges physiques OpenAI | 202 |
| Tokens en entrée | 252395 |
| Tokens en sortie | 171084 |
| Tokens en cache inclus dans l’entrée | 1024 |
| Dépense estimée en micro-USD | 958560 |
| Réservations ouvertes en micro-USD | 0 |

Montant indicatif de 0.958560 USD, soit environ 0.91 EUR. Le registre applique le tarif vérifié pour `gpt-5.4-mini-2026-03-17` et conserve l’usage de toutes les tentatives. Chaque campagne est engagée avec un plafond inférieur au solde du mandat. Le prix réel de facture peut différer. [Tarifs OpenAI](https://developers.openai.com/api/docs/models/gpt-5.4-mini) · [Cours indicatifs BCE](https://data-api.ecb.europa.eu/service/data/EXR/D.USD.EUR.SP00.A?startPeriod=2026-12-24&endPeriod=2027-01-01&format=csvdata).

## Reproduction et portée

- `nimble build --offline --useSystemNim -n` construit les binaires. `nimble test --offline --useSystemNim -n` exerce le rejet du LF, la livraison extraite, le refus de chemins extérieurs, le rejeu, la normalisation Nim, le blocage d’un coût inconnu, la progression de deux projets et le démarrage GTK.
- `tests/live_campaign.py` lance des missions et écrit leurs reçus. `tests/live_amend.py` vérifie une évolution. Leur exécution payante demande une autorisation adaptée au budget et au candidat.
- `tests/verify_generated_gtk.py` exerce le gestionnaire GTK produit. Exécuter avec Xvfb et D-Bus de session. Le script utilise `--toggle-at 166 98` pour ce paquet au viewport 1280 × 800 si l’action accessible seule est indisponible.
- Les profils sont limités à leurs outils locaux et aux dépendances documentées. Le Studio fonctionne dans la session graphique Linux qui voit la base de travail et les projets. L’accès distant depuis un client autonome, le serveur de langage, la distribution sur d’autres ABI et l’hébergement public relèvent des phases suivantes.
- La migration vers les primitives de NimAgentLibrary et nimgraph, le catalogue de recettes qualifiées et la calibration des heuristiques restent des travaux identifiés. Le coût d’infrastructure et la comparaison appariée avec Replit restent à mesurer.

[Données structurées](nimfactory2/resultats.json) · [Essais par scénario](nimfactory2/cas.csv)
