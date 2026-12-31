# Lot 20b2 — récupération active bornée du vérificateur

Base : `391ba6359ef2f26cfff3f2aa56b3d435cf44c187`, après fusion de #120.
Le présent reçu décrit un candidat à qualifier, pas une homologation générale.
Aucun fournisseur réel ni campagne payante n'est exécuté pour ce lot.

## Comportement

Le service partagé `projectRun` peut traiter un échec comportemental de
vérification déterministe avec l'autorisation hôte explicite
`explicit_authorization: "deterministic_repair_once"` dans le payload du
`nimfactory.command-envelope/0.2`. Sans elle, les parcours historiques restent
inchangés. La projection `revision_candidate` du lot 20b1 n'autorise rien.

L'hôte exige un contrat explicite, un arbre accepté intact, les observations
résolues et vérifiées, un échec physique reconfirmé, un unique écrivain direct
mono-fichier, aucun coût/effet inconnu, une enveloppe tarifée suffisante et un
bail actif. Les pauses, abandons, approbations en attente et holds sont bloquants.
Le modèle propose uniquement un patch sur la cible déjà autorisée. Il ne peut
modifier ni les contrôles ni leurs attentes ni le plan.

La correction s'applique à une nouvelle copie. Tous les contrôles des étapes
terminées et du vérificateur en échec sont réexécutés sur des copies séparées.
L'identité de chaque arbre et observation est contrôlée. Les preuves historiques
ne sont pas réactivées : les reçus actifs sont remplacés par des preuves fraîches,
et les précédents sont conservés dans le reçu de récupération. Les fichiers
hors cible et le candidat initial sont préservés.

## Limite durable et reprise

Le `RunStore.beginCommand` existant réserve une commande interne avant l'envoi.
Son identifiant contient le SHA-256 du projet et ne dépend ni de la version du
plan ni du command_id extérieur. **Une tentative par projet** dans cette version,
pas une tentative par processus. Une sortie d'issue inconnue ou un arrêt brutal
laisse la commande active et bloque toute reprise automatique par run/resume.
Une réponse incorrecte connue consomme la tentative. Un nouveau command_id ne
réarme pas cette limite. Aucun nouveau journal financier n'est ajouté.

L'appel de réparation utilise les helpers existants de réservation, de devis,
de BrokerPort et de comptabilité. Le contrôleur ne réessaie pas le transport.
La récupération et la continuation restent dans le plafond de workflow demandé ;
le comptage est conservateur et inclut les interventions initiales de planification.
Une reprise d'un projet déjà en échec n'invente aucune intervention initiale.
Avec une seule action disponible, la réparation peut être vérifiée mais sa
réussite `verifier_recovery_pass` ne signifie pas que le projet est livré.

Les contrôles hôte sont relus avant l'envoi, après la réponse et avant adoption.
Une pause ou une modification concurrente du projet interdit l'adoption du
résultat tardif. Un coût déjà engagé reste enregistré dans le BudgetLedger,
même si le candidat ne peut plus être adopté. Les compteurs de consommation
ne sont pas des autorisations de reprendre une tentative incertaine.

## Organisation du code

Le blob historique de `project/pipeline.nim`,
`f03da3fd5de0e9e56a10fff79eb8f80c932108b0`, est déplacé **sans modification**
vers `pipeline_core.nim`. `pipeline_runtime.nim` inclut ce noyau et le nouveau
coordinateur pour partager ses helpers privés, sans dupliquer l'inférence.
`pipeline.nim` devient la façade commune : seule l'entrée run passe par le
coordinateur ; les autres services sont réexportés. La CI historique complète
reste nécessaire pour qualifier ce déplacement et ses consommateurs.

## Contre-épreuves ajoutées

`tests/service/test_verifier_recovery_cli.py`, raccordé à
`scripts/test_campaigns.sh`, comporte onze méthodes de test, dont plusieurs
sous-cas. Il exerce le binaire réel avec serveur HTTP de boucle locale :
correction après codeur JSON et natif, critères immuables, code initial conservé,
preuves fraîches, rejeu sans dépense, mauvais correctif, hors-cible, attentes
ajoutées par le modèle, source altérée, observation absente, pause, abort,
absence d'autorisation, budget épuisé, HTTP 500 et processus tué pendant l'appel.
Les réponses et tarifs sont synthétiques.

Les contre-épreuves complémentaires vérifient le plafond d'une seule action,
la pause opérateur pendant un envoi réellement observé, et la mutation de la
source pendant l'attente de la réponse. Les courses sont coordonnées par des
événements du serveur HTTP, pas par des temporisations supposant l'envoi acquis.
Elles exigent le refus de la réponse tardive, la conservation de la source,
le règlement de l'appel connu et l'absence de dépense supplémentaire au rejeu.
Un refus doit rester une réponse JSON avec un code de sortie positif, jamais
un arrêt par signal.

```bash
bash scripts/test_campaigns.sh
# Suite ciblée après compilation du même binaire :
python3 -B tests/service/test_verifier_recovery_cli.py "$PWD/build/campaign-tests/nimfactory"
```

## Historique de qualification

La première CI du candidat `d7ca84da5e3b8e9d554bf0574c23979ad3152052`,
[52870502457](https://github.com/ThomasValbret/nimfactory/actions/runs/52870502457),
a compilé le moteur et exécuté les suites historiques, mais a échoué dans le
nouveau banc. Onze autres jobs indépendants ont réussi. Ce résultat ne qualifie
pas le parcours de récupération.

Le journal du job `offline-campaigns` a permis de reproduire un SIGSEGV dans
`projectRunRecovering` : la reprise d'un projet déjà en échec appelait `.len`
sur le champ JSON absent `interventions`. Le correctif
`e2c1a8500f704c1f557de14f83003e47dd88fac1` utilise la collection vide effective
et donne aux refus une liste d'interventions vide. Aucun reçu d'exécution n'est
fabriqué pour remplir ce champ.

Le test de pause attendait également, à tort, que `run` réussisse pendant une
pause opérateur. Le correctif `7388f08d4538c26f5bcef53817ef624f66782502`
exige le refus existant (`ok=false`, `paused`, aucun envoi), ferme les pipes du
processus interrompu même s'il n'atteint pas le transport, et ajoute le plafond
d'une action. Le commit `1e3d1829ff5d745640da6fe085dfc5ca311bcc4f` ajoute les
contre-épreuves de réponse tardive décrites ci-dessus.

La [CI 52877249912](https://github.com/ThomasValbret/nimfactory/actions/runs/52877249912)
au SHA `34bbe122dde90c6e8ef71940efe00c686c83f630` a passé onze jobs indépendants
et toutes les méthodes du banc de récupération sauf la pause concurrente,
qui échoue dans ses deux sous-cas JSON/natif. Le résultat tardif est bien
refusé et le coût réglé ; le rapport est toutefois construit avant la
libération du bail, alors que le RunStore confirme la pause à cette libération.
Le correctif libère le bail avant de projeter l'échec post-claim et relit
l'état durable. L'acquittement transactionnel de la pause annonce désormais
`next_action=resume` sans remplacer le verdict d'exécution. Les tests
conservent leurs assertions et contrôlent aussi la demande avant réponse,
l'état SQLite après sortie, la préservation des étapes et le reçu rejoué.
Aucun changement des contrôles, quotas ou autorisations de récupération.

La qualification complète de ces correctifs reste à obtenir sur le dernier
SHA de la PR #121. Ne pas transposer les jobs verts d'une révision précédente,
ni un marqueur de fin de banc, en réussite du candidat courant. Exiger le code
de sortie nul de chaque suite et la réussite des contrôles obligatoires.
Aucune compilation Nim locale n'est revendiquée pour cette reprise.

## Limites

Opt-in uniquement ; pas encore de champ de manifeste de campagne ni nouvelle
omnicard payante. Une seule récupération par projet, sans réarmement automatique.
Les graphes ambigus, les dépendances indirectes, les corrections de modules
importés, les tâches multifichiers et les recettes typées sont refusés.
Les noms de tests/oracles usuels sont exclus ; ce filtre n'est pas une analyse
sémantique générale des programmes. Les copies de travail ne constituent pas une
sandbox système. Les devis restent des estimations, pas des factures garanties.
La livraison finale reste celle du moteur existant après requalification complète.
