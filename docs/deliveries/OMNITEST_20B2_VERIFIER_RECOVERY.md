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
`scripts/test_campaigns.sh`, exerce le binaire réel avec serveur HTTP de boucle
locale : correction après codeur JSON et natif, critères immuables, code initial
conservé, preuves fraîches, rejeu sans dépense, mauvais correctif, hors-cible,
attentes ajoutées par le modèle, source altérée, observation absente, pause,
abort, absence d'autorisation, budget épuisé, HTTP 500 et processus tué pendant
l'appel. Les réponses et tarifs sont synthétiques.

```bash
bash scripts/test_campaigns.sh
# Suite ciblée après compilation du même binaire :
python3 -B tests/service/test_verifier_recovery_cli.py "$PWD/build/campaign-tests/nimfactory"
```

La syntaxe Python et Bash a été vérifiée localement. Nim n'est pas installé dans
l'environnement d'édition ; la compilation, les trajectoires du moteur et
l'empreinte du binaire doivent provenir de la CI du candidat. Aucun test vert
Nim ni test rouge initial exécuté n'est revendiqué à la rédaction de ce reçu.

## Limites

Opt-in uniquement ; pas encore de champ de manifeste de campagne ni nouvelle
omnicard payante. Une seule récupération par projet, sans réarmement automatique.
Les graphes ambigus, les dépendances indirectes, les corrections de modules
importés, les tâches multifichiers et les recettes typées sont refusés.
Les noms de tests/oracles usuels sont exclus ; ce filtre n'est pas une analyse
sémantique générale des programmes. Les copies de travail ne constituent pas une
sandbox système. Les devis restent des estimations, pas des factures garanties.
La livraison finale reste celle du moteur existant après requalification complète.
