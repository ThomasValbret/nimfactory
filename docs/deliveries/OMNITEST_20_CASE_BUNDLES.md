# Lot 20a — preuves privées des cas de campagne

Date de rédaction : 30 décembre 2026.
Base : `f6fbf42fca8eb9617c36abaf090521250648ee4c` après fusion de PR118.
Arbre de base : `6c5661232639a1e8c15fc4b90cb9777b367fefee`.
Le SHA de livraison est celui de la PR ; ne pas assimiler la base à la livraison.

## Décision de périmètre

La campagne19 publie deux faux positifs de livraison (jobs7 et46), mais leurs
pièces privées sont absentes du dépôt de restitution. La première tranche
rend ces cas exportables et vérifiables, sans prétendre diagnostiquer le code
manquant ni modifier à l'aveugle les attentes ou les prompts.

La réparation bornée des contrôles déterministes et l'isolation des incidents
par cible sont différées explicitement. Les plans/oracles historiques, le SDK,
les dépendances, les permissions des agents et le ledger ne changent pas.
Aucun appel fournisseur réel ni nouvelle campagne payante n'est exécuté.

## Livraison

Un collecteur Python de diagnostic réutilise `campaign inspect`, donc le
RunStore natif en lecture seule. Pas de lecteur SQLite de remplacement, second
journal ou autorité de qualification. Le plan approuvé épingle l'ancien binaire,
le SHA source et l'empreinte native. Le verrou natif exclut une collecte pendant
une campagne active ; l'environnement de l'inspecteur ne reçoit aucune clé.

Sélection explicite de cas, dossier privé neuf, inventaire SHA-256 par fichier,
lecture protégée contre liens symboliques/physiques et fichiers spéciaux,
bornes de taille/nombre/profondeur, contrôle avant/après, copies non exécutables.
Les fichiers déjà inventoriés par le moteur doivent correspondre ; les autres
sont marqués `captured_now`. Les absences rendent le dossier `partial` ; elles
ne changent ni verdict, ni coût, ni statut `unknown`.

Le vérificateur hors ligne contrôle seulement l'intégrité de la collecte,
ancrée sur l'empreinte du manifeste dans un reçu conservé séparément. Il ne
relance aucun oracle et ne revendique aucune qualification. Les captures
fournisseur demandent un second consentement ; les autres pièces restent
potentiellement sensibles et ne sont pas expurgées automatiquement.

Guide : [CASE_BUNDLES.md](../CASE_BUNDLES.md).
Restitution historique ciblée : [OMNITEST_19_FORENSICS.md](../qa/OMNITEST_19_FORENSICS.md).

## Tests et état de qualification à la rédaction

Vecteur initial rouge : module collecteur absent, erreur d'import du nouveau
banc. Après implémentation : **29 tests unitaires Python réussis localement**.
Syntaxe Python des trois nouveaux modules et `bash -n scripts/test_campaigns.sh`
contrôlées. Aucun compilateur Nim dans l'environnement de rédaction.

Le banc CLI comprend quatre trajectoires réelles avec transport HTTP loopback :
refus d'oracle et HTTP500, chacun en patch et en agent outillé. Il exige l'état
et les fichiers d'autorité inchangés, les réservations conservées, les observations
présentes, une deuxième collecte identique et zéro envoi supplémentaire.
**Ces quatre trajectoires et la suite hors ligne complète restent à confirmer
par leurs journaux CI** ; leur ajout n'est pas une preuve de réussite.

Les deux nouveaux bancs sont raccordés à `scripts/test_campaigns.sh`, sans
suppression de suite ni assouplissement d'assertion existante. Pas de nouvelle
matrice CI. Les artefacts de CI doivent fournir l'empreinte du binaire réellement
exécuté ; aucune empreinte de compilation locale n'est inventée.

```bash
python3 -B tests/service/test_campaign_case_bundle.py
python3 -B tests/service/test_campaign_case_bundle_cli.py /chemin/cli-propre
bash scripts/test_campaigns.sh
```

## Limites

Linux et Python>=3.11 pour ce collecteur, qui n'est pas une nouvelle dépendance
du binaire NimFactory. Les données privées de campagne19 n'ont pas été collectées
ici. La copie inclut les artefacts disponibles, pas toute la base RunStore ni
l'intégralité garantie de chaque version de plan. Un binaire approuvé reste
une frontière de confiance ; pas de sandbox système ajoutée. Les bornes peuvent
refuser un gros cas plutôt que produire un dossier tronqué silencieux. Un arrêt
brutal peut laisser une sortie incomplète sans reçu ; aucun rejeu automatique.
