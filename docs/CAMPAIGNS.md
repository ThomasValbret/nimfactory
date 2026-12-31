# Campagnes natives de qualification

Une campagne exécute le produit cartésien de **cibles** et de **scénarios** sur le
moteur du builder. Une cible fixe le fournisseur, le modèle, l'endpoint et les
options de génération. Un scénario fixe la mission, son arbre initial, ses
bornes et son oracle. Le contrôleur Nim conserve l'identité des entrées, les
observations du fournisseur et les preuves de vérification.

Les quinze presets du [registre des fournisseurs](PROVIDERS.md) sont
sélectionnables. Cette possibilité de configuration ne constitue pas une
homologation de tous leurs modèles. Une qualification concerne la configuration
et les missions effectivement exécutées.

Dans cette page, `nimfactory` désigne `build/nimfactory_cli` ou son nom
d'installation. Les commandes présentées sont des exemples à exécuter par
l'opérateur après configuration ; aucun appel externe n'est exécuté pour
produire cette documentation.

## Identifier, préparer, exécuter, inspecter

| Commande | Effet et résultat |
| --- | --- |
| `campaign version` | Retourne `candidate_sha`, `source_tree`, `build_clean` et `inference_calls: 0`, sous le schéma `nimfactory.campaign-binary/0.1`. |
| `campaign prepare --input MANIFEST --out ROOT` | Valide le manifeste, vérifie les entrées, persiste l'identité et fige leurs copies. Retourne les blocages d'admission sans inférence ni récupération de métadonnées. |
| `campaign run --input MANIFEST --out ROOT --authorize-candidate SHA` | Exécute ou reprend la campagne locale autorisée. Ajoute `--allow-paid` si au moins une cible a `local_only: false`. |
| `campaign inspect --out ROOT` | Lit l'état persistant sans lancer ni reprendre de cas. Retourne une enveloppe `nimfactory.campaign-state/0.1` contenant `identity`, `revision`, `root` et `state`. |
| `campaign diagnose --out ROOT` | Relit les cas interrompus dans le journal existant et vérifie leurs traces. Retourne les seules observations de transport vérifiables, sans requête réseau ni mutation de la campagne. |

Le SHA du manifeste et celui de `--authorize-candidate` doivent correspondre au
SHA compilé affiché par `campaign version`. Le binaire doit avoir été compilé
depuis des sources propres ; le contrôleur enregistre aussi l'empreinte SHA-256
du binaire effectivement utilisé. Une reprise avec un autre binaire, un autre
manifeste, une autre racine ou des entrées modifiées est refusée.

`prepare` écrit un état local mais n'appelle aucun modèle. Son succès établit
l'admission de la configuration ; la préqualification reste à exécuter.
`inspect` retourne un code de succès lorsque la lecture réussit, même si la
campagne est bloquée : consulter **`state.ok`**, **`state.status`** et les cas.
Les commandes `prepare` et `run` retournent directement la projection de rapport
`nimfactory.campaign-report/0.1`.

## Manifeste strict complet

Cet exemple démarre dans un dossier vide et utilise un modèle réellement local
servi par LM Studio. Remplacer le SHA nul par celui de `campaign version` et
`IDENTIFIANT_LOCAL_EXACT` par l'identifiant exact du modèle installé. Aucun modèle
n'est sélectionné automatiquement.

Enregistrer le manifeste sous `campaign-inputs/campagne.json`. Copier l'oracle
fourni par le dépôt hors de la future racine de campagne :

```bash
mkdir -p campaign-inputs/oracles
cp tests/fixtures/campaigns/hello_oracle.py campaign-inputs/oracles/hello_oracle.py
nimfactory campaign version
```

```json
{
  "schema": "nimfactory.campaign/0.1",
  "id": "hello-local",
  "candidate_sha": "0000000000000000000000000000000000000000",
  "mode": "strict",
  "catalog_path": "",
  "budget": {
    "ceiling_microusd": "0",
    "max_sends": 16
  },
  "targets": [
    {
      "id": "lmstudio-local",
      "provider": "lmstudio",
      "model": "IDENTIFIANT_LOCAL_EXACT",
      "base_url": "http://127.0.0.1:1234/v1",
      "generation": {
        "temperature": 0,
        "max_retries": 0
      },
      "local_only": true
    }
  ],
  "scenarios": [
    {
      "id": "hello-prequal",
      "phase": "prequal",
      "objective": "Créer hello.py qui affiche exactement bonjour suivi de LF.",
      "seed_dir": "",
      "coder_mode": "json_patch",
      "max_steps": 4,
      "max_agent_iterations": 4,
      "oracle": {
        "schema": "nimfactory.check-spec/0.2",
        "check_id": "hello-independent",
        "kind": "oracle",
        "oracle_ref": "oracles/hello_oracle.py",
        "expect": {
          "exit_code": 0,
          "stdout_contains": ["PASS campaign hello oracle"]
        },
        "mandatory": true,
        "timeout_ms": 10000
      }
    },
    {
      "id": "hello-main",
      "phase": "main",
      "objective": "Créer hello.py qui affiche exactement bonjour suivi de LF.",
      "seed_dir": "",
      "coder_mode": "json_patch",
      "max_steps": 4,
      "max_agent_iterations": 4,
      "oracle": {
        "schema": "nimfactory.check-spec/0.2",
        "check_id": "hello-independent",
        "kind": "oracle",
        "oracle_ref": "oracles/hello_oracle.py",
        "expect": {
          "exit_code": 0,
          "stdout_contains": ["PASS campaign hello oracle"]
        },
        "mandatory": true,
        "timeout_ms": 10000
      }
    }
  ]
}
```

Les deux missions identiques constituent un témoin minimal du parcours. Pour une
campagne utile au produit, choisir des missions principales distinctes et des
oracles correspondant à leurs objectifs, notamment sur dépôt inconnu et dans
les langages à qualifier.

Après remplacement des deux valeurs de configuration, la préparation est :

```bash
nimfactory campaign prepare --input campaign-inputs/campagne.json --out ./campagne-resultats
```

L'exécution locale utilise le même SHA exact :

```bash
nimfactory campaign run --input campaign-inputs/campagne.json --out ./campagne-resultats \
  --authorize-candidate SHA_EXACT_AFFICHE_PAR_VERSION
nimfactory campaign inspect --out ./campagne-resultats
```

### Champs et invariants

`mode` vaut `strict` par défaut. Les champs inconnus, identifiants dupliqués,
montants non entiers et fournisseurs inconnus sont refusés. Les identifiants de
campagne, de cible et de scénario comportent 1 à 64 caractères : caractère
alphanumérique initial, puis caractères alphanumériques, `_`, `-` ou `.`.

`coder_mode` vaut `tooled` par défaut ; `json_patch` est choisi explicitement dans
l'exemple. `max_steps` est borné entre 1 et 1000, `max_agent_iterations` entre
1 et 16. Au moins un scénario `prequal` est requis. Chaque mode de code utilisé
par un scénario `main` exige une préqualification de même parcours, mode de
code et politique de livraison. Avant un cas principal, toutes les
préqualifications du parcours concerné doivent avoir réussi pour cette cible.
Le champ historique de la cible reste un bilan global des préqualifications.
Pour analyser un parcours individuellement, lire les cas du même `track`.

`generation` reprend les options du [contrat d'exécution fournisseur](PROVIDER_EXECUTION.md).
L'absence d'une option diffère d'une valeur explicite : température zéro, booléen
`false`, effacement d'un effort de raisonnement ou d'un schéma conservent leur
sens et contribuent à l'empreinte de configuration. Le contrôleur impose la cible
du manifeste aux rôles de chaque cas et écarte les anciennes surcharges
`NIMFACTORY_ROLE_*` de l'environnement pendant son exécution.

`seed_dir: ""` signifie dossier initial vide. Un autre chemin est résolu
relativement au manifeste. Son contenu régulier est copié, fichiers cachés
compris, à l'exception de `.git`. Liens symboliques et fichiers spéciaux sont
refusés. Le seed et la racine `--out` doivent être disjoints. Les autres chemins
d'entrée, dont le catalogue et l'oracle, sont également relatifs au manifeste.

## Oracle extérieur et arbre vérifié

En mode strict, `oracle.kind` doit valoir `oracle`, avec `mandatory: true`, une
expectation concrète et un délai positif borné. **Aucune commande personnalisée
`cmd` n'est autorisée pour cet oracle.** `oracle_ref` désigne un fichier régulier situé hors de la racine
de campagne. Le contrôleur fige une copie sous `inputs/`, hors des arbres que
les agents peuvent modifier.

L'oracle reçoit le chemin de l'arbre à contrôler dans `NF_CANDIDATE_TREE` et son
identité dans `NF_TREE_ID`. Le témoin fourni exécute `hello.py`, exige une sortie
exacte `bonjour\n`, un code de sortie zéro et un stderr vide. Son succès est
observable par le `CheckRunner` ; une réponse du modèle ne remplace pas cette
exécution.

La qualification exige un succès du moteur sur un arbre accepté, l'exécution
réussie de l'oracle sur cet arbre, des traces fournisseur complètes et aucune
issue indéterminée. Le contenu de l'arbre doit rester identique avant et après
l'oracle. La portée enregistrée est `accepted_immutable_tree` : **ce lot qualifie
l'arbre candidat accepté, sans livraison dans une destination finale**. La
validation d'un déploiement ou d'une publication demande une preuve distincte.
Avant le verdict global et à la reprise, les arbres, traces et observations de
tous les cas qualifiés sont recontrôlés. Une preuve modifiée retire la
qualification concernée et bloque durablement cette campagne, sans nouvel envoi.

Le mode `exploratory` doit être demandé explicitement. Il permet notamment un
contrôle `command` et n'exige pas l'admission tarifaire stricte. Il ne transforme
ni un coût absent ni une tentative d'issue inconnue en résultat vérifié.

## Catalogue et autorisation d'une cible non locale

Pour une cible avec `local_only: false`, le mode strict exige `catalog_path`.
Le fichier doit suivre `nimfactory.provider-catalog/0.1` et fournir un prix connu,
observé et non expiré pour **le fournisseur, le modèle exact et l'endpoint exact**.
Le catalogue des modèles et les tarifs ont chacun leurs dates, leurs sources et
leur expiration. Le format, les méthodes de récupération et les imports vérifiés
sont décrits dans [PROVIDERS.md](PROVIDERS.md).

Préparer le catalogue avant la campagne, puis le conserver hors de `--out`.
Le contrôleur utilise sa copie figée et en vérifie la fraîcheur à l'admission et
avant les appels. Il ne recherche aucun modèle ni prix de remplacement pendant
la campagne. L'expiration d'un tarif peut bloquer la suite ; modifier le catalogue
d'une campagne déjà préparée change son identité et interdit une reprise
transparente.

Une variante non locale du manifeste doit donc fixer `catalog_path`, remplacer
la cible par la configuration réellement choisie, mettre `local_only: false` et
utiliser un plafond correspondant à l'enveloppe autorisée. La commande exige
alors aussi `--allow-paid` :

```bash
nimfactory campaign run --input campagne-autorisee.json --out ./campagne-autorisee-resultats \
  --authorize-candidate SHA_EXACT_AUTORISE --allow-paid
```

Ce drapeau exprime une autorisation technique ; il ne crée pas une enveloppe
financière. Toute campagne payante exige l'autorisation explicite du propriétaire
sur le montant, l'objectif et le SHA du candidat. Les clés restent dans les
variables du fournisseur ou dans le mécanisme de clés existant ; elles
n'appartiennent ni au manifeste, ni au catalogue, ni aux reçus.

`local_only: true` est réservé aux presets locaux `ollama`, `lmstudio` et
`llamacpp`, avec endpoint de boucle locale et modèle non Cloud. Un endpoint
OpenAI-compatible sur `127.0.0.1` ne suffit pas à autoriser cette attestation.
Une attestation locale porte sur l'absence de charge fournisseur ; elle ne
mesure pas le coût de la machine ou de l'électricité.

## Budget, reçus et lecture des résultats

`budget.ceiling_microusd` est une chaîne d'entier en micro-USD ;
`budget.max_sends` est le plafond du nombre d'envois. Le plafond de campagne
couvre ensemble préqualifications et cas principaux. Le `BudgetLedger` partagé
du moteur réserve avant les envois et règle les usages connus. Le contrôleur
n'ajoute ni compteur monétaire concurrent ni calculateur de prix Python.
En mode strict, chaque envoi exige aussi un devis utilisable du broker pour
l'enveloppe de tokens prévue. Un prix frais dont les conditions ne couvrent pas
cette enveloppe ne suffit pas à autoriser l'envoi.
Un coût calculé à partir d'un catalogue reste une estimation, pas une facture
fournisseur ; le rapport conserve `invoice_claim: false`.

Le rapport rassemble les cibles, les cas et leurs preuves :

- `targets[].configuration_fingerprint` et `prequalification` identifient la
  configuration éprouvée. Un changement de modèle, d'endpoint ou d'options
  invalide sa réutilisation.
- `cases[].engine_verdict`, `oracle`, `trace`, `tree_hash` et les empreintes des
  fichiers rendent le résultat contrôlable. `invocations` conserve les reçus
  `provider_execution`, `provider_usage`, les adaptations et les coûts.
- Quand la commande se termine avec une directive de reprise du codeur,
  `cases[].commands[].native_recovery` en conserve le code, l'action, le motif,
  l'état des effets et les envois de la tentative concernée. Un
  `broker_sends` à zéro peut donc coexister avec des appels dans les étapes
  antérieures. L'absence de ce reçu laisse cette information inconnue.
  La synthèse Omnitest filtre les codes et omet les messages et chemins privés.
- Dans chaque intervention, le bloc facultatif `diagnostic` rattache le rejet
  initial et le résultat de la reprise au même appel de planification ou à
  la même étape. `initial_plan_rejection` conserve la famille du premier refus.
  `initial_plan_detail` précise ce refus quand le moteur le sait.
  `stage` et `code` indiquent le contrôle concerné. Sur une étape corrigée,
  `local_repair` donne l'issue de la correction. Seul le verdict de l'étape
  fait foi. Les compteurs de réparation locale et de compilation sont distincts.
  Les commandes autonomes sans intervention portent leur diagnostic au niveau
  de la commande. Les codes inconnus sont filtrés dans la projection publique.
- `budget` projette l'état du ledger unique. Les compteurs explicitement à zéro
  sont conservés comme tels ; un compteur absent reste absent.

Le rapport conserve aussi les empreintes des fichiers du ledger à chaque état
persisté. Une reprise sans ce ledger, ou avec un ancien checkpoint restauré,
est bloquée avant de pouvoir recréer une enveloppe. Si un cas était en cours,
son issue demeure `unknown` ; le dernier checkpoint observé ne prétend pas
constituer sa facture finale.

`status: "completed"` signifie que le contrôleur a parcouru les cas prévus.
Pour constater une réussite, exiger **`ok: true` et tous les cas `qualified: true`**.
Un cas principal peut rester `blocked` après une préqualification ratée ; un cas
exécuté peut être `failed` malgré une réponse HTTP réussie.

L'identité persistante réunit le SHA et l'arbre source, l'empreinte du binaire,
le manifeste canonique, le catalogue, les seeds et les oracles. Le `RunStore`
sous `ROOT/state.sqlite` conserve cette identité et les états. `ROOT/summary.json`
est une projection pratique ; sa modification ne réécrit pas l'autorité de
reprise. Les artefacts de chaque cas, les échanges et les observations d'oracle
sont conservés sous `ROOT/cases/`.

## Reprise et limites du lot

Une révision peut conserver l'identifiant d'une étape et déclencher une
nouvelle première tentative. Son candidat privé appartient à la nouvelle
version du plan. Le candidat rejeté reste disponible pour inspection.
La reprise explicite d'une tentative utilise le chemin enregistré et contrôle
sa base et son empreinte. Une version enregistrée incompatible bloque la
reprise avant l'appel à l'agent. Les anciens reçus sans version restent
lisibles avec leurs contrôles d'identité d'origine.

Répéter exactement `campaign run` sur la même racine reprend l'état persistant.
Un cas qualifié n'est pas rejoué ; ses arbres et ses fichiers de preuve sont
recontrôlés avant de continuer. Une modification des preuves est refusée.

Un cas commencé dont la fin n'est pas attestée, une réservation non résolue ou
un effet fournisseur d'issue inconnue conduit à `unknown`. Par défaut, la campagne s'arrête,
conserve les coûts et les reçus disponibles et **ne relance pas automatiquement
la tentative**. La reprise expose cette issue à la politique du consommateur,
conformément à J03. Ce lot ne propose aucune commande pour convertir cet état en
succès ou autoriser une nouvelle tentative à la place du consommateur.

L'exécution est séquentielle. Un verrou POSIX `flock` exclut un second contrôleur
sur la même racine ; les plateformes sans ce mécanisme sont refusées. Il n'y a
pas de parallélisme distribué ni de contrôleur de campagne Studio dans ce lot.
Les oracles et le moteur partagés constituent la frontière de vérification ;
ce contrôleur ne constitue pas un nouvel environnement isolé pour code hostile.

## Témoins hors ligne et outil historique

La suite CLI est dans
[`tests/service/test_campaign_cli.py`](../tests/service/test_campaign_cli.py).
Elle demande un binaire compilé depuis des sources propres :

```bash
python3 tests/service/test_campaign_cli.py ./build/nimfactory_cli
```

Elle utilise uniquement un serveur HTTP de boucle locale, des clés factices,
des réponses synthétiques et des tarifs synthétiques propres à cet endpoint.
Elle couvre les quatre protocoles OpenAI-compatible, Anthropic, Gemini et
Ollama Cloud, la qualification préqual/main, l'usage explicitement zéro et la
reprise sans nouvel envoi. **Zéro appel fournisseur payant** : ces tarifs et ces
réponses ne doivent pas être réutilisés comme preuves d'une campagne réelle.
Le témoin hello valide le chemin technique ; l'autonomie généraliste exige des
campagnes supplémentaires sur des missions inconnues.

[`scripts/m12_campaign.py`](../scripts/m12_campaign.py) reste un corpus historique
Ollama local + OpenAI. Les nouveaux fournisseurs passent par la CLI native ; le
script historique n'est pas étendu.

Sources du comportement : [contrat de campagne](../src/nimfactory/contracts/campaign.nim),
[contrôleur](../src/nimfactory/application/campaign.nim),
[état persistant](../src/nimfactory/application/campaign_state.nim),
[adaptateur de verrou](../src/nimfactory/adapters/campaign_lock.nim).

## Comparer deux modèles avec Omnitest

Dans la recette `scripts/qa/omnitest_campaign.py`, ajouter `compare-model` à
`model` pour comparer deux modèles du même fournisseur. Les deux modèles doivent
être admis avant tout envoi. Le plan scellé identifie A, le modèle principal,
et B, le modèle de comparaison, dans `settings.models`. L'absence de cette option
conserve la préparation à cible unique.

Par défaut, le moteur exécute les préqualifications dans l'ordre A1, B1, B2, A2.
Avec `comparison-rounds` à 4, il ajoute B3, A3, A4, B4. Il suit le même ordre
pour les missions principales. Chaque passage dispose de projets
distincts et dépend de sa propre préqualification. Les plafonds de dépense et
d'envois s'appliquent à l'ensemble des passages. Un envoi d'issue inconnue
arrête par défaut toute la campagne. Une répétition bloquée reste visible dans le bilan.

La synthèse publique conserve l'ordre du journal par cible. Les champs
`arm` et `repeat` identifient le modèle et la répétition après vérification de
la correspondance entre le plan et le journal. Regrouper les cas par mission
et distinguer les livraisons qualifiées, les échecs et les cas non exécutés.
Le [protocole de la fiche 10](qa/OMNITEST_FICHE_9.md) précise les limites de
cette comparaison.

### Exécuter un scénario sur toutes les cibles

Le champ facultatif `scenario_rounds` du manifeste indique l’ordre des scénarios
principaux. Par exemple, `["creation","extension"]` fait jouer la création à
toutes les cibles admises, puis l’extension aux mêmes cibles, dans l’ordre
déclaré. La recette accepte `--scenario-rounds creation,extension`. Cette liste doit
couvrir exactement tous les scénarios principaux, une fois chacun. Les
préqualifications s’exécutent toujours en premier. En l’absence du champ,
l’ordre historique par cible et l’empreinte du manifeste restent inchangés.

Le plan approuvé fixe cet ordre. Les positions des cas dans le journal sont
stables. Le champ `schedule_position`, numéroté à partir de 1, donne le rang
prévu, y compris pour les cas bloqués et non lancés. Les contrôles préalables
détectent une case absente ou altérée avant le premier envoi. Un seul registre
comptabilise les deux parcours. Le premier résultat inconnu arrête la campagne
sauf si le manifeste approuvé isole explicitement des séries.

### Isoler les séries

Le champ facultatif `budget.series` contient une allocation par scénario, dans
l’ordre de déclaration, préqualifications comprises. Chaque entrée donne
`scenario_id`, `ceiling_microusd` (chaîne décimale canonique) et `max_sends`
(entier positif). Les deux sommes doivent tenir dans le plafond racine. Les
plafonds non consommés restent affectés à leur série. Chaque réservation est
contrôlée à la fois sur la série, son projet, ses étapes et la racine du même
registre. L’empreinte du manifeste fixe ces choix avant le lancement.

La recette accepte `--series-budgets gate:400000:64,main:600000:96` pour deux
scénarios nommés `gate` et `main`. L’option `--patch-pair main` ajoute une
copie du cas de préqualification avec outils et de cette mission en mode
`json_patch`. Prévoir alors deux allocations supplémentaires en fin de liste
pour `gate-patch` et `main-patch` et inclure `main-patch` dans les tours si
ceux-ci sont définis. En mode isolé, la préqualification porte sur la cible,
le mode du codeur, la politique de livraison et le parcours exacts.

Une erreur fournisseur documentée ne permet de passer à la série suivante
que si la capture correspond à l’invocation, que la destination est intacte
et qu’une unique nouvelle réservation inconnue lui correspond dans ce projet.
La réservation demeure ouverte et la série est fermée. Une limite de budget
peut aussi arrêter une série sans autoriser de réémission. Une exception non
attribuée, un journal altéré ou la reprise après interruption restent bloquants.
Les autres séries ne peuvent avancer que dans le même processus, sous le verrou
d’origine. Une issue inconnue interdit toute qualification globale.

La synthèse publique conserve le numéro `series` à partir de 1, `coder_mode`,
`series_budget_before`, `series_budget_after` et `series_stopped`. Les compteurs
racine incluent déjà les montants des séries. Voir le [protocole de la fiche 16](qa/OMNITEST_FICHE_16.md).

### Isolation optionnelle des cibles d'une même série

En mode strict, avec des allocations explicites `budget.series`, le booléen
`budget.isolate_targets: true` (recette `--isolate-targets yes`) autorise
la continuation **dans le même processus et dans la même série** vers une
autre cible de transport admise. La politique est scellée dans l'empreinte
du manifeste. Son absence ou sa valeur fausse préserve les anciens plans.

Une cible est identifiée par fournisseur, modèle exact et endpoint
canoniques. Les répétitions, identifiants distincts et changements d'options
ne rouvrent pas le groupe interrompu. Le scénario (et donc le mode de codeur)
reste la frontière de série. Un incident doit conserver toutes les preuves
d'isolation précédentes, plus la sélection effective admise. Le broker est
alors borné au scope du projet courant, jamais à celui du projet interrompu.
Une réservation inconnue exacte n'est ignorée que pour l'admission d'un
projet indépendant déjà autorisé ; elle reste intégralement comptée dans
sa série et à la racine. Disparition, mutation ou nouvelle réservation
non attribuée : arrêt global. Un plafond atteint ferme toute la série.
Les préqualifications restent propres à chaque cible déclarée.

Le rapport natif distingue `series_stop_scope=effective_target` et
`series_stop_scope=series` ; la synthèse publique conserve seulement ces
codes, pas l'identité de transport privée. L'état global reste `unknown`
et `ok=false` si une tentative reste incertaine. Tout redémarrage avec
un cas inconnu ou commencé s'arrête sans nouvel envoi. Ce n'est ni un
failover de mission ni une garantie d'indépendance des infrastructures
physiques du fournisseur.

### Oracle indépendant avant matérialisation

En campagne stricte, le booléen facultatif `scenario.pre_delivery_oracle`
(recette `--pre-delivery-oracle yes`) exige une préqualification compatible
et une livraison avec oracle externe. Absent ou faux, les anciens
manifestes et leur comportement sont conservés. Le contrôleur injecte une
admission hôte interne, pas un champ de plan ou une autorisation du modèle.

Après vérification des obligations du plan, avant tout effet Git de
livraison, le CheckRunner exécute l'oracle gelé sur une copie privée du
candidat accepté. L'identité du projet, du plan, de l'arbre, l'inventaire
des fichiers réguliers et les observations sont contrôlés ; un refus ou
une preuve non valide bloque la matérialisation. Le codeur ne reçoit ni
le contenu de l'oracle ni sa sortie, et aucune nouvelle inférence n'est
déclenchée. Le candidat reste disponible pour inspection. L'inventaire
de travail est hors métadonnées Git ; ce contrôle n'est pas un sandbox
contre un oracle ou un programme malveillant.

Le même oracle doit ensuite réussir sur la destination réellement
livrée, avec les preuves de livraison existantes. Un succès sur copie ne
garantit pas le succès sur destination ; une différence due au contexte
de livraison peut encore entraîner un échec après matérialisation.
Les observations des deux passages restent privées dans
`oracle-observations`, liées à l'inventaire de preuves existant. La
synthèse ne projette que les codes fermés `pre_delivery_oracle`, et
distingue `pre_delivery_oracle_failed` d'un échec final de l'oracle.
Aucun replay d'une campagne interrompue ; aucune correction automatique
après refus de l'oracle indépendant.

### Oracle transactionnel avant commit de livraison

L'option stricte `scenario.transactional_delivery_oracle: true` /
`--transactional-delivery-oracle yes` exige aussi `pre_delivery_oracle`
et des gates compatibles. Elle conserve le contrôle du candidat et le
contrôle final sur la destination. Elle ajoute un passage du même oracle
gelé sur la destination réelle, **après application du delta géré et avant
staging/commit Git**, au sein du journal d'effet existant. Une destination
Git déjà placée sur la branche de livraison est obligatoire ; aucune
initialisation ou commutation de branche n'est admise sur cette route.

Un refus est conservé dans le journal ; la compensation existante
restaure seulement les postimages attribuables à l'effet. L'attestation
de compensation exige en plus l'inventaire initial des fichiers réguliers
(octets et bit exécutable) et l'état Git initial. En cas d'incertitude,
le journal reste bloquant, la campagne s'arrête globalement, sans rejeu,
sans nouvel appel de réparation ni écrasement d'une mutation étrangère.
Les observations et les reçus restent privés ; la projection expose
uniquement statut, motif, phase et résultat contrôlés. Un succès avant
commit ne remplace jamais l'oracle final : un défaut qui dépend du commit
lui-même peut encore être détecté après matérialisation.

### Refus de codec dans la revue du brief

La politique existante `plan_format_repair` couvre aussi, en mode compact,
un refus attesté `structured_output_invalid` de l'inventaire indépendant
ou de son mapping. Une seule invocation supplémentaire est autorisée au
total dans une commande ask/revise, partagée entre ces deux étapes. La
réponse rejetée n'est jamais réinjectée : le rôle initial repart du même
brief, ou du même inventaire et catalogue de contrôles, avec un rappel
de format. La réponse initiale doit avoir un reçu de normalisation,
un profil admis, une invocation et des compteurs/coût attestés.
La reprise utilise le même broker, les mêmes plafonds et le même bail.

L'inventaire reconstruit est validé sur les citations exactes du brief.
Le mapping repasse les contrôles d'identité et de couverture d'origine.
Une reprise de mapping rejetée par le domaine ne déclenche pas la
seconde reprise de forme historique ; une lacune de couverture ne
devient jamais un succès. La récupération sémantique existante reste
soumise à ses propres gardes. Les troncatures, coûts inconnus et refus
sans preuve de normalisation ne sont pas repris par cette extension.
Les diagnostics publics `brief_transport_stage`, `brief_transport_status`
et `brief_provider_code` sont des codes fermés, pas des contenus du brief.

### Réparation bornée après un échec du vérificateur

En mode strict, les scénarios ordinaires de livraison indépendante peuvent
déclarer `verifier_repair: true`. La recette `--verifier-repair yes` active
cette politique dans les parcours ordinaires du manifeste scellé (gates
comprises). Les parcours avec défaut imposé restent inchangés. Un scénario
avec amendement, édition locale ou défaut imposé ne peut pas l'activer.
Une mission doit avoir une préqualification compatible avec cette politique.

Seul le contrôleur de campagne traduit le booléen dans l'enveloppe hôte
`explicit_authorization: "deterministic_repair_once"` du run. Le moteur
existant reste responsable des preuves, de la limite durable d'une tentative
par projet, des plafonds et de l'interdiction de rejouer une issue inconnue.
Aucune extension du mandat du codeur, aucun changement des attentes ni
injection de l'oracle externe dans les prompts.

Le reçu public distingue `verifier_repair_authorized` (politique)
de l'intervention `repair:deterministic` (tentative réclamée par le moteur),
avec verdict et compte d'invocations du broker, et non une preuve d'envoi
physique inventée. L'oracle indépendant reste nécessaire à la qualification
du cas. Une préqualification correcte ne prouve pas qu'une réparation a eu
lieu ; un essai sans échec éligible ne mesure pas ce mécanisme.

Le réparateur peut également choisir **un seul fichier** dans un cône de
dépendances Python borné, si tous les écrivains concernés sont terminés,
les sources sont des fichiers explicites du contrat et leur propriétaire
d'écriture est unique. Les commandes comportementales directes doivent
désigner une entrée admissible. Au plus quatre sources, 16 000 octets par
source et 32 000 octets de prompt ; les chemins exclus, les fixtures et les
tests identifiables sont interdits. Ce périmètre ne prouve pas la cause du
défaut et ne permet pas une correction multifichier. La route directe
historique reste disponible dans son périmètre. Tous les contrôles
précédemment terminés sont réexécutés sur le candidat corrigé.
La projection ajoute le reçu `verifier_repair_admission` pour les refus
avant claim, distinct d'une intervention payante ; les interventions
effectives conservent `scope_kind` et `target_count` sans publier de chemins.

### Lire une interruption sans reprendre la campagne

La commande `campaign diagnose --out ROOT` accepte aussi le journal de la
fiche 14, dans sa racine native d’origine. Elle vérifie l’inventaire et les
empreintes des captures, puis rapproche la première invocation indéterminée
du reçu de l’adaptateur et de son échange physique. Elle renvoie le numéro du
cas, le rang de l’invocation, la catégorie, le statut HTTP éventuellement
observé, la taille en octets des corps enregistrés et les nombres de messages
et d’outils présentés au fournisseur. Les tailles portent sur la capture après
masquage des secrets. Le résultat ne contient ni le texte ni les chemins privés.

`transport_unknown` indique l’absence de réponse HTTP attestée. `http_error`
signale un statut hors 2xx. Après un statut 2xx, le diagnostic distingue
`empty_body`, `provider_error_after_http`, `usage_incomplete` et
`other_unsettled`. La valeur `transport: null` indique des preuves insuffisantes
ou incohérentes. Le champ `ok` de cette commande qualifie uniquement la lecture.
Le coût et la réservation restent inchangés. Voir le
[protocole de la fiche 15](qa/OMNITEST_FICHE_15.md) pour le chemin Omnitest.

## Mesurer la reprise après un échec connu

En comparaison, l’option `recovery-pack` ajoute un deuxième corpus scellé.
Le [protocole de la fiche 11](qa/OMNITEST_FICHE_10.md) décrit les deux
parcours et le rejeu hors ligne. Les cas du premier corpus portent le champ
`track=end_to_end`. Ceux du second portent `track=recovery` et déclarent dans
le manifeste un objet `recovery` fourni par l’opérateur.

| Champ | Rôle |
| --- | --- |
| `kind` | `local` pour provoquer une erreur comportementale localisée ou `revision` pour une erreur de structure |
| `target_file` | Un fichier à la racine du candidat |
| `initial_content` | Proposition à examiner dans une copie de travail, limitée à 16 000 octets |
| `checks` | De 1 à 16 contrôles, dont un cas comportemental qui exécute le fichier et, pour une révision, une règle statique |

La livraison est obligatoire. Les amendements et les modifications locales
supplémentaires sont incompatibles avec cet exercice. La préparation scelle
les entrées sans exécuter le programme. Lors du run, les contrôles vérifient
la proposition avant le premier envoi. `challenge_not_observed` indique que
la faute attendue n’a pas été établie sur cet arbre. Un cas livré sans
l’intervention requise reste non qualifié. Les résultats des deux parcours
sont séparés dans la synthèse, le plafond est partagé.

## Mesurer une livraison réelle

L’extension facultative du contrat `nimfactory.campaign/0.1` conserve
l’empreinte des manifestes existants lorsque les trois champs sont absents.
Le consommateur Nim et le préparateur Python ont des témoins hors ligne dans
`tests/f0/test_campaign.nim`, `tests/service/test_lot4_protocol.py` et
`tests/service/test_campaign_cli.py`.

| Champ du scénario | Effet mesuré |
| --- | --- |
| `verify_delivery: true` | Dépôt Git privé initialisé dans `cases/<id>/cwd`, commande de production `deliver_local_on_success`, preuve de mission et oracle externe obligatoire sur cette destination. La préqualification doit avoir le même mode de code et la même politique de livraison. |
| `local_edits_dir` | Fichiers privés recopiés **après** le commit de départ. Le contenu, les modes et l’état Git permettent de distinguer modification suivie et fichier non suivi. Les originaux restent en lecture seule. |
| `amendment` | Première demande de plan sans amendement, puis `revise_plan` à la version observée, `pause_after_step` après un succès et `resume` avec exécution. Le budget d’étapes restant diminue d’une unité. Le scénario exige un changement de version et la pause effective. |

Les deux derniers champs exigent la livraison. Le contrôleur vérifie la racine
exacte, la preuve des obligations actives, le parent du commit, la branche,
l’index et le travail non validé. Il conserve les empreintes des fichiers, le
delta géré, le commit et les résultats des contrôles. Il répète les observations
après l’oracle puis à la clôture et à la reprise des cas qualifiés. Un oracle
qui écrit dans la destination invalide le résultat. Un refus de base avant
édition est un échec mesuré, même lorsque tous les fichiers ont été préservés.
La règle de production exige encore un dépôt initial propre.

Les métriques dénombrent les tentatives du broker, les échanges physiques
rapprochés, les tokens d’entrée et de sortie, les micro-USD imputés, la durée
et les tentatives de réparation locale ou de compilation signalées par les
étapes. Les révisions automatiques sont séparées des commandes prescrites.
`human_assists` compte les aides reçues par le contrôleur pendant une exécution
sans opérateur (zéro par construction). Les opérations prévues figurent dans
`commands`. Une intervention extérieure invalide le protocole. Les valeurs
indéterminées restent `null`. Un refus explicite avant émission permet
d’attester zéro envoi. Le registre de budget reste l’autorité comptable.

## Protocole réservé du lot 4

Sélectionner avant la campagne un modèle représentatif de l’usage du
constructeur, capable de planifier et de modifier plusieurs fichiers dans
le contexte prévu. Les petits modèles employés pour diagnostiquer le transport
ou les refus de format sont exclus du bilan d’autonomie. Si la cible prévue
est indisponible, consigner le blocage et conserver les missions inédites.
Ne pas substituer automatiquement un autre modèle.

1. Compiler un candidat propre et noter sa révision, son arbre et l’empreinte
   du binaire. Conserver séparément le protocole et les oracles. Le préparateur
   ne lance aucune inférence. Exécuter uniquement dans une machine de test
   isolée sans secrets accessibles au code généré. Un répertoire privé ne
   constitue pas à lui seul un bac à sable.
2. Préparer hors du dépôt trois briefs `A.txt`, `B.txt`, `C.txt`, leurs
   oracles Python autonomes `A.py`, `B.py`, `C.py`, le dépôt initial
   `B.seed/`, les modifications `B.local/` et `C.amendment.txt`.
   Chaque oracle reçoit `NF_CANDIDATE_TREE`, doit terminer avec le code 0
   et imprimer `PASS independent A` (ou B ou C) après ses assertions.
   Garder le dossier privé. Ne jamais placer ces fichiers dans le candidat.
3. Utiliser une cible exacte, une préqualification publique et trois missions
   principales dans l’ordre A, B, C. Le brief public demande explicitement
   l’exécution du programme, la sortie exacte et le code retour 0. Le contrôle
   indépendant de cette porte reste `hello_oracle.py`. Le profil utilise `json_patch`,
   8 étapes, 8 itérations agent, température 0, aucune nouvelle tentative
   automatique et au plus 48 envois au total. Un échec de préqualification
   bloque les trois missions. Une issue inconnue arrête la campagne entière.

### Préparer la cible Ollama Cloud

Utiliser des chemins absolus pour le binaire, les instances privées, le
catalogue et le nouveau dossier de résultats. Renseigner `MODEL` avec
l’identifiant exact du modèle retenu et `LIMIT` avec le plafond autorisé
en micro-USD couvrant préqualification, échecs et missions. La première
commande consulte les métadonnées et sauvegarde le catalogue. La seconde
prépare le dossier avec le moteur natif. Aucune ne lance d’inférence.

```bash
(
  set -eu
  "$BIN" providers refresh --provider ollama-cloud --catalog "$CATALOG"
  python3 scripts/prepare_lot4.py --binary "$BIN" --candidate "$SHA" \
    --instances "$PACK" --out "$WORK" --provider ollama-cloud \
    --catalog "$CATALOG" --model "$MODEL" --ceiling-microusd "$LIMIT"
)
```

En cas d’erreur réseau ou de prix absent, interrompre la préparation.
Exiger `admitted: true`, zéro inférence et les empreintes attendues avant
de passer à l’[exécution autorisée](#catalogue-et-autorisation-dune-cible-non-locale).
Le manifeste préparé est `$WORK/manifest.json`, la racine est `$WORK/run`.
L’exécution distante exige `--allow-paid` et le SHA autorisé. Aucun tarif
implicite ni conversion automatique EUR/USD.

### Exemple local

Utiliser un serveur llama.cpp sans facturation sur la boucle locale, un
modèle déjà chargé et un chemin de sortie neuf.

```bash
python3 scripts/prepare_lot4.py --binary "$BIN" --candidate "$SHA" \
  --instances "$PACK" --out "$WORK" --provider llamacpp --port 8080 --model "$MODEL"
"$BIN" campaign run --input "$WORK/manifest.json" --out "$WORK/run" \
  --authorize-candidate "$SHA"
"$BIN" campaign inspect --out "$WORK/run"
```

Le profil local borne chaque requête à 1 024 tokens de sortie et 120 s.
Une modification de cible ou du candidat constitue une expérience distincte.

Le rapport distingue une mission bloquée, une mission commencée en échec et
une livraison qualifiée. Garder les échanges bruts et les projets en privé.
Publier seulement les mesures expurgées et les premières causes d’échec.
Après correction du moteur, réserver de nouvelles instances avant de le qualifier.
