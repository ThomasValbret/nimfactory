# Lot 4 — Banc de qualification généraliste et diagnostics locaux

Le 25 décembre 2026, sur la fusion de [#97](https://github.com/ThomasValbret/nimfactory/pull/97)
à `4a78426d797f172bfaf45e587a0c0c182abf0a62`.

**La qualification généraliste reste à faire.** Aucun modèle représentatif du
constructeur n’a exécuté les trois missions. Elles restent inédites pour les
modèles et leur taux de réussite est indéterminé.

Les deux petits modèles locaux ont servi à observer un dépassement de délai
et le rejet d’un plan. Ils sont exclus de la mesure d’autonomie. Leur échec
sur le cas public ne permet de classer ni les difficultés des missions, ni
les priorités du moteur. Les témoins hors ligne vérifient le banc et ses refus.

## Diagnostics locaux hors qualification

| Modèle local Qwen2.5-Coder Instruct Q4_K_M | Tentatives du broker | Entrée | Sortie | Durée du cas | Verdict |
| --- | ---: | ---: | ---: | ---: | --- |
| 3B | 1 | inconnue | inconnue | 120 279 ms | Délai HTTP de 120 s dépassé, issue inconnue |
| 1,5B, contrôle séparé | 1 | 883 | 251 | 66 994 ms | HTTP 200, plan rejeté avant édition |

Les deux exécutions ont utilisé le même binaire. Chacune a son dossier, son
identité de configuration, son registre et sa préparation à zéro appel. La
seconde a employé un autre modèle après l’arrêt du premier. Les deux sorties
du processus valent 3. La lecture ultérieure par `campaign inspect` correspond
exactement à chaque rapport de fin. Les captures des deux demandes contiennent
le brief public de préqualification. Aucun dossier d’exécution A, B ou C
n’a été créé et aucun de leurs briefs n’apparaît dans les requêtes.

- **3B.** La tentative reste réservée en état `unknown`. La réponse, l’usage
  et le coût de la tentative restent inconnus. Aucun rejeu. Les trois cas
  principaux restent `not_run`.
- **1,5B.** Le plan donne une chaîne pour `stdout_contains`, qui exige un
  tableau non vide. Il prévoit aussi une majuscule initiale contraire au
  résultat exact demandé. Corriger la forme seule laisserait donc une erreur
  de fond. Les compteurs de la réponse brute concordent avec la trace et le
  reçu du broker. Dépense fournisseur imputée de 0 micro-USD. Aucune
  réparation de code engagée. Les trois cas principaux sont `blocked`.
- **Interventions.** Aucune aide humaine pendant les deux exécutions.
  Aucun candidat accepté, aucune livraison, aucun oracle de mission lancé.
  Les compteurs de réparation restent inconnus pour le premier essai.
- **Budget.** Aucun appel Cloud et aucune dépense externe. Ces mesures CPU
  locales excluent l’électricité et le coût de machine. Aucune clé Ollama
  Cloud, aucun catalogue tarifaire vérifié et aucune autorisation de dépense
  liée à ce SHA n’ont servi à ces essais. L’enveloppe Cloud reste intacte.

Les essais de mise au point, exclus du tableau, ont servi à établir la
connectivité locale et les bornes du transport. Une connexion refusée et un
délai dépassé ont produit deux issues inconnues sur des binaires de travail.
Le plafond de 600 s a été refusé avant émission. Avec le 1,5B et le brief
court, un seul contrôle de présence de fichier a été proposé, rejeté après
847 tokens d’entrée et 173 de sortie. Le protocole définitif exige
explicitement l’exécution et la sortie exacte. Un essai préparatoire de cette
variante a reproduit la même erreur de forme que le contrôle final, avec
883 tokens d’entrée et 251 de sortie. Ces observations ne constituent
pas des répétitions indépendantes de qualification.

## Candidat et protocole

Le [candidat 61ab89e](https://github.com/ThomasValbret/nimfactory/commit/61ab89e66652b68dd0b0b21c95cce4f44f179a66)
a été compilé depuis un dépôt propre avec Nim 2.4.2 sous Linux amd64.
Le binaire et les oracles ont été figés avant la remise des instances au
constructeur. Le [reçu expurgé](../qa/lot4_2026-12-25/receipt.json) conserve
les empreintes, les révisions des poids, les options effectives du protocole,
les verdicts et les soldes du registre parent. Son empreinte couvre le JSON
UTF-8 compact à clés triées, sans le champ `fingerprint_sha256`.

| Objet | Identité |
| --- | --- |
| Arbre Git | `4b8a3f73413c367d5400fbae1511377602e4e9d5` |
| Binaire local, SHA-256 | `bac25c248a23d4e9f4c44f19381dc5e463796a8c1b322acced5bfc45aaff980a` |
| Paquet privé, SHA-256 | `cb0e537095e2d6c51ce902a8a198145f61c47fda0643ac06bc6911138cbfb9b9` |
| NimAgentLibrary | `7c8ce9233034fec7aa9743d30cd2a341a764c23a` |
| nimgraph | `ea802b771f04369fd9227ddc15984e25f15f5a81` |

Le serveur CPU `llama-cpp-python 0.3.38` a reçu les inférences par la boucle
locale, exclusivement via le broker du produit. Le contexte de 16 384 tokens,
la graine 41 et la taille de lot 512 sont communs. Le 3B utilisait cinq threads
de décodage et six de préremplissage, le 1,5B deux et trois. Ce protocole
ne permet pas de classer les performances relatives des modèles.

Une préqualification publique conditionne trois cas, dans un registre de
48 envois maximum et de 0 micro-USD. Le mode strict, `json_patch`, température
0, 1 024 tokens de sortie au maximum et aucun rejeu automatique ont été conservés.
Les oracles et les briefs restent dans le paquet privé de l’évaluateur.
Le paquet ne contient aucun corrigé. Voir le [guide de reproduction](../CAMPAIGNS.md#protocole-réservé-du-lot-4).

## Contrôles indépendants et limites

Chaque oracle a accepté un témoin fonctionnel jetable et refusé deux mutations.
Le troisième a exercé un vrai serveur HTTP, la saisie et les clics sous Chromium
140.0.7339.0 avec Playwright 1.62.0, et vérifié que l’interface affiche bien
la réponse du service. Les neuf contrôles ne sont pas des livraisons du modèle.

La CLI de la base rejetait le champ de livraison à la préparation. Les témoins
simulés de la [suite de campagnes](https://github.com/ThomasValbret/nimfactory/actions/runs/51796382887/job/160129544787)
vérifient la destination Git, l’amendement sur un plan déjà publié, la pause
après une étape, la reprise, le rejet par un oracle, l’invalidation d’une
mutation et la conservation des imputations sans nouvelle émission. Les
69 tests des sept suites Nim, les trois tests de préparation et les six
tests CLI sont passés. Les six tests CLI ont également été rejoués sur
le binaire local de mesure. Les [treize contrôles du candidat](https://github.com/ThomasValbret/nimfactory/actions/runs/51796382887)
ont réussi. Une nouvelle extraction du paquet a reproduit la préparation
des quatre cas, les empreintes des trois oracles privés et les deux modifications
locales, sans émission. Le préparateur refuse une sortie déjà utilisée et une
cible Cloud dépourvue de tarif et de plafond.

Deux résultats précisent les limites du banc.

- Sur un dépôt modifié, le moteur exige une base initiale propre pour la
  livraison automatique. L’ancien refus interrompait toute la campagne.
  Il devient un verdict explicite `delivery_base_refused`. Le témoin conserve
  le fichier modifié et le brouillon non suivi, sans les livrer ni les indexer.
  La capacité à modifier un tel dépôt en autonomie reste à construire.
- Des variables de clés fournisseur factices ont franchi le filtre des
  processus de vérification avant correction. Le candidat filtre les
  variables suffixées `_API_KEY`, les clés déjà protégées et le chemin
  du fichier de clés, y compris dans les surcharges. Les tests de commande
  et d’oracle passent. L’exécution de code produit exige toujours un
  environnement jetable isolé.

La [CI de la base](https://github.com/ThomasValbret/nimfactory/actions/runs/51792765380)
s’arrêtait dans les douze installations de Nim sur une archive illisible.
Le script CI vérifie désormais le SHA-256 et la révision du compilateur
officiel 2.4.2 hébergé sur GitHub. Les suites restent inchangées ou étendues.

Trois tâches de la [CI suivante](https://github.com/ThomasValbret/nimfactory/actions/runs/51798285068)
ont échoué en téléchargeant l’index public de Nimble. Le SDK épinglé a pour
seule dépendance Nim. Son installation et la suite F0 utilisent désormais le
compilateur déjà vérifié en mode hors ligne. Avec un cache vide, Nimble 0.26.2
demande encore de télécharger l’index. L’option `-n` décline cette invite.

### Contrôle complémentaire après gel

Sous Linux, un nom contenant une barre oblique inverse pouvait se confondre
avec un chemin imbriqué au moment de la copie. Le candidat mesuré refusait
alors le manifeste après avoir créé des fichiers de préparation. La correction
ultérieure rejette le composant ambigu à l’inventaire, avant la création du
répertoire de sortie. Le témoin public couvre le dépôt initial et le dossier
des modifications locales. Cette correction ne fait pas partie du
binaire mesuré. Les résultats des modèles restent attribués à `61ab89e`.

## Reproduction du candidat

Dans une copie dédiée du dépôt à la révision du candidat, exécuter les
commandes suivantes. Les essais hors ligne n’ont pas besoin du paquet privé.

```bash
bash scripts/fetch_sdk.sh
bash scripts/test_campaigns.sh
nim c -r --hints:off --warnings:off -o:build/lot4/test_check tests/project/test_check_runner.nim
nim c -d:release -d:ssl --hints:off --warnings:off --parallelBuild:6 \
  --nimcache:build/cache-lot4 -o:build/lot4/nimfactory src/nimfactory_cli.nim
build/lot4/nimfactory campaign version
sha256sum build/lot4/nimfactory
python3 -B tests/service/test_campaign_cli.py "$PWD/build/lot4/nimfactory"
```

## Qualification sur une cible représentative

Retenir un modèle capable de planifier, de produire des changements coordonnés
et de respecter les contrôles d’exécution dans la fenêtre de contexte prévue.
Figer son identifiant exact et ses options avec le candidat. Conserver la
préqualification publique obligatoire pour cette configuration. Une réussite
sur ce premier cas ouvre les missions sans les valider.

Sur la [révision 1b57792](https://github.com/ThomasValbret/nimfactory/commit/1b577922f84057362cac77738ae46b48fb903fa7),
la commande de métadonnées `providers refresh --provider ollama-cloud` a
retourné `transport_error` le 25 décembre. Aucun catalogue enregistré, aucune
inférence. L’environnement d’essai ne disposait pas de clé pour ce fournisseur.
La cible distante reste non exécutée. La [préparation sans inférence](../CAMPAIGNS.md#préparer-la-cible-ollama-cloud)
permet de contrôler la configuration dans un environnement équipé.

## Conséquences pour le lot 5

Conserver la priorité à l’autonomie multifichier et aux environnements réels.
Le plan mal formé du 1,5B fournit un exemple de rejet attendu. Il ne justifie
ni un changement de priorité ni un assouplissement des contrôles. Attendre
les premières erreurs reproductibles sur une cible représentative pour
choisir les mécanismes de réparation à privilégier.

Le refus d’un dépôt déjà modifié est, lui, reproductible sans dépendre du modèle.
Tester séparément la protection du travail local avant d’étendre la livraison.
Tout envoi d’issue inconnue reste en attente de réconciliation.
