# Dossiers privés de preuves de campagne

L'outil `scripts/qa/campaign_case_bundle.py` exporte les pièces **déjà présentes**
d'une campagne native conservée par une recette Omnitest. Il ne lance aucune
mission, aucun oracle, aucun candidat, aucune découverte fournisseur et aucune
réconciliation budgétaire. Il appelle seulement la commande native existante
`campaign inspect`, en lecture seule du RunStore.

## Autorisation et collecte

Prérequis : Linux, Python 3.11 ou supérieur, répertoire original de recette
conservé (`plan.json`, `frozen/nimfactory`, `native/state.sqlite`, `native/campaign.lock`
et preuves locales), campagne arrêtée et empreinte du plan initial conservée
séparément. Ne pas déplacer l'état natif : ses chemins absolus font partie de
son identité. Le nouvel export doit avoir un parent existant, être absent et
extérieur au répertoire source. Les liens symboliques dans ces chemins sont refusés.

```bash
umask 077
python3 -B scripts/qa/campaign_case_bundle.py export \
  --recipe-output /chemin/prive/recette-existante \
  --out /chemin/prive/nouveau-dossier \
  --authorize-plan EMPREINTE_SHA256_DU_PLAN_INITIAL \
  --jobs 7,46 \
  --acknowledge-private-content > /chemin/prive/recu-export.json
```

Les numéros sont les positions **1-based dans `cases`**, affichées comme `job`
dans la restitution, pas les positions d'ordonnancement. La sélection doit être
explicite, unique et limitée à 256 cas exécutés (`failed`, `unknown`, `started`
ou `qualified`). Les cas non exécutés ne produisent pas de dossier artificiel.

Les fichiers de capture fournisseur `trace/` ne sont copiés qu'avec
`--include-provider-traces`, option distincte. **Cette exclusion n'est pas une
expurgation des secrets** : les rapports, plans, propositions, sources et observations
sélectionnés peuvent eux-mêmes contenir des données sensibles ou des extraits de
prompts. Le contenu reste privé, non expurgé, sans publication GitHub/Notion
ni archivage automatique dans une preuve Omnitest publique. Toute communication
ultérieure exige une revue humaine et une destination autorisée.

Le consentement à l'export n'autorise aucune dépense ni réexécution. L'empreinte
`--authorize-plan` sert uniquement à rattacher la lecture à l'identité approuvée.
Le script utilise le binaire figé indiqué par ce plan, **pas** le binaire du
nouveau checkout. Il peut ainsi inspecter une ancienne campagne sans la migrer.

## Contenu et niveau de preuve

| Pièce | Portée |
|---|---|
| `approved-plan.json` | Plan Omnitest original, octets conservés |
| `selected-state.json` | Projection des seules lignes sélectionnées de l'enveloppe native ; budget commun observé conservé |
| `cases/job-NNNNNN/case.json` | Ligne native et verdict d'origine, sans reclassement |
| `command*.json`, `project*.json` | Commandes et rapports disponibles pour les commandes enregistrées |
| `cwd/`, `accepted-tree/` | Destination et candidat accepté, inventaires natifs contrôlés quand enregistrés |
| `artifacts/`, `worktrees/` | Plans, propositions et vérifications effectivement présents dans le cas |
| `oracle-observations/`, `inputs/` | Observations, graines, modifications locales et oracle externe figé du scénario sélectionné |
| `trace/` | Captures fournisseur, uniquement sur consentement supplémentaire |
| `manifest.json` | Inventaire SHA-256, tailles, attribut exécutable source, pièces manquantes et identités |

Le budget commun peut décrire des réservations d'autres cas : il est une
observation du registre unique, pas une facture. Les invocations privées des
lignes non sélectionnées ne sont pas copiées. Les métadonnées `.git`, les bases
SQLite et les journaux budgétaires bruts ne sont pas exportés.

Chaque fichier est marqué `approved_plan`, `native_state`, `native_inventory`
ou `captured_now`. Ce dernier signifie **observé au moment de la collecte**,
non « authentifié rétroactivement par le journal ». Un hash calculé aujourd'hui
ne prouve pas qu'un fichier était identique lors de l'exécution passée.
L'empreinte de l'enveloppe native complète est enregistrée, mais seule sa
projection sélectionnée est copiée. Ce n'est pas une copie exhaustive du RunStore.

Une pièce attendue absente produit un reçu `partial` et une entrée `missing`.
Une pièce présente mais différente de son inventaire natif provoque un refus,
jamais un remplacement silencieux. Le statut de campagne et les cas `unknown`
restent tels qu'enregistrés. `collected` signifie que les pièces demandées sont
collectées ; il ne signifie ni programme correct, ni campagne qualifiée.

## Vérification hors ligne

Conserver le reçu hors du dossier : son `manifest_sha256` est l'ancre de contrôle.

```bash
python3 -B scripts/qa/campaign_case_bundle.py verify \
  --bundle /chemin/prive/nouveau-dossier \
  --manifest-sha256 EMPREINTE_DU_MANIFESTE_DANS_LE_RECU
```

Cette commande ne lance aucun processus. Elle vérifie le schéma fermé, les
chemins, l'absence de doublons et de fichiers supplémentaires, chaque taille
et chaque SHA-256. Elle ne qualifie pas les preuves métier. Une empreinte
remplacée simultanément avec le dossier n'offre aucune authentification.

## Bornes et garanties

Le collecteur prend le verrou POSIX natif existant sans le créer, vérifie le
binaire par SHA-256 puis l'exécute par son descripteur ouvert. L'inspecteur
reçoit un environnement sans clés héritées ni proxy ; le réseau et le chargement
du fichier de clés NimFactory sont désactivés. Deux inspections doivent rendre
la même enveloppe. Les fichiers et inventaires lus sont contrôlés de nouveau
avant écriture. Aucun état de campagne n'est écrit par le collecteur.

Les lectures/écritures sont relatives à des descripteurs de répertoires ; liens
symboliques, fichiers spéciaux et fichiers à liens physiques multiples sont
refusés. Le dossier de sortie est créé exclusivement, en 0700, les fichiers en
0600 et non exécutables. Le manifeste est écrit en dernier, puis vérifié.
Les erreurs interceptées retirent uniquement cette nouvelle sortie ; aucun
répertoire préexistant n'est écrasé. Un arrêt brutal peut laisser un dossier
incomplet, sans reçu de réussite : le supprimer ou l'examiner, jamais le reprendre
automatiquement.

Bornes : 16 MiB par pièce, 128 MiB cumulés, 8 192 fichiers, profondeur 64 ;
32 MiB pour l'enveloppe de lecture, 256 MiB pour le binaire, 30 secondes par
inspection. Un dépassement refuse l'export. Le binaire reste celui explicitement
approuvé ; ce collecteur n'est pas une sandbox contre du code natif malveillant
ni une protection contre tous les processus hostiles du même utilisateur.

## Qualification

```bash
python3 -B tests/service/test_campaign_case_bundle.py
python3 -B tests/service/test_campaign_case_bundle_cli.py /chemin/cli-compile-propre
bash scripts/test_campaigns.sh
```

Le second banc utilise le vrai moteur et un fournisseur HTTP exclusivement
loopback. Pour `json_patch` et `tooled`, il produit une livraison refusée par
un oracle extérieur de test puis une erreur HTTP 500. Il exige l'absence de
nouveaux envois pendant l'export, l'identité de l'état/du ledger avant et après,
la conservation des inconnus et des réservations, et une seconde collecte
identique. Les résultats effectifs sont ceux des journaux CI, pas cette description.
