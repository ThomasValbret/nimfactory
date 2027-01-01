# NimFactory · Audit du parcours agentique et proposition d’architecture

**1er janvier 2027 · Révision analysée [10a1b48](https://github.com/ThomasValbret/nimfactory/commit/10a1b48c9404950ad531e198e226d9785a709b24) · Document de décision et reçu d’audit**

[Interface](#interface) · [Parcours](#parcours) · [Étapes](#etapes) · [Diagnostic](#diagnostic) · [Architecture cible](#cible) · [Migration](#migration) · [Mesures](#mesures) · [Reproduction](#reproduction) · [Reçu](#recu)

## 1. Objectif identifié et décision proposée

NimFactory doit pouvoir prendre en charge une demande, produire un changement utilisable et **démontrer au destinataire que le comportement demandé existe dans ce qu’il reçoit**. L’utilisateur peut déléguer tout le chemin ou intervenir au niveau d’un plan, d’un agent, d’une modification ou d’un contrôle. Le degré de délégation doit pouvoir changer sans perdre le travail déjà vérifié.

**Recommandation principale.** Conserver les contrats, les reçus, les adaptateurs, les contrôles physiques et la livraison Git. Remplacer progressivement la coordination de projet par un moteur de transitions piloté par les obligations du brief. Faire du composeur, du plan proposé par modèle et des recettes trois entrées du même compilateur. Traiter la décision finale comme une transaction du moteur. Introduire le parallélisme d’abord sur les lectures et contrôles indépendants, puis sur des candidats isolés.

L’ordre de priorité proposé est le suivant.

1. Un succès exige des preuves sur la bonne version, sans effet incertain ni régression du travail propriétaire. Un refus explicable est préférable à une livraison erronée.
2. Maximiser les missions qualifiées sans intervention imprévue et réduire le délai jusqu’à cette qualification, échecs compris. Une étape plus rapide qui provoque trois reprises ralentit le produit.
3. À qualité et délai comparables, minimiser les tokens et le coût complet par mission qualifiée. Garder les plafonds de dépense et les permissions comme contraintes dures à tout instant.

**Quatre constats reproduits sur cette version**

- Une sortie sans le saut de ligne demandé obtient `done` avec le plan historique et échoue à l’oracle externe. Une comparaison exacte déclenche la réparation et restaure le résultat attendu (§4.17).
- Dans Studio, les cartes du composeur se superposent. Une fois la publication atteinte par le clavier, l’action proposée est refusée. Une recette minimale qualifiée bloque ensuite sur sa propre décision terminale (§2.2).
- Deux processus accédant directement au même registre fichier peuvent tous deux obtenir sa dernière place. Ce défaut de cohérence est indépendant des montants choisis. Aucun fournisseur réel n’a été utilisé (§4.8).
- Un contrôle de recette C refuse un résultat correct si la compilation dépose le binaire dans le périmètre haché. La recette et le vérificateur ont besoin d’un contrat commun sur les sorties de construction (§4.10).

Les 98 cas de bout en bout réussis hors ligne et les deux cas réservés aux API réelles (§10) délimitent la couverture existante. Les sondes complémentaires révèlent aussi deux désaccords historiques sur les verdicts après un HTTP 503 simulé (§4.12). Le premier lot doit rendre ces écarts reproductibles en CI.

### 1.1 Ce qui justifie la priorité

La [comparaison historique C19–C20](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/docs/qa/OMNITEST_20_ANALYSIS.md) fournit le meilleur signal produit disponible dans le dépôt. Ces essais portent sur d’autres révisions. Les mesures de ce jour sont hors ligne.

| Indicateur | C19 | C20 | Lecture |
|---|---:|---:|---|
| Positions qualifiées | 64/96 | 64/96 | Le total inclut les préqualifications et les défauts imposés. |
| Missions principales | 32/64 | 34/64 | Deux qualifications supplémentaires. |
| Missions autonomes | 17/48 | 19/48 | 39,6 % en C20, indicateur plus pertinent pour le builder. |
| Récupérations imposées, série principale | 15/16 | 15/16 | La récupération sur défaut fourni est nettement mieux maîtrisée. |
| Livraisons moteur refusées ensuite par l’oracle | 2/66 | 3/67 | Conserver la validation indépendante de la destination. |
| Envois réglés | 436 | 567 | Hausse de 30,0 % à total de qualifications constant. |
| Coût réglé estimé, micro-USD | 679564 | 904551 | Trois réservations restent ouvertes dans chaque série de mesures. |

Sur les 74 positions conclusives communes, 63 puis 60 réussissent. Les politiques et l’aléa ont varié ensemble. On ne peut attribuer cet écart à un mode de codage. **La capacité à extraire un bon contrat puis à résoudre une mission nouvelle mérite le premier investissement.** La [fiche 21](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/docs/qa/OMNITEST_FICHE_21.md) décrit un protocole, ses 96 positions et des objectifs. La fusion de #128 et les témoins locaux ne donnent aucun taux réel C21 pour cette révision.

### 1.2 Périmètre et niveau de preuve

- **Observé** signifie reproduit avec le binaire, Chromium ou un test du dépôt. Les commandes et limites figurent aux §9–10.
- **Lu** signifie établi par lecture des contrats et du code au SHA indiqué. Les liens et noms de fonctions permettent de retrouver les branches. Les risques qui en découlent sont qualifiés comme tels.
- **Historique** renvoie à un reçu existant. **Proposé** désigne l’architecture à construire, ses métriques et ses tests d’acceptation.
- L’audit porte sur les parcours et leurs frontières, avec lecture ciblée de leurs implémentations et reprise des bancs. Il ne certifie ni toutes les combinaisons de paramètres, ni la sûreté d’un environnement d’exécution hostile, ni la qualité d’un modèle réel.

[Document de travail v0.2](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/docs/WORKING_DOCUMENT.md) §§1, 3–5, 9 et compléments M12 et campagnes pris comme référence. [ARCHITECTURE.md](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/docs/ARCHITECTURE.md) est une proposition du 17 novembre. [AGENTS.md](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/AGENTS.md) et le [README](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/README.md) décrivent des jalons historiques. Les dates, pins de départ et projet de changement de licence du document de travail ne sont pas un état installé. Les deux pins actifs sont ceux de [SOURCE_REVISION](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/SOURCE_REVISION). Les écarts constatés restent consignés ici, sans modifier les références.

<a id="interface"></a>

## 2. Interface, IDE et workflow graphique

### 2.1 Ce que l’opérateur manipule

Le [serveur Studio](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory_studio.nim) est un binaire Nim natif. Il embarque le [shell](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/studio/shell.html), la feuille de style et le [client Nim compilé en JavaScript](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/studio/client.nim). Le script [build_studio.nims](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/scripts/build_studio.nims) construit le client puis le serveur. Dans ce SHA, `nimble studio` invoque le script de construction. Il faut ensuite démarrer le binaire avec un magasin et un identifiant. Le serveur écoute par défaut sur `127.0.0.1:8085` et vérifie Host et Origin. Le périmètre usuel est celui d’un opérateur local.

| Vue | Action et données | Limite observée ou lue |
|---|---|---|
| Workflows | Sélection de projet, état des étapes, dépendances, reçus, coût, décisions et actions. La fonction `graph()` produit des cartes avec les prédécesseurs. | Cette vue suit l’exécution. Le dessin modifiable est dans Compositeur. |
| Nouveau | `create_project` garde l’objectif comme intention en attente. `ask_plan` planifie le projet actif. Un éditeur JSON de brouillon subsiste. | Le texte annonce une planification enchaînée, mais `create_workflow` passe `thenAskPlan = false` (client, lignes 697 et 2066–2079). Le README limite encore l’entrée à un projet CLI. |
| Plan | Précisions, historique, hypothèses, révision, affectation, clarification de recette et publication de version. | Les questions facultatives portent une hypothèse. Les questions bloquantes suspendent la qualification de la recette. |
| Compositeur | Quatre types de nœuds, bibliothèque, connexion sortie → entrée, déplacement, rangement, inspecteur, JSON expert, import de recette et publication de brouillon. | Les arêtes expriment `depends_on`. Ports de données et paramètres avancés restent en JSON. Le dessin seul ne donne ni un plan actif ni des agents parallèles. |
| IDE | Zone source en lecture seule et candidat modifiable, onglets, recherche, coloration, diagnostics, journal, diff, sauvegarde clavier. | L’éditeur utilise une zone de texte. Pas de serveur de langage ni de terminal interactif sur ce chemin. [sources.nim](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/studio/sources.nim) borne notamment la liste à 600 fichiers et le fichier IDE à 256 Kio. |
| Code | Diff, fichier accepté et reçu de l’étape sélectionnée. L’accès à la source compare l’identité enregistrée à l’arbre servi. | Un diff et un fichier ouvert sont des éléments d’inspection. La preuve reste celle du contrôle. |
| Fournisseurs | Consultation et filtrage du catalogue, protocoles, modèles et tarifs. | Le bouton relit la projection. Le rafraîchissement du catalogue distant relève de `providers refresh`. La sélection effective dépend de la configuration de la requête. |

[Capture de l’IDE lors du test Chromium](audit-2027-01-01/ide.png) · [Guide fournisseurs](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/docs/PROVIDERS.md) · [Reçu du composeur](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/docs/deliveries/M12_P1_GRAPH_COMPOSER.md)

Le client poste une enveloppe sur `/api/command`, mémorise les commandes en session et demande un traitement asynchrone. HTTP 202 indique l’admission ou une commande déjà active. Le suivi relit le reçu par projet et identifiant, avec rafraîchissement toutes les 1 500 ms. Les requêtes d’observation, de mutation et de contrôle ont respectivement 8, 8 et 4 places serveur. Ce découpage permet de consulter ou d’intervenir pendant une opération longue. Il ne donne pas huit écrivains autorisés sur le même projet.

Les lectures passent notamment par `/api/projects`, `/api/snapshot`, `/api/command`, `/api/source`, `/api/ide/{files,file,search}` et `/api/providers`. La [projection du projet](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/application/project_view.nim) rapproche nœuds de recette, étapes et événements. Le [parcours cliquable](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/application/parcours.nim) regroupe **Proposition, Diff, Revue, Résultat, Reprise**. Ce sont des catégories d’événements. Elles peuvent manquer, revenir ou se chevaucher. Un passage par les cinq catégories n’est jamais une condition de clôture.

### 2.2 Trois ruptures successives dans le parcours graphique

**Observé, priorité immédiate.** Ces trois défauts se produisent à des frontières différentes. Un test qui s’arrête à la publication ne peut pas les couvrir tous.

| Frontière | Reproduction et localisation | Conséquence et correction à spécifier |
|---|---|---|
| Positionnement | Chromium 1600 × 1000, ajout de `prep`, `coder`, `verify`, `decision`. Les valeurs demandées sont x = 32 et y = 32, 182, 332, 482. Les quatre couples `offsetLeft, offsetTop` observés valent (0, 0). La console refuse les styles intégrés. [Serveur](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory_studio.nim#L391) et [client](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/studio/client.nim#L830). | `decision-1` intercepte le clic sur la sortie de `prep-1`. Appliquer les coordonnées numériques via les propriétés du DOM après montage, conserver la politique CSP restrictive et tester position, clic, déplacement et rechargement. |
| Publication | Par activation clavier des ports, sauvegarde et publication réussissent. État observé à v0, `workflow_draft_published`, étapes vides, prochaine action `publish_revision`. La commande proposée retourne `invalid`, code 2. [Publication du brouillon](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/workflow_composer.nim#L342) et [précondition de publication du plan](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/pipeline_core.nim#L2914). | Le brouillon publié écrit `typedRecipe` sans produire la `qualifiedExecution` requise. Sur projet neuf, `ask` sait qualifier la recette sans planificateur. Unifier la compilation et exiger que la qualification porte l’empreinte exacte de la recette publiée. |
| Décision | Avec une recette minimale admise sur un fichier existant, `verify_1` réussit. La suite renvoie `blocked`, code 3, motif **`step decision_1 is running`**. [Marquage en cours](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/pipeline_core.nim#L5520), [décision](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/pipeline_core.nim#L5891), [test de complétude](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/pipeline_core.nim#L2088). | Le nœud demande sa propre terminaison. Le composeur exige pourtant une décision terminale. Séparer validation des prédécesseurs et transaction de clôture. Un test positif devra aussi prouver l’arbre, les obligations et leurs observations. Supprimer simplement la condition serait insuffisant. |

![Les quatre nœuds sont présents dans le DOM. Seule la dernière carte est accessible à la souris.](audit-2027-01-01/composeur.png)

**Contre-épreuve dans le navigateur.** Une copie de la sonde, avec toutes ses assertions, a appliqué les dimensions et coordonnées en pixels via les propriétés de style après montage du DOM. Dans ce navigateur de test uniquement, les connexions à la souris, la modification du mandat, le déplacement, la sauvegarde et la publication passent. La politique CSP du serveur est inchangée. [Voir les cartes repositionnées dans cette expérience](audit-2027-01-01/positionnement-experimental.png). Ce résultat isole la première rupture. La sonde du dépôt s’arrête à la publication de la recette et ne lance pas le projet. La troisième rupture est confirmée tant en pas à pas qu’avec `project run` sur la recette minimale du §9.3.

### 2.3 Ergonomie et fidélité au moteur

- **Action suivante.** La fonction `projectCapabilities` redéfinit des conditions d’accès. `workflowStatus` reconstitue une décision et recherche même « non vide » dans des messages. `projectStepView` peut déduire un résultat de `compile_exit` et `has_proof` de `done` avec une empreinte. C’est une tension directe avec P6. Ces indicateurs d’interface ne modifient pas le verdict SQLite. Ils peuvent cependant laisser croire à une preuve plus forte que celle disponible.
- **Lisibilité.** Sur la capture IDE, le libellé clair du projet sélectionné est peu lisible sur sa tuile claire. Les termes Plan, Workflows, Nouveau et Compositeur distribuent des opérations voisines sur quatre espaces. Grouper la demande, le plan proposé et le graphe actif autour de la même version. Identifier visuellement toute version non exécutable.
- **Intervention.** Conserver les brouillons locaux lors du rafraîchissement. Afficher pour toute action refusée le prérequis, sa provenance et la commande de sortie. Distinguer « reçu introuvable », « commande en cours », « envoi incertain » et « livraison à réconcilier ». Une panne d’affichage ne doit déclencher aucun nouvel envoi.
- **Édition.** [projectEditCandidateFile](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/workflow_composer.nim#L444) exige version, référence et empreinte, copie le candidat, contrôle les identités avant écriture, mémorise la filiation et efface l’acceptation. Le nouveau candidat doit être inspecté. Montrer avant sauvegarde la liste des preuves que la modification rendra caduques.

<a id="parcours"></a>

## 3. Carte des parcours actuels

### 3.1 Quel moteur reçoit la demande ?

| Entrée | Chemin réel | Portée du résultat |
|---|---|---|
| `project run` ou Exécuter | [CLI](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/cli/cli.nim) ou HTTP → [composition](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/application/compose.nim) → [commandes](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/application/project_command.nim) → [projectRun](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/pipeline.nim) → coordinateur de récupération → boucle projet. | Peut créer un plan si absent, continuer un plan et tenter la clôture. |
| `project create/ask/revise/step` | Même application, opérations unitaires. `status` et `snapshot` sont des lectures distinctes. | Créer, planifier ou réussir une étape ne suffit pas à terminer une mission. |
| Recette typée ou brouillon graphique | JSON validé → recette → qualification → topologie → `ProjectStep` → moteur projet. | Un plan déterministe évite les appels au planificateur. Un codeur peut toujours appeler un modèle. Voir les ruptures du §2.2. |
| `validate`, `run --graph`, `resume --graph`, `inspect`, `events` | `newDemoRegistry`, `runDemoGraph` et `resumeDemoGraph` → [validateur](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/graph/validator.nim) et [exécuteur F5](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/runtime/executor/executor.nim). | Porte graphes, activations, ports, checkpoints, entrées pendantes et modes d’exécution. `completed` pour ce graphe ne qualifie aucun produit logiciel à lui seul. |
| `mission-fix` | [Pipeline de mission](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/mission/pipeline.nim) avec dépôt, symptôme, oracle, contexte, proposition, application, contrôle et récupération bornée. Routes API ou micro-correction locale. | Parcours historique spécifique. La CLI l’envoie à `runMission` hors de la commande projet persistante. |
| `campaign prepare/run/inspect/diagnose` | [Contrôleur de campagne](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/application/campaign.nim), registre partagé et commandes projet sous politique de l’évaluateur. | Mesure indépendante de cas préparés, y compris livraison selon options. La campagne ajoute ses exigences d’admission et de preuve. |

L’[adaptateur nimgraph](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/adapters/nimgraph/executor_adapter.nim) expose un exécuteur et une validation de DAG. Les ponts comptables, de bail et de décision humaine existent. Le code de composition courant lance le registre de démonstration pour `run --graph`. La recette Studio passe par [materializePlanFromRecipe](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/typed_recipe_workflow.nim#L268) et [nextActionableStep](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/types.nim#L813). Déduire le parallélisme du builder des possibilités de nimgraph ou des essais F5 serait une erreur.

### 3.2 Parcours nominal, bifurcations et arrêts

```mermaid
flowchart TD
  I["CLI ou Studio"] --> A["Admettre la commande et vérifier le reçu"]
  A -->|déjà connue| R["Rejouer le reçu ou signaler une issue active"]
  A -->|nouvelle| S{"Plan actif utilisable ?"}
  S -->|non| T{"Recette typée ?"}
  T -->|oui| Q["Qualifier capacités, ports, budget et questions"]
  Q -->|question bloquante| H["Intervention documentée"]
  H -->|précision| Q
  T -->|non| P["Contexte, proposition, admission du contrat"]
  Q -->|prête| V["Matérialiser et versionner le plan"]
  P -->|admis| V
  V --> B["Choisir la prochaine étape et acquérir le bail"]
  S -->|oui| B
  B --> D{"Type de travail"}
  D -->|préparer| E["Preuves de contexte"]
  D -->|écrire| C["Patch ou agent outillé sur candidat privé"]
  D -->|vérifier| K["Contrôles physiques"]
  C --> K
  E --> B
  K -->|échec| F{"Cause établie ?"}
  F -->|comportement| M["Réparer ou réviser sous limites"]
  M --> B
  F -->|environnement ou issue inconnue| X["Conserver et attendre une réconciliation"]
  K -->|succès| N{"Obligations restantes ?"}
  N -->|oui| B
  D -->|décision typée| Z["Décision actuellement auto-bloquante"]
  N -->|non| L["Recontrôler la pointe et demander le sceau au RunStore"]
  L -->|preuves insuffisantes| X
  L -->|done| Y{"Politique de livraison"}
  Y -->|par défaut| W["Candidat vérifié"]
  Y -->|livraison autorisée| G["Appliquer, vérifier la destination, journaliser le commit"]
  G -->|campagne avec livraison| O["Oracle indépendant final"]
```

Le diagramme simplifie les refus et les reprises. Une commande unitaire s’arrête à son propre reçu. Un échec de planification ne publie pas de plan valide. Pause, abandon, conflit de version, plafond, perte de bail et problème de livraison peuvent interrompre le parcours avant l’étape suivante.

### 3.3 Ce qui change selon le point d’entrée

Le tableau suit le builder projet. Les actions opérateur sont distinctes des opérations internes. La quatrième colonne décrit la poursuite d’un plan valide. La dernière indique ce que la campagne ajoute au parcours de sa mission.

| Opération | Brief neuf, `run` | Recette typée, `ask` puis exécution | Plan actif, `run` ou reprise avec exécution | Campagne |
|---|---|---|---|---|
| Créer séparément | Facultatif | Facultatif avec recette directe, projet actif pour le brouillon Studio | Déjà fait | Préparation et identités de cas requises |
| Publier un plan valide | Oui, par proposition et admission | Oui, qualification puis matérialisation | Seulement si révision ou changement d’objectif | Selon le type de mission |
| Appeler le planificateur | Usuel, sauf source de plan déterministe ou rejouée | Aucune inférence de planification pour la recette prête | Seulement si une planification est requise | Réponses réelles, simulées ou défaut fourni à distinguer |
| Revue du brief par modèle | Selon politique et récupération | Qualification de recette distincte | Si la révision l’exige | Vérifier le reçu de revue pour le cas |
| Préparateur spécialisé | Selon mandat | Nœud `prep` s’il est déclaré, spécialiste éventuel | Si le nœud à reprendre le requiert | Selon le plan |
| Agent qui modifie le code | Si modification nécessaire | Selon nœuds `coder` | Uniquement pour le travail restant | Cas autonomes et défauts imposés séparés |
| Attribution, budget | Bail avant effet, réservation avant envoi sur la voie projet équipée | Idem, sans envoi pour un contrôle pur | Reprise après contrôle des effets précédents | Enveloppes et périmètre communs en plus |
| Intervention humaine | Selon choix, doute ou permission | Questions bloquantes, approbations et outils selon politique | Selon la cause d’arrêt | Scénario d’amendement ou de pause s’il est imposé |
| Vérifier puis sceller | Requis pour `done` | Requis, avec blocage reproduit sur décision explicite | Preuve à jour requise sur la pointe | Prérequis de la qualification de mission |
| Matérialiser | Sur politique ou commande | Sur politique ou commande | Selon politique ou rapprochement | Obligatoire pour les scénarios de livraison |
| Oracle indépendant | Selon contrat et politique | Selon contrat et politique | Selon contrat et politique | Requis pour la qualification externe du résultat |

**Trois distinctions pratiques.** Une recette typée peut éviter la planification par modèle tout en commandant une écriture payante. Le mode pas à pas ne constitue pas un autre moteur. Une commande de reprise peut se limiter à observer ou réconcilier avant toute continuation.

<a id="etapes"></a>

## 4. Audit étape par étape

**Convention.** « Requis » désigne une condition du parcours précisé. « Conditionnel » indique son déclencheur. « Facultatif » signale un choix de l’opérateur ou de la recette. Les lignes `core` ci-dessous renvoient à [project/pipeline_core.nim](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/pipeline_core.nim), inclus avec le code de reprise dans [pipeline_runtime.nim](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/pipeline_runtime.nim).

### 4.1 Entrée, intention et attribution · requis pour une mutation projet

**Objectif.** Transformer une demande répétable en une seule intention durable.

**Interface et déroulement.** La CLI traduit les sous-commandes, accepte aussi une enveloppe stricte et génère un identifiant si nécessaire. Studio normalise la requête. Le contrat [CommandEnvelope](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/contracts/ports.nim) porte `command_id`, type, projet, version attendue éventuelle et charge utile. `executeCommand` appelle [beginCommand](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/runtime/journal/run_store.nim#L1193) sous `BEGIN IMMEDIATE`. Même identifiant et requête achevée donnent le reçu sauvegardé, sans nouvelle dépense. Une commande active ou d’issue inconnue renvoie `command_active`. Si l’identité de requête diffère, `command_conflict`. Le moteur vérifie ensuite les préconditions de version, exécute et termine le reçu.

**Échec et critique.** La sonde du §9.3 vérifie le rejeu et le conflit. Quand le contenu du fichier de recette change à chemin et identifiant identiques, le reçu initial reste rejoué. Cette propriété préserve l’idempotence. L’interface devrait afficher précisément quelle version des octets a été consommée. Répéter une ligne CLI sans conserver son identifiant produit une nouvelle intention. Certains champs, dont `cwd`, `worktree` et le répertoire d’artefacts, arrivent dans `ProjectRequest` en marge du payload usuel de `buildCliEnvelope`. Un chemin de recette peut désigner des octets différents. À l’admission, figer le contexte d’effet pertinent, traiter une reprise avec la référence d’origine et faire apparaître explicitement ce qui participe à l’empreinte.

### 4.2 Ouverture, création et reprise initiale · projet requis, création séparée facultative

**Interface.** `create_project` (core 2592) initialise le document, la racine et une intention. `ask_plan` peut partir d’un répertoire existant et d’un objectif. `run` peut appeler `projectAsk` si la version vaut zéro ou si le projet est absent. Le répertoire peut être vide. Une version déjà publiée est réutilisée. Une précision nouvelle peut déclencher `projectRevise`.

**Contrôles.** Le coordinateur public passe d’abord par [projectRunRecovering](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/verifier_recovery_run.nim#L452), puis par la boucle core 7884. Il traite les claims de réparation incertains. Le moteur vérifie notamment projet abandonné, pause, candidat édité, livraison inachevée, tentative inconnue et existence d’une exécution concurrente. Le [magasin projet](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/store.nim) définit des clés distinctes pour le run, l’étape, la planification et les interventions.

**Critique.** Sur un projet déjà avancé, réexprimer l’objectif, modifier des critères et reprendre le travail sont trois intentions différentes. Les rendre visibles dès l’entrée, avec aperçu de la révision et de son coût de reprise avant de toucher aux preuves.

### 4.3 Cadrage et contexte · requis avant les appels concernés

**Entrées.** Brief original, arbre courant, [recette de projet](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/recipe.nim) éventuelle dans `recipe.json`, `AGENTS.md`, instructions locales, exclusions, hypothèses et éléments du plan. Distinguer la recette de projet, qui fournit notamment des commandes et contrôles, de la recette typée, qui décrit la topologie.

**Déroulement.** [plan_context.nim](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/plan_context.nim#L654) fabrique une intention et classe les sources via [RepoMap](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/context/repomap.nim). Cas vide dédié. Pour une implémentation directe, exploration ciblée, chemins, état des étapes voisines et extraits bornés. Pour un codeur natif, message initial compact puis découverte via outils. [agent_knowledge.nim](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/agent_knowledge.nim) filtre faits et conventions par portée, recette, fraîcheur, provenance et exclusions.

**Critique.** Le contrat idéal du §5.6 du document de travail est plus riche que la consommation effective. `buildAskContext` construit un `Seed` mais le planificateur utilise les chaînes de prompt. Le [profil direct](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/agents/direct_profile.nim) réalise sa propre admission. Les fonctions `assemblePlanSeed` et `assembleStepSeed` acceptent un [cache de préparation](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/context/cache.nim) vérifiant lectures et absences. Aucune invocation de ces deux fonctions n’a été trouvée dans le chemin de production sous `src/`. Le banc mesure leur potentiel. Il faudra rapprocher fragments retenus, octets sérialisés au broker et usage retourné avant d’attribuer un gain au produit.

### 4.4 Construction du plan · requise si aucun plan actif, modèle conditionnel

**Route depuis le brief.** Le planificateur propose étapes, dépendances, affectations, cibles, mandat et critères. Les [contrats de plan](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/contracts/planning.nim) et le [codec de résultat](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/contracts/plan_result.nim) bornent la réponse. Le format compact dépend de `NIMFACTORY_COMPACT_PLANNING=1`. Une récupération de format encadrée peut être autorisée par `NIMFACTORY_PLAN_FORMAT_REPAIR=1`. Un échec conserve la consommation déjà engagée sous le bail de planification, même sans publication.

**Route par recette.** `attach_typed_recipe` ou `ask` avec recette vérifient structure, références et cycles. La [qualification](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/typed_recipe_compile.nim) résout capacités et bindings, ports obligatoires parmi les ancêtres et somme des budgets des nœuds. Elle retourne une raison de refus ou des questions bloquantes. `clarify_framing` rattache les réponses et réévalue les observations. `publish_revision` matérialise une qualification prête. L’entrée directe par `ask` avec recette prête peut produire v1 sans planificateur. Les choix facultatifs d’un plan ordinaire restent associés à une hypothèse non bloquante.

**Route graphique.** [validateWorkflowDraft](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/workflow_composer.nim#L40) vérifie identifiants, arêtes, cycles, rattachement aux décisions et ordonnancement des écrivains. Le brouillon a sa propre révision, une version de plan de base et une empreinte incluant la disposition. La publication compare le contenu exact et retire les champs d’interface avant conversion. Le graphe visuel est limité à 128 nœuds. C’est une limite d’édition paramétrable.

**Critique.** Le contrat du dessin peut être plus restrictif que celui de la recette importée. `checkPorts` teste le nom et l’ascendance du producteur, en utilisant une table par nom. Il ne compare pas le schéma produit au schéma demandé. La sonde §9 fait accepter un `check_results` de type incompatible. Autre écart, la qualification additionne les budgets déclarés mais la matérialisation crée un mandat commun `tooled`, agrège `files_likely` et ne transporte pas intégralement les limites individuelles vers le codeur. La résolution par défaut liste des capacités statiques, dont `broker = sim`. Exiger un reçu par nœud comparant déclaration, capacités réellement liées, limites effectives et périmètre d’écriture avant toute exécution.

### 4.5 Admission de l’objectif et des contrôles · niveau variable selon la route

**Requis pour le contrat explicite.** Séparer brief hôte et proposition. [admitObjectivePlan](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/objective_admission.nim#L67) examine les critères déclarés, les cibles attendues, leurs rattachements et les attentes concrètes. [objective_guard](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/objective_guard.nim) protège la clôture des objectifs de code explicites. Une présence de fichier ne démontre pas à elle seule une fonctionnalité. Des parcours historiques synthétisent encore le contrat, étiqueté `legacy_synthesized`.

**Conditionnel.** [brief_review](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/brief_review.nim) permet extraction séparée, citations du brief, inventaire et correspondance exigence → contrôles. Deux entrées et attentes discriminantes ou un oracle peuvent être exigés pour une variation. Le drapeau `NIMFACTORY_REQUIRE_BRIEF_COVERAGE=1`, une revue préexistante et certains chemins de récupération déclenchent la revue (core 3945, 4148, 4833). La campagne native nettoie l’environnement et active le format compact. Le mot « strict » employé pour une cible de campagne n’établit pas à lui seul que cette revue a eu lieu.

**Critique.** Une validation syntaxique complète peut laisser une exigence sans témoin discriminant. La revue par modèle est utile pour proposer des contre-exemples. Elle partage potentiellement le même modèle et ses angles morts. La preuve attendue reste une exécution indépendante. Exiger une ligne de traçabilité pour chaque obligation, même pour les recettes et reprises.

### 4.6 Versionnement et ordonnancement · requis pour exécuter

**Mécanisme.** Plan, étapes, mandats et obligations sont enregistrés avec leur version. [step_sizing](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/step_sizing.nim) peut fractionner des tâches en fonction du budget de sortie. La recette est triée topologiquement. `nextActionableStep` privilégie interruption, recontrôle tenu en attente, puis premier nœud prêt. Un dernier choix explicite permet de signaler une dépendance insatisfaite.

**Bornes.** Core 7962–7964 et 8123–8125 applique par défaut 8 tours et 2 révisions automatiques si aucune valeur positive ne les remplace. Le commentaire de `ProjectRequest.maxAutoRevises` annonce 1. Le compteur de tours est incrémenté en entrée de boucle. Une révision et un envoi ne sont donc pas des unités équivalentes. Le plafond atteint avec travail restant produit `step_ceiling`. Ces valeurs sont des réglages. Les rendre visibles ne justifie pas, à soi seul, de retarder une migration.

**Critique.** Un seul appel à `projectStep` avance par tour. Fractionner systématiquement les changements en fichiers peut rendre chaque état intermédiaire invalide. Conserver ensemble les modifications qui ne deviennent vérifiables qu’en bloc. Donner la priorité au travail qui débloque la prochaine preuve.

### 4.7 Attribution de l’étape et préparation déterministe · requise ou conditionnelle

**Requis avant effet.** L’étape est liée au projet, à la version, au nœud et à la branche. Le RunStore acquiert le bail avec propriétaire, tentative, échéance et epoch. Le moteur recharge le document, vérifie les dépendances et la version, renouvelle le bail et rejette un détenteur périmé. Il inscrit l’étape en cours avant l’effet (core 5239–5550). Un codeur natif inscrit aussi l’identité du candidat avant sa première mutation. La reprise n’a pas à déduire d’un processus disparu si l’envoi ou l’écriture a eu lieu.

**Conditionnel.** Un nœud typé `prep` constitue un dossier de préparation déterministe à partir des manifestes, des instructions, de l’identité de base et de références consultables. Il ne fait aucune inférence. Sur un `coder` typé, `needs_specialist`, un signal d’ambiguïté admissible et un adaptateur lié peuvent déclencher un [spécialiste en lecture seule](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/adapters/nimagent/specialist_runner.nim). Son observation enrichit le mandat. Son coût doit rester attribué.

**Critique.** Le marqueur initial de tentative distingue `deterministic_verify` des autres étapes avant d’aiguiller les kinds de recette. Une interruption de préparation typée peut ainsi laisser un marqueur générique ambigu. Encoder l’intention d’effet exacte, y compris « aucun modèle possible », avant tout bail d’exécution. Tester une coupure immédiatement après ce point.

### 4.8 Choix du rôle, du modèle et du budget · requis pour chaque inférence

**Interface.** [resolveRoleBinding](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/mission/provider.nim#L107) combine paramètres par rôle, paramètres globaux et défauts. La configuration distingue fournisseur, protocole, endpoint et modèle. Le profil actif borne les entrées, sorties, compétences et effets admissibles. Le [verrou de profil](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/agents/profile_lock.nim) est conditionné par les preuves fournies à la compilation. Une entrée de catalogue, un profil compatible hors ligne et une cible live qualifiée sont trois niveaux différents.

**Cycle.** Pour un appel direct, `callPlannedWithLedger` (core 284) demande une estimation au `BrokerPort`, réserve avant d’appeler le profil direct, puis rapproche la réponse. Pour une session outillée, [BrokerLlmProvider](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/adapters/nimagent/agent_builder.nim) intercepte chaque génération. Le [broker concret](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/adapters/nimagent/broker_adapter.nim) valide configuration, protocole, politique réseau et capacités. Un refus prouvé avant envoi permet la libération. Une réponse facturable peut être réglée même si son contenu est rejeté. Une issue incertaine garde une réservation ouverte. Un prix périmé ou manquant n’est jamais une facture nulle.

**Réglages et risques.** Les [défauts projet](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/budget/project_ledger.nim) sont 200 envois et `"10000000"` micro-USD. Le chemin direct initialise une réserve de repli à `"50000"` si le devis ne la remplace pas. Ces valeurs sont ajustables et ne constituent pas un blocage de l’audit. Une estimation ne garantit pas la dépense finale. La campagne ajoute un [courtier d’admission](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/application/campaign_broker.nim) autour de la même autorité.

**Observé à l’échelle du registre.** Sur un registre jetable, deux processus ouvrent le même état avant la première réservation. Avec un plafond d’un envoi, A obtient `rsv-A`, puis B obtient `rsv-B` sans rouvrir le registre. La relecture ne contient plus que B. Aucun appel n’a été émis. [file_ledger.nim](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/budget/file_ledger.nim#L66) déclare explicitement un partage dans le processus et `multiProcessLock: false`. Cela établit une perte possible à cette frontière. Cela ne démontre ni une double facturation réelle ni le franchissement des baux d’un même projet ou du verrou de campagne. La priorité est la cohérence de l’arbitrage entre processus, indépendamment de la valeur des plafonds.

Le [témoin de reprise](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/tests/service/test_verifier_recovery_cli.py#L327) teste avec succès une autre configuration. Un envoi en échec reste inconnu et réservé dans un processus ultérieur qui recharge le registre. Il est compatible avec la perte constatée sur deux vues ouvertes simultanément. Conserver les deux tests.

**Écart de couverture.** `withRequestCheckPorts` installe le registre projet sur les commandes CLI et Studio. Le chemin `mission-fix` appelle `callPlannedApi` ou `callLocalMicroPatch` par le broker, mais la lecture de `runMission`, `invokeModel` et `invokeRecovery` ne montre pas de réservation de projet équivalente. De même, core 296 accepte une requête interne sans ledger. Rendre la preuve de réservation obligatoire à la frontière d’envoi, en conservant la même autorité comptable.

### 4.9 Production de la modification · conditionnelle à une écriture

La [politique de sélection](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/types.nim#L781) traite d’abord le vérificateur déterministe, puis un choix hôte forcé, le mode de l’étape, celui du mandat et enfin le mode adaptatif ou le rôle. Une étiquette « adaptive » ne prouve aucun changement de stratégie au cours d’une tentative.

| Mode | Fonctionnement | Coûts et modes d’échec |
|---|---|---|
| `json_patch` | Le modèle reçoit le contexte assemblé et propose une décision structurée, une édition ou un ensemble multifichier. [apply.nim](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/mission/apply.nim) et core 2317 vérifient base, chemins, exclusions et ancres, puis appliquent sur un arbre isolé. | Adapté à un changement local bien caractérisé. Les ancres ambiguës, le JSON invalide, une troncature ou un état déjà conforme exigent un diagnostic différent. |
| `tooled` | [coder_step.nim](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/coder_step.nim) prépare une base Git privée, sélectionne les fichiers et construit un `AgentSpec`. L’adaptateur lie les outils au candidat. La boucle du SDK exécute les opérations autorisées. Le moteur observe les fichiers réellement changés et le diff. | Précieux quand les lectures suivantes dépendent des précédentes. Plus de tours possibles, avec risque de redécouverte. Un agent suspendu peut laisser un candidat vérifiable sous conditions. |
| `deterministic_verify` | [deterministic_step.nim](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/deterministic_step.nim) exécute les contrôles admis sur une copie identifiée. Aucun agent, aucune écriture de code. | L’échec fournit une observation et peut ouvrir la récupération spécifique du §4.12. |
| Rejeu ou défaut fourni | Réponse enregistrée ou proposition scellée fournie par l’hôte dans un scénario contrôlé. Application et vérification restent physiques. | Sert au diagnostic et à la mesure de récupération. Séparer ces résultats de la création autonome. `inject/` reste dans les fixtures. |

**Modalités du codeur natif.** Les profils dépendent des fichiers manquants et des commandes autorisées. Un profil de tâche peut restreindre le plafond d’outils ou de sortie. Le défaut d’itérations vaut 12, la demande explicite est bornée à 16, certains mandats frais mono-fichier à 8 avant application des plafonds de profil. La commande restreinte n’est pas systématiquement disponible. Les gardes relisent l’état avant les effets et l’envoi. L’autorisation d’un outil sensible est distincte de l’approbation humaine d’une étape.

**Critique.** Conserver les deux stratégies, comparer le nombre de lectures utiles, les envois par proposition vérifiée et le délai jusqu’à la première erreur reproductible. Éviter la sélection d’un mode par simple taille du dépôt. Le facteur décisif est la quantité d’information encore inconnue pour satisfaire la prochaine obligation.

### 4.10 Contrôles sur le candidat · requis pour une preuve

**Entrées.** Critères de l’étape, recette hôte, contrôles finaux, arbre identifié, délais et données d’essai indépendantes. [verify.nim](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/verify.nim) traduit critères et recettes. Le [CheckRunner](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/adapters/checks/check_runner.nim) exécute et conserve l’observation. Les [contrats](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/contracts/checks.nim) distinguent type, statut d’exécution, résultat et référence d’arbre.

- Un contrôle structurel peut prouver la présence d’un artefact. Un comportement demande une observation discriminante. Une sortie non vide, une route commentée ou un retour HTTP isolé ne suffisent pas.
- [command_case](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/contracts/command_cases.nim) transporte arguments, délais, sortie attendue, données figées et éventuellement entrée standard. Les parcours typés incluent Python et Node, ainsi que compilation séparée et exécution pour Nim et Go. Le runner conserve les pièces physiques utiles au diagnostic.
- Un oracle est extérieur à l’arbre modifiable. Il contrôle le résultat observable. En qualification, les assertions et données réservées restent hors du contexte du codeur.
- `verifyStepCriteria` mesure l’identité avant et après. Une mutation invalide les résultats actifs et conserve les observations pour diagnostic. `snapshotAcceptedTree` enregistre un arbre accepté. Le prochain changement part de cette pointe, sauf reprise explicitement liée à un autre candidat.

**Critique.** [tree_id.nim](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/tree_id.nim) trie les chemins et hache chemin, taille et contenu. Les segments `nimcache`, `build`, `.git`, `inject`, `.nimfactory` et `__pycache__` sont exclus. Les modes exécutables et la toolchain ne sont pas inclus dans ce manifeste. Définir par contrat ce qui est livré, notamment pour un binaire ou un script dont le mode importe. Journaliser à part plateforme, compilateur, configuration, entrées et permissions. L’isolement d’un répertoire n’établit pas à lui seul un confinement du programme ou du compilateur.

**Faux refus reproduit sur une recette C.** Hors du groupe de tests sélectionné par la CI, [test_recipe_v02.nim](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/tests/project/test_recipe_v02.nim#L164) échoue deux fois à la ligne 209. GCC compile le programme correct à la racine du candidat. Le programme retourne 0 et affiche `hi nimfactory`. Le nouveau fichier `c_echo` change l’empreinte de l’arbre. [verifyStepCriteria](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/verify.nim#L1705) invalide donc les preuves, conformément à sa garde. Une copie de la sonde dirigeant uniquement la sortie et les références du binaire vers `build/c_echo` réussit avec toutes les assertions d’origine. Ce résultat porte sur la recette testée. Il serait incorrect d’en déduire une impossibilité de compiler du C.

**Décision à prendre.** Le contrat de construction doit distinguer sources immuables, espace de travail éphémère et livrables désignés. Compiler dans un dossier de sortie neuf hors des sources. Sceller dans un manifeste distinct tout exécutable à livrer avec son mode, son empreinte et sa provenance. Lancer les tests du binaire sur cette identité et vérifier sa conservation à destination. Conserver un témoin qui tente de changer une source pendant un contrôle et doit toujours être refusé. Étendre les exclusions globales du hachage masquerait le problème.

### 4.11 Supervision et révision · conditionnelles aux résultats

**Décision hôte.** Le [superviseur](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/supervisor.nim) examine le contrat après une étape, avant certains échecs et avant la clôture. Il peut vérifier qu’une étape précédente a déjà satisfait l’objectif, notamment en cas de proposition identique. Un vérificateur déterministe attendu ne doit pas être court-circuité. La supervision peut décharger des étapes couvertes par une preuve globale. Le sceau appartient toujours au RunStore.

**Révision.** `revise_plan` prend une modification de demande ou un blocage motivé. [reflection.nim](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/reflection.nim) traite plans complets, deltas et changements de stratégie admissibles, compare les actions, borne les répétitions et conserve les résultats encore couverts par leurs dépendances. Les [identités d’exigences](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/objective_requirements.nim) distinguent contenu des obligations et version du plan. L’amendement explicite des contrôles par l’opérateur est séparé d’une proposition du modèle. La protection documentaire historique de type README est limitée aux anciens parcours synthétisés.

**Critique.** L’équivalence structurelle repère des boucles simples. Pour une reprise coûteuse, demander l’identifiant d’une information nouvelle, la branche du diagnostic qu’elle écarte et le test qui tranchera. Afficher séparément « exécuté », « déjà couvert par telle preuve », « invalidé » et « sans essai ». La disparition d’un nœud du plan ne doit pas faire disparaître son exigence.

### 4.12 Échec, récupération et intervention · conditionnels

Le diagnostic doit indiquer quelle ressource peut encore progresser. Quatre sources de vérité interviennent ici, pour des questions différentes. Le RunStore porte le travail, le BudgetLedger porte les tentatives, les artefacts portent les observations et Git porte l’état de la destination.

| Observation | Action actuelle à rechercher dans le reçu | Quand interrompre l’automatisme |
|---|---|---|
| Réponse tronquée, format ou ancre inexploitable | Récupération ciblée si éligible, diagnostic de proposition, éventuel redimensionnement ou révision. | Même refus sans progrès, plafond, issue de facturation incertaine. |
| Proposition sans changement | Recontrôler le contenu existant si le travail est déjà présent. | Aucune preuve de conformité ou mandat incohérent. |
| Compilation effectivement échouée | Réparation de compilation distincte d’un échec fonctionnel, sur le candidat rejeté. | Compilateur absent, processus non lancé, contrôle invalide ou intégrité perdue. |
| Écart comportemental local | Sur contrat explicite éligible, une correction limitée au fichier déclaré, puis tous les contrôles originaux. | Écart hors cible, plusieurs responsables possibles, assertion modifiée ou essai épuisé. |
| Vérificateur déterministe en échec | Option `deterministic_repair_once` du coordinateur public. Reconstitution de l’échec, contrôle du budget, du mandat et de l’arbre. Une revendication durable, réparation puis nouvelle vérification. | Non autorisé, recette typée, échec non reproduit, version modifiée, historique de claim ou budget inadmissible. |
| Contrôle indisponible | `check_recovery_required` ou `fix_check_config`. Conserver candidat et critères. Après correction de l’environnement, un `step` explicite peut recontrôler sans modèle. | Aucun correctif de code à commander pour une erreur d’infrastructure. |
| Arrêt pendant l’effet | `resume` inspecte les baux et l’état. Avec bail actif, pas de duplication. Une récupération après expiration peut enregistrer `interrupted` et une issue inconnue. | Un envoi inconnu ne devient pas gratuit. Réconcilier aussi le candidat et l’effet local avant une nouvelle mutation. |
| Demande humaine | `pause` demande un arrêt sûr. `pause_after_step` ajoute une attente liée à l’étape réussie. `confirm_response` concerne un outil. `approve_step` et `reject_step` concernent le travail. `reassign_step` change une affectation. | Un rejet, une décision manquante ou `abort` ne donnent aucune preuve positive. Une reprise ne doit pas élargir le mandat. |

**Précisions.** Le [périmètre de réparation du vérificateur](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/verifier_repair_scope.nim) peut inclure plusieurs sources déjà achevées du cône de dépendances pour des cas Python admis. Il limite alors le contexte à 4 fichiers, 16 000 octets par fichier et 32 000 pour la requête, avec une seule cible de correction. La [coordination](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/verifier_recovery_run.nim#L113) recalcule et recontrôle. Un défaut imposé déjà fourni à une campagne suit un autre protocole.

**Critique.** Les décisions sont réparties entre refus d’application, vérification, réflexion, superviseur, `projectRun` et le coordinateur externe. L’option `resume --execute` et le bouton de reprise Studio peuvent relancer le coordinateur si le diagnostic le permet. Distinguer visuellement « examiner l’interruption » et « continuer avec droit d’appeler le modèle ». Toute pause de confort doit également être distinguée d’une approbation obligatoire. Tester qu’une approbation obligatoire ne peut être contournée par une simple reprise.

**Divergence de contrat reproduite.** Le [test historique d’étape](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/tests/project/test_step_contract.nim#L67) fournit une réponse à propositions multiples puis un HTTP 503 à la tentative de récupération. Il exige `multi_proposal_refused` à la ligne 88. Le [traitement du refus](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/pipeline_core.nim#L6525) conserve la cause mais positionne aussi le marqueur d’épuisement. La [mise à jour de l’état](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/pipeline_core.nim#L1847) donne alors la priorité à `recovery_exhausted`.

Une seconde exécution instrumentée juste avant l’assertion donne `refuse_code=multi_proposal`, `recoveryAttempted=true`, `wrote=false`, deux appels simulés et `nextAction=revise`. La divergence porte sur le verdict public. Le reçu n’indique aucune écriture. Spécifier séparément le motif initial, le résultat de la reprise, l’issue de facturation et l’action admissible. Versionner le changement de contrat et tester l’absence d’écriture et de nouvel envoi non autorisé dans les deux cas. Un échec de transport mérite un diagnostic propre avant d’engager une révision du plan.

**Même panne de transport sur la voie mission.** Dans [test_noop_recovery.nim](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/tests/mission/test_noop_recovery.nim#L102), les six premiers blocs passent. Après une proposition sans changement puis un HTTP 503 simulé, le dernier bloc attend `model_failed` et obtient `api_unavailable` à la ligne 117. Une copie instrumentée confirme deux appels, `recoveryReason=noop` et une récupération tentée. [runRecovery](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/mission/pipeline.nim#L129) choisit `api_unavailable` quand le fournisseur est marqué indisponible. Les entrées initiales des deux sondes diffèrent. Leur point commun est la perte de lisibilité quand un seul verdict doit porter la cause, l’état de l’API et la possibilité de reprendre. Les deux tests historiques restent rouges. Décider du contrat public avant de faire évoluer ces voies.

### 4.13 Clôture · requise pour annoncer `done`

**Séquence ordinaire.** Une fois les étapes épuisées, contrôler la fraîcheur, les fichiers obligatoires et la complétude. En cas de dérive, recontrôler ou signaler `proof_stale`. Dériver les obligations finales depuis la version du plan. [runFinalChecksOnFrozen](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/delivery.nim#L486) vérifie la pointe. Le moteur écrit les résultats et peut persister l’état intermédiaire `verified`, puis vérifie encore l’identité de l’arbre avant [tryMarkDone](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/runtime/journal/run_store.nim#L1124).

**Règle.** Dans la transaction, [enforceDoneInTxn](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/runtime/journal/run_store.nim#L171) et [evaluateDone](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/contracts/checks.nim#L226) exigent un identifiant final, des contrôles obligatoires non vides et valides, une observation pour chaque réussite exécutée sur cet arbre, aucun contrôle différé sur cet arbre. L’état et l’événement `run.done` sont inscrits ensemble. Une sortie d’agent, un code HTTP ou la fin d’une commande ne suffisent pas.

**Limite de la garantie.** La transaction valide les preuves enregistrées pour le run et l’arbre. L’appel `tryMarkDone(runId, finalTree, mandatoryChecks)` ne reçoit ni bail, ni version attendue, ni empreinte du contrat. Il reçoit la liste obligatoire du demandeur. Le contrôle physique de fraîcheur précède l’ouverture de la transaction. La sonde du §4.17 ne met en évidence aucun défaut d’atomicité à cette frontière. Le faux succès observé a une cause sémantique. Lier dans cette même transaction version, epoch, révision d’état, empreinte des exigences et manifeste immuable. Recalculer les obligations depuis l’autorité persistée.

### 4.14 Inspection et livraison · selon politique

**Défaut `build_and_verify`.** Un arbre candidat vérifié peut rester à part. Examiner `accepted_tree_ref`, `accepted_tree_hash`, `materialized_local` et la projection de livraison. Le champ historique `delivered_tree` peut être un alias du candidat. Afficher « candidat vérifié » tant qu’aucune preuve de destination ne s’applique.

**Parcours contrôlé.** `inspect_candidate` établit le périmètre et les différences. `preview_candidate` exécute la prévisualisation ou l’oracle choisi sur l’identité inspectée. `accept_candidate` accepte cette révision. `deliver_local` engage l’application locale. `rollback_local` concerne une livraison déjà établie, sous garde du commit et de l’état courant. Une édition crée une autre identité et impose une nouvelle inspection.

**Cas important de la voie contrôlée.** En l’absence d’obligations finales, [projectDeliverLocal](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/product_commands.nim#L234) distingue explicitement `delivered_preview_only`. Un commit peut suivre la prévisualisation contrôlée alors que `destination_verified` reste faux. Le [test M11](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/tests/project/test_m11_etape2_delivery.nim#L579) le vérifie. Montrer la portée de l’acceptation humaine avant de demander cette commande.

**Parcours automatique.** `deliver_local_on_success` tente la matérialisation après la réussite de la mission. La [livraison locale](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/local_delivery.nim#L1013) exige une base et des obligations, compare la pointe, contrôle l’index et les conflits, sauvegarde les préimages et applique le delta géré. Les contrôles de mission portent aussi sur la destination. Si installés par l’hôte, les contrôles indépendants préalable et transactionnel interviennent respectivement avant tout effet de livraison et sur la destination appliquée avant commit. Le contrôle final de campagne peut encore refuser la livraison.

**Panne.** Le [journal d’effet](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/store.nim#L137) lie la commande, le bail, les phases et l’identité de l’effet. `reconcile_delivery` examine un commit potentiellement déjà réalisé. `restore_delivery` vise une application partielle récupérable. Une incertitude sur le système de fichiers bloque les opérations incompatibles. Ces actions se distinguent du retour arrière volontaire. L’acceptation locale reste distincte d’une publication distante.

**Critique.** Publier trois dimensions indépendantes dans toute interface, avec l’identité de preuve correspondante. Une mission peut être terminée dans le moteur, non matérialisée et non évaluée par un tiers. Un commit peut exister avec une qualification externe refusée. La réduction à un voyant unique masque ces cas.

### 4.15 Qualification, comparaison et apprentissage · facultatifs pour une mission, requis pour une revendication produit

- [CAMPAIGNS.md](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/docs/CAMPAIGNS.md) précise la préparation du candidat propre, de ses entrées et cibles, le catalogue, les modes et les oracles. Le run exige l’autorisation du candidat. Une cible payante exige une enveloppe et une autorisation séparée. Une préqualification s’applique à la combinaison testée. Les scénarios avec amendement peuvent imposer `ask → revise → pause_after_step → resume`. Les autres peuvent invoquer `run` directement.
- Les séries se partagent le même registre. Sans isolation explicite, l’inconnu arrête la progression. Une isolation admissible limite le domaine d’arrêt au périmètre attesté. Elle ne liquide pas la réserve et ne transforme pas le bilan global inconnu en succès. Le verrou de campagne sérialise l’accès. [CASE_BUNDLES.md](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/docs/CASE_BUNDLES.md) distingue synthèse et preuves privées.
- [Comparaison](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/catalog_compare.nim), [amélioration](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/recipe_improvement.nim) et [commandes produit](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/product_commands.nim) articulent pistes, observations, proposition, évaluation sur un autre cas et promotion autorisée. Comparer des pistes existantes ne lance pas automatiquement une course. Une convention obsolète doit pouvoir être invalidée.
- **Critique.** La comparaison utile porte sur les mêmes exigences, la même base et des oracles comparables, en incluant les pistes abandonnées. Un fait local vérifié peut accélérer une nouvelle étape. Une généralisation de méthode exige un autre cas et une décision explicite. Aucun apprentissage automatique depuis une trace privée brute.

### 4.16 Trace positive observée de bout en bout

Dossier vide, projet `hello`, commande `run-01`, deux réponses locales imposées par [WireFixture](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/tests/service/test_campaign_cli.py). Demande « Créer hello.py qui affiche exactement bonjour suivi de LF. »

| Point de passage | Observation réelle |
|---|---|
| Prise en charge | Baux du run et de la planification, événement `project.ask`. Intervention `ask → plan_ready`. |
| Écriture | Bail d’étape, `project.step_running`, `project.mandate`, `project.step`. Intervention `step:create_hello → pass`. |
| Contrôles | `file_exists:hello.py`, `program_runs` et `stdout_exact:bonjour` marqués `passed`. |
| Sceau | `run.done`, libération du bail puis `command.completed`. Empreinte `30d7cf4b2f8329d20dbcecc8777e3c48c8bd568cff5ac424ea6ca9cb3b9d0f88`. |
| Résultat physique | Exécution séparée du fichier accepté → octets `bonjour\n`. Source vide et `materialized_local=false`. |
| Rejeu | Même empreinte et `replayed=true`. Deux requêtes HTTP locales au total avant comme après. Le champ historique `provider_calls_this_command` reste à 2. Pour l’incrément, utiliser `new_provider_calls` et le registre. |

Cet exemple démontre l’enchaînement. Il illustre aussi une différence de précision. La chaîne attendue par le [plan fourni](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/tests/fixtures/mock_llm/objective_contract_plan.json) est `bonjour`. La vérification des octets avec LF provient ici de l’exécution séparée. Pour une demande sensible au séparateur, imposer un contrôle exact des octets et un témoin négatif sans LF.

### 4.17 Contre-épreuve observée, puis récupération

Même demande, même environnement et même première proposition de plan dans les deux premières lignes. La deuxième réponse du faux fournisseur enlève le saut de ligne dans les deux dernières lignes. Dans la troisième expérience, la cible est explicitée et le contrôle est changé avant l’essai. Une troisième réponse est disponible pour réparer. L’[oracle réservé](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/tests/fixtures/campaigns/hello_oracle.py) est exécuté après le moteur sur l’arbre accepté.

| Variante | Octets finaux | Appels locaux initiaux + rejeu | Verdict moteur | Oracle extérieur |
|---|---|---:|---|---|
| Plan de référence et code conforme | `b'bonjour\n'` | 2 + 0 | `done` | 0, conforme |
| Même plan et code sans LF | `b'bonjour'` | 2 + 0 | **`done`** | **1, refus** |
| `command_case` avec LF, code sans LF puis réparation | `b'bonjour\n'` | 3 + 0 | `done`, `local_repair_attempted=true` | 0, conforme |

Le deuxième arbre porte l’empreinte `594e08454dc99eb9e137b49fb0d106d0339640b58fbce7df53fd5e2a6f1bed68`. La troisième exécution retrouve exactement le premier arbre. [check_runner.nim, lignes 912–919](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/adapters/checks/check_runner.nim#L912) applique `strip()` à l’attendu historique et à la sortie après normalisation CRLF. Le [cas de commande](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/contracts/command_cases.nim) permet d’exprimer l’égalité exacte ici.

**Diagnostic.** La transaction a correctement scellé les contrôles déclarés. La perte d’information a lieu entre le brief et la sémantique du contrôle. Augmenter le nombre de réviseurs ou de tours ne la corrige pas. Distinguer dans un nouveau contrat `bytes_equal`, `text_normalized` avec règle nommée et `contains`. Continuer à décoder les contrats historiques sous leur version d’origine. Exiger une preuve de compatibilité avant de lier leur contrôle à une exigence exacte. Refuser ce plan ou le renforcer avant la première écriture. Ce témoin démontre une possibilité et la valeur d’une réparation ciblée. Il ne mesure aucune fréquence de défaillance en production.

<a id="diagnostic"></a>

## 5. Diagnostic transversal et arbitrages

### 5.1 Ordre de traitement

| Ordre | Impact et degré de preuve | Première décision | Critère de sortie |
|---|---|---|---|
| 1 · Fidélité | Faux succès reproductible (§4.17). Risque sur toute route dont le contrat perd une propriété du brief. | Versionner les comparateurs et la couverture. Geler les obligations avant de coder. | L’exemple incorrect ne peut plus être qualifié. Les témoins T1 à T3 restent refusés. |
| 2 · Workflow | Trois ruptures reproduites (§2.2) et ambiguïté des ports (§4.4). | Réparer le positionnement, compiler la version publiée et traiter la décision comme clôture. | Un même graphe fonctionne à la souris, au clavier et par commande, jusqu’à une preuve et un refus négatif. |
| 3 · Effets | Mise à jour perdue du registre isolé (§4.8). Plusieurs chemins d’admission et des paramètres implicites. | Centraliser l’admission de tout envoi et l’atomicité par périmètre avant d’autoriser plusieurs écrivains. | Deux processus, une place, au plus une autorisation. Coupure après envoi, aucune répétition aveugle. |
| 4 · Conduite | Le sélecteur traite un pas à la fois. Une vérification peut détecter tardivement un défaut global. | Programmer d’abord les observations qui lèvent l’incertitude dominante, puis le travail indépendant. | Délai de qualification réduit à couverture constante, sur missions nouvelles et amendées. |
| 5 · Coût | Gains contrastés du banc (§8.2), intégration incomplète du contexte préparé. | Mesurer le message effectif, conserver uniquement les fragments utiles et réutilisables. | Moins de tokens par réussite, sans dégrader les deux objectifs primaires. |

Les deux premières corrections peuvent être préparées indépendamment. Les valeurs de plafonds faibles signalées ne bloquent aucune d’elles. Les quantités relèvent du paramétrage. La conservation des réservations est une propriété du moteur.

### 5.2 Où le coût de changement s’accumule

Au SHA audité, 153 fichiers Nim suivis sous `src/` totalisent 59 364 lignes, commentaires compris. Le répertoire `project/` en porte 23 239, soit 39 %. Le seul `pipeline_core.nim` en porte 8 689. [pipeline_runtime.nim](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/pipeline_runtime.nim) inclut plusieurs fichiers dans une unité de compilation. Cette mesure localise les responsabilités à séparer. Elle ne mesure ni la vitesse ni la qualité du code.

| Principe du document de travail | Ce qui protège déjà le produit | Écart concret ou contrôle à conserver |
|---|---|---|
| P1 · Preuve | Sceau transactionnel, vérification de pointe, mutation surveillée. | La force de la preuve dépend du contrat. Inclure les modes et les entrées pertinentes dans l’identité du livrable. |
| P2 · Ports | Adaptateurs du SDK, de nimgraph, du broker et du stockage. | [verify.nim](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/verify.nim#L4) importe l’adaptateur de contrôles, le stockage et `osproc`. Le cœur inspecte le type concret `FileBudgetLedger` aux lignes 299, 5984 et 7424. Déplacer ces choix dans la composition. |
| P3 · Autorités | Le SDK peut déléguer l’inférence à Factory. | Le [broker par défaut](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/mission/provider.nim#L59), les valeurs par thread de vérification et les [variables de campagne](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/application/campaign.nim#L200) compliquent l’isolation. Capturer un contexte immuable par run et rendre les ports requis explicites. |
| P4 · Attribution | Commandes durables, baux, identité des tentatives et rapprochement Git. | Lier les entrées externes résolues à la commande et conserver les résultats tardifs pour diagnostic sans leur laisser publier une nouvelle version. |
| P5 · Mesure | Réservations, prix et issues inconnues représentés. | Cohérence interprocessus et couverture de toutes les routes à éprouver avant accélération. |
| P6 · Surfaces | Service commun et reçus consultables. | Les hypothèses de la projection et la prochaine action invalide du composeur doivent disparaître au profit d’actions admissibles calculées par le moteur. |
| P7 · Régression | Témoins défectueux et corpus figés. | Ajouter des mutations génériques sur unités, normalisation, ordre, persistance, environnement et identité de livraison. Garder les termes propres aux missions hors du moteur. |
| P8 · Reçu | Historique de campagnes et preuves de version. | Conserver les dénominateurs et l’indépendance de l’évaluateur. Ne pas attribuer un résultat historique à un nouveau binaire. |

**Divergence à signaler.** Le §3 du document de travail numérote la culture du reçu P8. Les instructions du dépôt rangent à la huitième place l’absence de métier câblé et exigent aussi le reçu séparément. La numérotation ci-dessus suit le document de travail. Les deux exigences sont conservées.
<a id="cible"></a>

## 6. Architecture cible proposée

### 6.1 Une unité de décision, plusieurs adaptateurs

Conserver un **monolithe modulaire Nim**, utilisable localement, avec des processus enfants isolés pour les effets. Le besoin principal est la cohérence entre preuve, budget, candidat et livraison. Les placer sous des services distants indépendants ajouterait des cas d’incertitude avant d’avoir mesuré une limite de capacité locale. Les interfaces internes permettront d’isoler ultérieurement un exécuteur si les mesures l’imposent.

```mermaid
flowchart TB
  U["CLI · API · Studio · campagne"] --> A["Service de commandes et de lectures"]
  A --> C["Compilation du brief, de la recette ou du graphe"]
  C --> D["Décision pure et ordonnancement"]
  A --> D
  D --> T["Transaction du RunStore"]
  T --> J["Événements et reçus"]
  T --> O["Effets à réaliser, baux et epoch"]
  T --> L["BudgetLedger, réservation atomique"]
  J --> P["Vues et actions admissibles"]
  P --> U
  O --> H["Exécuteurs par capacité"]
  H --> B["Agents et BrokerPort unique"]
  H --> W["Candidats isolés et Git"]
  H --> K["Contrôles et oracles externes"]
  B --> R["Observations attribuées à leur origine et artefacts identifiés"]
  W --> R
  K --> R
  R --> D
```

Le diagramme exprime des responsabilités. Une observation doit avoir une provenance vérifiable par le moteur, liée à l’exécuteur autorisé et au bail. Aucune nouvelle infrastructure de signature n’est requise. Chaque tour de génération d’un agent passe lui aussi par l’admission transactionnelle. Le compilateur peut demander une proposition de plan au moyen d’un effet. Il ne contacte jamais directement un fournisseur.

| Frontière proposée sous `src/nimfactory/` | Entrée → sortie | Décision sur l’existant |
|---|---|---|
| `contracts/` | Objets versionnés, ports et erreurs typées | Étendre les contrats actuels avec fixtures de compatibilité. Aucun type fournisseur au centre. |
| `application/` | Commande, contexte résolu → réponse, flux de reçus | Conserver la composition et les enveloppes. CLI, Studio et campagne ne transportent que les politiques autorisées. |
| `planning/` | Spécification, base, capacités → questions ou plan compilé | Réunir admission de l’objectif, recettes, graphe et révision. Donner un seul sens à publier. |
| `execution/` | État, commande ou observation → transition et demandes d’effets | Extraire les décisions de `projectStep`, de la supervision et de la reprise. Fonctions déterministes dépendant des contrats. |
| `runtime/` et `budget/` | Transition sous préconditions → version, bail, réservations, commandes à exécuter | Garder RunStore et BudgetLedger, une seule transaction locale quand les deux doivent changer. |
| `agents/`, `context/` et `adapters/` | Mandat limité → proposition, diff, observation, usage | Conserver les adaptateurs, injecter les services. Le SDK reste seul responsable de sa boucle d’outils autorisée. |
| Vérification et livraison | Manifeste + exigences → preuves, application et réconciliation | Isoler la règle de décision des processus de test et de Git. Conserver les préimages et la récupération actuelles. |
| `studio/` et vues de lecture | Projection versionnée et actions disponibles → commandes | Remplacer les heuristiques de verdict par des champs explicites du service. |

**Choix d’ordonnanceur.** Implémenter une seule opération de sélection du travail prêt. Comparer à comportement constant le tri actuel et l’adaptateur nimgraph sur des graphes enregistrés. Retenir nimgraph pour la topologie si les identités, dépendances et reprises sont équivalentes. L’exécuteur retenu n’obtient aucune autorité supplémentaire sur les effets. Ne jamais faire courir deux ordonnanceurs sur le même run. Maintenir le chemin de démonstration isolé pendant la migration.

### 6.2 Contrats minimaux à spécifier avant de générer le code

Les noms suivants constituent une proposition de conception. Ils ne sont pas des champs acceptés par la CLI actuelle.

| Objet | Contenu minimal à figer | Invariant |
|---|---|---|
| `RequestSnapshot` | `command_id`, empreinte sémantique, projet, version attendue, brief exact, racines résolues, base, recette et politique | Rejouer sans relire un fichier devenu différent. Une intention modifiée exige une nouvelle identité. Ne conserver aucun secret dans les empreintes exposées. |
| `Obligation` | Identifiant stable, citation et position, portée, caractère obligatoire, exemples, contre-exemples, règle de comparaison, provenance, éventuelle hypothèse | Toute clause obligatoire est couverte ou porte un motif bloquant. La proposer, la modifier et la vérifier sont des pouvoirs distincts. |
| `CompiledPlan` | Version, parent, empreintes des exigences, de la recette exécutable et des capacités, nœuds, ports, dépendances et contrôles finaux | Un déplacement graphique change la mise en page uniquement. Un changement de sens impose une nouvelle qualification. |
| `WorkItem` | Nœud, obligations, lectures, écritures permises, outils, budget, contrôles et stratégie de reprise | Pas d’écriture partagée implicite. Ports liés par producteur, nom, schéma, version et cardinalité. |
| `EffectIntent` | Identité stable, type, run, version, base, tentative, périmètre, réservation éventuelle et clé d’idempotence | Un seul détenteur admis. Un changement d’epoch retire l’autorité d’écrire sans effacer l’effet précédent. |
| `Observation` | Effet, arbre avant/après, commande réelle, exécuteur, entrées, environnement, statut d’exécution, résultat, artefact et usage | Une attente non exécutée, un processus non lancé et une assertion fausse ont des issues distinctes. |
| `DecisionReceipt` | Version, obligations restantes, preuves valides, états de clôture, livraison et qualification, actions disponibles avec motif | Chaque action proposée est admissible à cette version. Une concurrence ultérieure produit un conflit explicite avec état à relire. |

Exemple de passage de la demande à un test dans la cible, réduit à une exigence de la contre-épreuve.

```json
{
  "id": "o2",
  "quote": "exactement bonjour suivi de LF",
  "required": true,
  "observable": "stdout",
  "comparator": "bytes_equal",
  "encoding": "utf-8",
  "expected": "bonjour\n",
  "reject_examples": ["bonjour", "bonjour\r\n", " bonjour\n"],
  "check_ids": ["c2"]
}
```

Le compilateur relie ici `c2` à une commande avec code de sortie attendu, environnement et limite de temps. Vérifier séparément la cible demandée et le fichier effectivement exécuté. Les contre-exemples sont des tests du comparateur. Les données réservées de l’évaluateur restent hors du plan accessible au codeur.

**Compatibilité.** Versionner explicitement chaque contrat. Garder la convention du dépôt pour les montants, temps, identifiants et empreintes JCS + SHA-256. Rejeter champs inconnus, ambiguïtés de liaison, cycles ou dégradations silencieuses. Une migration qui ne peut restituer le sens exact marque la preuve à refaire. Ne pas rétroactivement altérer un reçu.

### 6.3 Cycle de décision et garanties de reprise

Proposition de réducteur pur. L’horloge, l’entropie, les versions et les observations sont des entrées explicites. Le journal garde le résultat de la décision. Les noms ci-dessous sont du pseudocode.

```text
decide(state, input, policy) -> Transition
  if duplicate(input)                 return priorReceiptOrConflict
  if stale(input, state)              return staleReceipt
  if hasUnresolvedEffect(state)       return reconcileWithinScope
  if pausedOrAbandoned(state)         return allowedControlActions
  if missingBindingOrObligation       return clarifyOrProposePlan
  if newFailure(input)                return diagnoseAndChooseNextProbe
  if readyWorkExists                  return scheduleIndependentWork
  if missingProofOnFinalTree          return requestFinalChecksOrBlock
  if allRequiredProofsAdmissible      return requestTransactionalSeal
  return blockedWithReason
```

Chaque condition est évaluée sur l’état intégrant l’entrée admissible. Les commandes de contrôle, le rapprochement et les lectures restent accessibles quand une mutation est suspendue. La livraison est un cycle distinct, déclenché par un sceau acquis et une politique autorisée.

1. **Admettre.** En transaction courte, vérifier l’identité de commande et la version, l’absence d’effet incompatible et le droit d’agir. Sauver la transition, les intentions d’effets et leurs clés. Dans le cas d’un envoi, réserver sur toute la chaîne des plafonds avec l’autorité unique. En cas de conflit, tout annuler.
2. **Exécuter.** Acquérir la demande persistée avec bail et epoch, revérifier les gardes immédiatement avant effet. Exécuter hors transaction. Distinguer travail purement local, modèle, outil, contrôle et matérialisation. Un nouveau tour modèle dans une session existante nécessite sa propre réservation avant émission.
3. **Rapprocher.** Enregistrer l’observation avec comparaison de version et d’epoch. Un résultat tardif peut régler une dépense attestée. Il ne peut pas promouvoir un candidat devenu caduc. Une coupure après un possible envoi sans réponse conserve `unknown`. Réconcilier par preuve du fournisseur si disponible ou par décision documentée. Ne jamais promettre une exécution exactement une fois d’un service externe.
4. **Sceller.** La décision de recette est une barrière sur ses prédécesseurs. Dans une transaction, revalider version, obligations, preuves réussies liées à la pointe, absence d’effet incompatible et préconditions humaines. Fermer la barrière et le run ensemble. Elle ne s’attend jamais elle-même. Refuser toute preuve issue d’une autre base ou d’un contrôle mutateur.
5. **Livrer.** Comparer base propriétaire, index et manifeste. Appliquer le delta autorisé avec préimages durables, vérifier sur la destination, effectuer le commit si autorisé, contrôler l’identité et exécuter l’évaluation indépendante prévue. Lors d’une reprise, observer le commit et les fichiers avant de choisir de finaliser, restaurer ou demander une décision.

**Persistance proposée.** Ajouter à l’implémentation SQLite existante des enregistrements versionnés pour intentions d’effets, réservations et références de preuves. Contraintes uniques sur identité de commande dans sa portée, identité d’effet et tentative de réservation. La même unité de travail peut recevoir les opérations du BudgetLedger sans dupliquer sa logique dans le RunStore. Un périmètre partagé par plusieurs projets exige une seule autorité de stockage pour tous ces projets. Si leurs bases sont distinctes, sérialiser l’admission auprès du registre commun et rapprocher les intentions durables avant reprise. Interdire toute hypothèse de transaction atomique entre bases indépendantes.

**Migration du registre.** Pour un périmètre au repos, figer le registre source, exporter soldes, tentatives et réservations ouvertes, recalculer la conservation par niveau et bloquer la bascule en cas de divergence. Basculer un seul propriétaire. Une lecture historique reste possible sur le fichier figé. Un retour après nouveaux envois exige de rapprocher les soldes actuels sous verrou.
### 6.4 Autonomie adaptative orientée par les preuves

Le prochain travail dépend de ce qui manque pour conclure. Pour chaque obligation, enregistrer la dernière observation utile, la question encore ouverte, l’action la moins coûteuse qui peut trancher et la raison pour laquelle une intervention humaine deviendrait indispensable.

| Situation observée | Décision par défaut | Signal qui change la stratégie |
|---|---|---|
| Recette qualifiée et contrôles entièrement déterminés | Vérifier immédiatement la base. Si elle satisfait déjà la demande, fournir les preuves sans écriture artificielle, sous réserve d’une politique autorisant l’absence de delta. | La demande exige une modification explicite ou la base ne passe pas. |
| Petit changement local, cibles et exemples connus | Plan court, un mandat cohérent et un patch borné. Préparer les contrôles avant l’appel. | Ancre ambiguë, contrat manquant ou dépendance inconnue → lecture ciblée. |
| Dépôt inconnu, modification transversale | Explorer interfaces, tests et points d’entrée en lecture seule. Définir d’abord un test de bout en bout et une tranche exécutable. | Les lectures n’apprennent plus rien ou plusieurs modules peuvent progresser indépendamment. |
| Défaut reproductible | Donner au réparateur le delta pertinent, le constat, la reproduction minimale et les obligations à préserver. Nouvelle exécution ciblée puis toutes les preuves finales. | Même empreinte d’échec et aucune nouvelle donnée → changer d’hypothèse, réviser ou arrêter avec diagnostic. |
| Divergence de spécification | Choisir et consigner une hypothèse réversible pour une préférence secondaire. Regrouper les questions qui changent l’acceptation, la permission ou un effet irréversible. | Réponse du propriétaire → nouvelle version, invalidation ciblée et reprise. |
| Panne hors du code | Contrôler disponibilité, intégrité, autorisations ou issue de l’effet. | La restauration de la ressource permet la reprise. Un défaut d’infrastructure ne justifie pas une nouvelle génération de code. |

**Modèles.** Séparer protocole, profil qualifié et choix à l’exécution. Pour chaque rôle, filtrer d’abord sur capacités requises, politique de données, autorisations et prix utilisable. Classer ensuite par réussite indépendante et délai observé sur tâches comparables. À preuve insuffisante, appliquer le profil validé par le propriétaire. Un changement de modèle est une tentative attribuée et motivée. Le diagnostic d’un échec sémantique peut justifier une revue indépendante. Une erreur de codec déterministe doit d’abord recevoir une correction de format bornée.

**Boucle de progrès.** Sauver l’empreinte du triplet contrat, candidat et diagnostic. Un nouveau tour doit réduire les obligations en suspens, produire une hypothèse testable différente ou apporter une observation nouvelle. Conserver la meilleure pointe vérifiée et le candidat rejeté qui explique l’échec. Donner au superviseur un droit explicite de retour à cette pointe, sous nouvelle version si nécessaire. Les plafonds de tours et de coût protègent en dernier ressort. Ils ne constituent pas une stratégie de pilotage.

### 6.5 Accélérer le chemin critique sans invalider les résultats

1. **Mesurer avant de répartir.** Décomposer la durée en attente de bail, lecture, inférence, outils, copie, compilation, contrôle, réparation et livraison. Identifier la chaîne de dépendances qui commande réellement la fin. Démarrer en premier le contrôle peu coûteux qui peut invalider une hypothèse chère.
2. **Lectures et contrôles d’abord.** Préparer simultanément l’index du dépôt, les capacités et les tests indépendants sur un instantané immuable. Allouer un répertoire temporaire, un cache de compilation compatible, des ports et une base d’essai par tâche qui en a besoin. Garder une file équitable entre projets et une limite par ressource. Annuler les tâches devenues inutiles sans perdre leur coût déjà engagé.
3. **Écrivains ensuite.** Ne lancer en parallèle que des mandats dont les ensembles d’écriture sont disjoints et sans dépendance de lecture croisée connue. Une portée inconnue impose la sérialisation. Un candidat privé par tentative, tous issus d’une base identifiée. Vérifier les accès réellement observés et les fichiers créés et supprimés.
4. **Intégrer.** Appliquer dans un ordre déterministe sur la pointe courante avec comparaison de base. Si une lecture, une absence attendue ou une zone d’écriture a changé, invalider le résultat concerné et rejouer le travail nécessaire. Un conflit non résolu conserve les deux candidats. Interdire l’écrasement implicite.
5. **Prouver l’ensemble.** Exécuter tous les contrôles exigés pour le verdict sur la pointe intégrée, y compris les interactions entre branches. Les preuves individuelles restent des aides au diagnostic. Une seconde variante spéculative d’agent est réservée à une hypothèse concurrente explicite et un budget admis. Comparer les candidats sur les mêmes exigences.

**Exemple.** Un changement de format impose un lecteur et un exporteur compatibles. Stabiliser un contrat de données et un exemple d’aller-retour, puis distribuer lecteur et exporteur sur deux arbres si les interfaces restent fixes. Tester chacun, intégrer et exécuter l’aller-retour sur la même pointe. Si l’exporteur change le contrat, invalider le travail du lecteur qui y était lié. Un résultat composé de deux observations issues d’arbres différents ne peut sceller la mission.

### 6.6 Mémoire, économie de tokens et confinement

- **Préparer une fois.** Le contexte est un manifeste de fragments typés. Pour chacun, enregistrer source, empreinte, zone lue, raison d’inclusion, visibilité, coût estimé et date de validité. Livrer d’abord obligation, préconditions, interface utile, exemple et dernier échec. Charger le reste à la demande via les outils autorisés.
- **Réutiliser précisément.** Clé du cache de préparation fondée sur requête, version de politique et de sélection, profil, fichiers lus, absences et répertoires énumérés. Vérifier les dépendances avant réemploi. Un fichier auparavant absent, un changement de recette ou une permission retirée invalident le résultat. Les index et artefacts de compilation réutilisables accélèrent le travail. La clôture conserve ses obligations d’exécution.
- **Éviter la répétition.** Rattacher les grands journaux à une référence, transmettre un extrait avec lignes utiles et une procédure de consultation. Séparer instructions stables et delta du tour. Mesurer les octets et tokens de chaque message effectif, outils, tentatives de récupération et synthèses inclus. Distinguer estimation locale, usage rapporté et cache facturé.
- **Séparer les mémoires.** État de run autoritaire dans le RunStore, conversation bornée dans l’agent, preuves dans les artefacts et conventions de projet promues par décision documentée. Ne jamais rendre une consigne exécutable par sa simple présence dans un journal ou un fichier lu.
- **Limiter les effets.** Appliquer le profil d’accès aux outils dans la boucle SDK et au processus de vérification via l’adaptateur d’exécution. Restreindre secrets, réseau, ressources et écritures. En l’absence du confinement requis, retourner une indisponibilité explicite. Oracles et données réservées résident hors de l’espace accessible au builder. Les diagnostics publics ne reproduisent pas les traces privées.

### 6.7 Studio comme poste de commande

Un écran principal par projet, avec quatre vues synchronisées sur `plan_version`, candidat et dernière séquence d’événement.

| Vue | Action directement utile à l’opérateur | Garantie attendue |
|---|---|---|
| Demande | Choisir l’objectif, les permissions et la destination. Consulter exigences et hypothèses. | Les choix engageants sont visibles avant le premier effet. Les autres choix ont une valeur par défaut expliquée. |
| Graphe | Passer du plan généré à l’édition du même graphe, comparer deux versions, relier des ports compatibles et simuler l’admission. | Validation côté service avec cause par nœud. Disposition séparée. Déplacement, zoom, clavier, sélection et annulation locale testés. Aucun coût fournisseur pour une simple édition. |
| IDE et preuves | Naviguer de l’obligation au contrôle, à son observation, puis au diff et à la ligne. Comparer source, candidat rejeté, pointe acceptée et destination. | Toute sauvegarde crée une nouvelle identité. Montrer les preuves invalidées et la prochaine vérification. |
| Exécution et livraison | Voir temps, coût connu, réservations, état de la file et intervention utile. Suspendre, reprendre, approuver ou réconcilier selon les droits. | Trois statuts distincts pour le moteur, la matérialisation et l’oracle. Toutes les actions proviennent du même service que la CLI. |

Pour le suivi, réutiliser les événements durables avec curseur, reprise après déconnexion, déduplication et relecture d’un instantané si le curseur est périmé. Garder une interrogation périodique de secours. L’opérateur peut quitter l’IDE et reprendre en CLI sans relancer le travail. Une exigence non prouvée doit indiquer l’observation manquante et le premier geste qui peut la produire.

### 6.8 Ce que le projet frère peut fournir

La comparaison porte sur le [pin Factory](https://github.com/ThomasValbret/NimAgentLibrary/tree/7c8ce9233034fec7aa9743d30cd2a341a764c23a) et [main de NimAgentLibrary consulté](https://github.com/ThomasValbret/NimAgentLibrary/tree/7d8af1aa3ead10208aec5b5240f386e64a3aacd9). Les deux déclarent `0.5.1`. À ce relevé, 621 commits sont accessibles depuis le second et absents du premier. Sous `src/`, le diff touche 188 fichiers, avec 26 315 insertions et 1 278 suppressions. Le numéro de version seul n’établit pas l’interchangeabilité.

| Composant à évaluer sur une branche de qualification | Utilité envisageable | Témoin à imposer |
|---|---|---|
| [read_recall](https://github.com/ThomasValbret/NimAgentLibrary/blob/7d8af1aa3ead10208aec5b5240f386e64a3aacd9/src/nimagent/context/read_recall.nim) et [catalogue_forecast](https://github.com/ThomasValbret/NimAgentLibrary/blob/7d8af1aa3ead10208aec5b5240f386e64a3aacd9/src/nimagent/context/catalogue_forecast.nim) | Rappeler des lectures documentaires déjà effectuées et suggérer des sources autorisées. | Même tâche, droits inchangés, invalidation sur changement, mesure des relectures et tokens nets. |
| [react_observer](https://github.com/ThomasValbret/NimAgentLibrary/blob/7d8af1aa3ead10208aec5b5240f386e64a3aacd9/src/nimagent/diagnostics/react_observer.nim) | Lire un segment borné de journal pour comprendre une boucle d’outils. | Aucun appel ni effet au rejeu. Corrélation par tentative et occultation des informations privées. |
| [tools/confinement](https://github.com/ThomasValbret/NimAgentLibrary/blob/7d8af1aa3ead10208aec5b5240f386e64a3aacd9/src/nimagent/tools/confinement.nim) | Composer explicitement les primitives de confinement de commandes de l’hôte. | Backend réellement actif sur la plateforme, refus attesté hors portée, perte d’autorisation en cours d’exécution et indisponibilité testées. |
| [goal_verifier](https://github.com/ThomasValbret/NimAgentLibrary/blob/7d8af1aa3ead10208aec5b5240f386e64a3aacd9/src/nimagent/workspace/goal_verifier.nim) | Aider un agent à savoir quand remettre son candidat à Factory. | Une réussite SDK isolée ne donne jamais `done`. Le moteur réobserve la pointe. |

**Limite d’intégration.** Lecture comparative uniquement. Garder les pins en vigueur pour la refonte initiale. À SHA candidat explicite, compiler les adaptateurs, rejouer les profils, les refus d’outils, le comptage de chaque génération, les annulations et les reprises. Adopter une capacité à la fois si elle réduit une responsabilité interne mesurée. Écarter tout second chemin d’appel, de mémoire durable de projet, d’ordonnancement ou de verdict. Aucune dépendance ajoutée par cet audit.
<a id="migration"></a>

## 7. Migration incrémentale et critères d’acceptation

### 7.1 Lots réversibles

Chaque lot commence par un vecteur rouge et ses observations attendues, puis une modification au niveau du contrat concerné. Les identifiants des lots ci-dessous sont locaux au présent audit.

| Lot | Périmètre de changement | Vecteur qui autorise la suite | Retour arrière |
|---|---|---|---|
| A · Référence | Automatiser les sondes du §9 et instrumenter les durées. Exporter le bilan par voie d’entrée et par livraison. | Reproduire les écarts actuels avant modification. Figer les cas sains, les défauts et les coûts inconnus. | Instrumentation désactivable, aucun changement de décision. |
| B · Fidélité | Comparateurs versionnés, obligation → contrôle, vérification de portée et d’identité à la clôture. | Texte exact avec LF, sans LF, CRLF, espace, sortie vide permise ou interdite selon contrat. Compilation C et mutation interdite des sources distinguées. Un plan plus faible est refusé ou renforcé avant effet. | Les anciens lecteurs conservent leurs schémas. Une exigence devenue impossible à prouver reste en attente. |
| C · Studio et recette | Corriger la position des nœuds, la qualification, les types de ports, la décision terminale et les actions disponibles. | Graphe à quatre nœuds, mouvement et rechargement, publication, version active, exécution simulée, oracle et rejeu. Ancienne version et mauvais schéma refusés. | Désactiver l’édition nouvelle en conservant brouillon et recette exportables. |
| D · Autorité d’effet | Enveloppe résolue, contexte de run explicite, admission obligatoire, registre partagé et reprise. Inclure les chemins de mission historiques. | Deux processus, baux expirés, réponse tardive, panne avant/après envoi et commit Git ambigu. Aucune dépense silencieusement effacée. | Bascule par périmètre au repos après rapprochement (§6.3). |
| E · Compilateur et réducteur | Émettre le même plan intermédiaire depuis les trois entrées. Extraire décisions de sélection, de révision et de clôture. | Sur journaux enregistrés, comparer travail prêt, obligations, permissions et raison d’arrêt. Tout écart est expliqué et approuvé. | Calcul parallèle en lecture seule. Un seul exécutant autorisé. Retour sur nouvelle mission ou à un point de compatibilité attesté. |
| F · Autonomie et vitesse | Contexte progressif, réparation dirigée, parallélisme des lectures puis candidats isolés. Qualifier les briques SDK séparément. | Contrats croisés, absence de fichier devenue fausse, conflit de branches et annulation. Gain sur chemin critique et qualité stable au §8. | Ramener la concurrence à un, désactiver les stratégies individuellement. Conserver barrière finale et registre. |
| G · Simplification | Supprimer les heuristiques de projection, anciennes sélections, implicites globaux et duplications de prompts après migration. | Toutes les surfaces expliquent le même reçu. Relecture d’archives et reprise des versions encore supportées. | Conserver les décodeurs d’archives. Échelonner la suppression des anciennes voies. |

**Découpage possible.** Pour une refonte partielle, livrer A, B et C sur l’ordonnanceur actuel. Ajouter D avant toute montée en concurrence. Une refonte du cœur enchaîne E, F et G. Une migration du SDK peut être évaluée séparément après D. Éviter de changer en même temps modèle, pin, mode d’écriture et politique de vérification, sous peine de rendre une régression inexplicable.

### 7.2 Contrat de génération pour le prochain chantier

Pour chaque lot, demander au générateur un périmètre de modules, les signatures de ports, les schémas et erreurs, les migrations de données, le test rouge initial, le diff minimal et le reçu avant/après. Commencer par une tranche complète, de la commande au reçu. Aucune dépendance supplémentaire sans justification écrite et mise à jour du document de travail. Ne modifier ni les attentes des témoins figés ni l’oracle pour faire passer une implémentation.

| Famille d’essais | Cas positif | Cas qui doit rester visible ou bloqué |
|---|---|---|
| Contrat | Demande exacte couverte par un contrôle discriminant. | Plan qui oublie une clause, normalise un résultat exact ou substitue la présence du fichier au comportement. |
| Graphe | Trois sources sémantiquement équivalentes produisent les mêmes obligations et dépendances. | Port du mauvais schéma, cycle, ambiguïté de producteur, recette modifiée après qualification, décision se prenant elle-même pour prédécesseur. |
| Attribution | Même intention, même reçu et zéro nouvel envoi. | Identifiant réutilisé avec demande différente, ancien epoch, annulation pendant outil, reprise incertaine. |
| Preuve | Candidat conforme vérifié sur la pointe et destination conforme. | T1 route en commentaire, T2 réponse apparemment réussie sans effet exigé, T3 clôture sans arbre, exemple sans LF, mutation après contrôle ou preuve d’une autre version. |
| Transfert | CSV et carnet figés, puis mission inédite avec amendement et reprise. | Critère dépendant d’un nom ou d’une fixture de démonstration, oracle modifiable par l’agent. |
| Livraison | Destination inchangée depuis la base ou modifications propriétaires compatibles préservées. | Conflit de chemin, interruption après application, commit existant de résultat inconnu et refus par l’oracle final. |

**Condition de passage.** Suite hors ligne complète au SHA du candidat, corpus de régression, navigateur exigé pour Studio, tests de panne, justification des écarts et relecture indépendante. Une comparaison en parallèle rejoue uniquement des **décisions sur des observations enregistrées**. Aucun doublage des appels, des effets ou des commandes Git. La qualification payante demande un mandat explicite avec montant, objectif et SHA.

<a id="mesures"></a>

## 8. Mesure des résultats

### 8.1 Tableau de bord de décision

L’unité d’analyse est la mission confiée, depuis l’admission jusqu’à l’état demandé par l’opérateur. Un appel de modèle, un test ou une étape réussie sont des éléments d’explication. Avant tout essai, figer les missions admissibles, la politique, les oracles, le délai d’observation et les conditions de réussite.

| Question | Indicateur calculable | Garde-fou |
|---|---|---|
| La livraison est-elle juste ? | Succès avec toutes obligations couvertes et oracle externe réussi sur la destination prévue / toutes les missions éligibles. Compter aussi les `done` refusés par l’oracle parmi les `done` évalués. | Ventiler candidat seul et livraison demandée. Montrer les cas sans oracle et les refus. Toute nouvelle livraison erronée reproductible suspend la promotion. |
| L’agent est-il autonome ? | Missions qualifiées sans intervention imprévue / toutes les missions déléguées. Nombre de demandes humaines et temps d’attente. | Isoler approbations prévues, clarifications bloquantes, reprise manuelle, cas imposés et préqualifications. |
| Quand obtient-on un résultat ? | p50 et p95 jusqu’à première preuve utile, candidat qualifié et destination qualifiée. Publier aussi la fraction qualifiée avant des échéances communes. | Horloge monotone pour les durées. Mesurer attente incluse et temps machine séparément. Afficher échecs et observations censurées. Ne pas traiter les arrêts rapides comme des réussites accélérées. |
| Où le temps est-il perdu ? | Temps sur la chaîne critique, délai de file, répartition par phase, reprises, invalidations et coût des branches abandonnées. | Éviter la somme des durées concurrentes pour expliquer le temps écoulé. |
| Quel est le coût d’une réussite ? | Total des tokens connus, échecs, revues et reprises compris, divisé par le nombre de missions qualifiées. Même calcul en micro-USD. | Si dénominateur nul, indicateur indisponible. Si consommation inconnue, rapport partiel avec nombre et réserve des inconnus. Séparer tokens d’entrée, de sortie, cache et estimation. |

**Protocole comparatif.** Même ensemble de positions et oracles, même SHA de départ par mission, profils et limites comparables, ordre des variantes alterné, plusieurs répétitions et séparation des caches froids et chauds. Publier tableau apparié des gains et pertes, dispersion et refus, ainsi que l’ensemble des cas non conclusifs. Stratifier tâches courtes, multifichiers, reprise, amendement et livraison. Les missions laissées de côté pour le transfert servent une seule fois à décider d’une généralisation.

**Arbitrage.** Refuser une dégradation des garanties de preuve, de conservation des effets ou de protection du travail propriétaire. Parmi les variantes admissibles, rechercher un meilleur taux de réussite autonome à délai comparable ou un délai moindre à qualité comparable. En cas de compromis, publier la courbe de réussite en fonction du délai et laisser le propriétaire choisir la politique. Les tokens départagent les solutions de qualité et de vitesse équivalentes. Les tolérances statistiques et seuils de décision doivent être fixés avant l’expérience.

### 8.2 Mesure locale du contexte

[Banc exécuté](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/tests/context/test_frugal_context_bench.nim#L124) au SHA audité. La référence additionne instruction, tâche et sources du corpus. L’autre colonne provient de la comptabilité estimée du contexte produit par `assembleStepSeed`. Les plafonds du test dépendent du cas.

| Corpus | Référence estimée | Contexte préparé estimé | Variation |
|---|---:|---:|---:|
| demo_tasks_cli · Nim | 1 714 | 1 869 | +9,0 % |
| loan_notebook · Python | 2 690 | 1 822 | −32,3 % |
| industrial_suite · plusieurs langages | 1 223 | 736 | −39,8 % |
| oversized_context_py · Python | 852 | 920 | +8,0 % |
| **Total** | **6 479** | **5 347** | **−17,5 %** |

Le surcoût des fragments et des consignes peut absorber le bénéfice du filtrage sur une petite entrée. Le [reçu M4](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/docs/qa/M4_FRUGALITY_BENCHMARK.md) annonçait 5 719 → 2 642 sur son banc. Les 53,8 % de cet ancien reçu ne sont pas retrouvés dans l’exécution présente. Les 1 132 tokens estimés de différence ici ne constituent ni une économie facturée ni une mesure de la qualité. Avant tout déploiement, comparer la requête réellement sérialisée par le broker, le nombre de tours de rattrapage et le résultat de l’oracle.

### 8.3 Mesure exploratoire de vitesse

Huit répétitions par variante du §4.17, plus une variante avec contrôle exact et première proposition correcte. Ordre décalé à chaque série. Chaque premier lancement utilise un nouveau projet vide et le binaire CLI compilé en release. Le second répète le même identifiant. Temps mural autour du processus et du décodage de sa sortie, arrondi à la milliseconde avant calcul de la médiane. Appels simulés sur boucle locale. Exécution de l’oracle indépendant et mise en place de la fixture hors chronométrage.

| Cas | Médiane initiale (plage), ms | Médiane de rejeu, ms | Résultat externe |
|---|---:|---:|---|
| Référence correcte | 165,5 (155–174) | 8,5 | 8/8 |
| Référence sans LF | 168,5 (158–176) | 8 | 0/8 |
| Cas exact, première proposition conforme | 124 (114–138) | 8 | 8/8 |
| Cas exact, correction après échec | 164 (152–177) | 8,5 | 8/8 |

Les 32 rejeux ont conservé le nombre d’appels locaux. Les deux plans n’effectuent pas exactement les mêmes contrôles et le serveur simulé n’impose aucune latence réaliste d’inférence. Ces durées donnent un point de comparaison local pour le coût d’orchestration et l’idempotence. Elles ne prédisent ni la rapidité d’un agent distant ni la distribution des temps de mission.
<a id="reproduction"></a>

## 9. Reproduction hors ligne

### 9.1 Préparation et suites du dépôt

Travailler sur une copie dédiée au SHA du §10. Les outils attendus sont ceux de la [CI](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/.github/workflows/ci.yml), y compris Chromium avec Playwright pour les tests navigateur. Les serveurs simulés utilisent des sockets sur `127.0.0.1`. Utiliser des copies locales des dépôts épinglés pour une préparation sans réseau. Les variables `NIMAGENT_SOURCE` et `NIMGRAPH_SOURCE` de [fetch_sdk.sh](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/scripts/fetch_sdk.sh) permettent de les indiquer.

```bash
export NIMFACTORY_DISABLE_KEYS_FILE=1 NIMFACTORY_ALLOW_NETWORK=0
unset NIMFACTORY_E2E_REAL_API
mkdir -p build/audit
export NIMBLE_DIR="$PWD/build/audit/nimble" XDG_CACHE_HOME="$PWD/build/audit/cache"
bash scripts/fetch_sdk.sh
(cd vendor/NimAgentLibrary && nimble --offline --useSystemNim -n install)
nim c --parallelBuild:2 -d:release -d:ssl --hints:off --warnings:off --path:src \
  --path:vendor/NimAgentLibrary/src --path:vendor/nimgraph/src \
  -o:build/nimfactory_cli src/nimfactory_cli.nim
nim e scripts/build_studio.nims
cp build/nimfactory_cli build/nimfactory-studio build/audit/
export NIMFACTORY_CLI_BIN="$PWD/build/audit/nimfactory_cli"
export NIMFACTORY_STUDIO_BIN="$PWD/build/audit/nimfactory-studio"
nim c --parallelBuild:2 -d:release --hints:off --warnings:off \
  --path:tests/e2e --nimcache:build/nimcache_e2e -o:build/run_e2e tests/e2e/run_e2e.nim
build/run_e2e --self-test --json
python3 scripts/m12_campaign.py --self-test
python3 scripts/m12_campaign.py --crash-self-test "$NIMFACTORY_CLI_BIN"
build/run_e2e --mode offline --verify-coverage --strict-binaries --json \
  --json-out build/e2e_offline_summary.json
```

Compiler et qualifier les profils sur un arbre propre. Si Chromium a été installé dans un cache spécifique, indiquer son emplacement par `PLAYWRIGHT_BROWSERS_PATH` avant les essais. Pour rejouer les groupes suivants, privilégier les copies de travail isolées comme en CI. Des tests F0 et M1 écrivent des binaires ou reçus dans la copie et certains scripts reconstruisent les mêmes exécutables. Conserver les deux binaires figés pour les sondes des §9.2–9.5.

```bash
python3 scripts/qualify_agent_profiles.py
python3 scripts/verify_profile_lock.py --self-test
(cd src/nimfactory/agents && python3 ../../../scripts/verify_profile_lock.py \
  --stdout --evidence build/agent-profile-qualification) > build/profile-lock-from-module.json
cmp build/agent-profile-qualification/compatibility-lock.json build/profile-lock-from-module.json
nim c -r --path:src -d:nimfactoryProfileEvidence=build/agent-profile-qualification \
  -o:build/test_profile_lock_v1 tests/qualification/test_profile_lock_v1.nim
bash scripts/test_campaigns.sh
bash scripts/test_providers.sh
nimble --offline --useSystemNim -n testf0
nimble --offline --useSystemNim -n test
bash scripts/test_wave_b_m1.sh core
bash scripts/test_wave_b_m1.sh engine
NIMFACTORY_REQUIRE_CHROMIUM=1 bash scripts/test_wave_b_m1.sh studio
python3 tests/project/test_loan_oracle.py
```

Pour la pureté des contrats et la passerelle Omnitest, reprendre les étapes correspondantes de la CI au SHA du rapport. Dans le second cas, compiler une archive locale de `ThomasValbret/Omnitest` à `537368758cb6d25c35f2f9c2d877e43644cf2920` par `nim c -d:release --path:src -o:<binaire> src/omnitest.nim` depuis cette archive, puis lancer `python3 -B tests/service/test_omnitest_bridge.py <binaire>` depuis Factory.

```bash
for test in tests/context/test_{frugal_context_bench,planner_v2}.nim \
  tests/mission/test_role_routing.nim tests/project/test_m11_etape{2,3,4,6,7}*.nim \
  tests/studio/test_m11_etape5_studio.nim tests/adapters/test_{accounting,lease}_bridge.nim \
  tests/f5/test_nimgraph_executor_adapter.nim tests/service/test_command_envelope_events.nim \
  tests/project/test_{human_gate_commands,atomic_step_attribution}.nim
do
  nim c -r --parallelBuild:2 --hints:off --warnings:off --nimcache:build/audit/cache-extra \
    --path:src -o:build/"$(basename "$test" .nim)" "$test" || exit 1
done
```

Douze programmes de test complémentaires sont lancés séparément pour étudier aussi les chemins historiques et les recettes multilangages. Conserver chaque code de sortie. Les trois écarts constatés concernent la recette C (§4.10) et les verdicts de reprise des voies projet et mission (§4.12).

```bash
for test in tests/project/test_{loan_adapter,project_run_regressions,objective_contract,recipe_v02,repomap,step_contract}.nim \
  tests/mission/test_{changeset_proposal,context_and_inject,edits_apply,intervention_bench,noop_recovery,oracle_phases}.nim
do
  name=$(basename "$test" .nim)
  nim c -r --parallelBuild:2 --hints:off --warnings:off --path:src \
    --nimcache:build/audit/cache-supp -o:build/audit/"$name" "$test" || echo "Échec de $name"
done
```

**Contre-épreuve C.** Sur une copie jetable du fichier `tests/project/test_recipe_v02.nim` sous `build/audit/`, créer `cDir / "build"` juste après la création de `cDir`. Dans le seul témoin C, indiquer `build/c_echo` dans les deux arguments de sortie GCC et dans `expected_artifacts`. Remplacer les deux chemins d’exécution par `./build/c_echo`. Garder l’identifiant de recette, les sources et toutes les assertions inchangés. Relancer la copie avec les mêmes options.

**Observation de l’étape.** Pour isoler le désaccord de verdict, rejouer une copie de `tests/project/test_step_contract.nim` avec le même serveur simulé. Adapter le chemin relatif d’import du helper à l’emplacement de la copie. Juste avant l’assertion de la ligne 88, ajouter cette observation sans changer les assertions.

```nim
    echo "OBS ", r.verdict, " reason=", r.recoveryReason, " attempted=", r.recoveryAttempted,
      " code=", r.report{"refuse_code"}, " wrote=", r.report{"apply"}{"wrote"},
      " next=", r.doc.nextAction, " calls=", r.providerCallsThisCommand
```

Sur la copie de `tests/mission/test_noop_recovery.nim`, la sonde équivalente avant la ligne 117 trace `r.verdict`, `r.recoveryReason`, `r.recoveryAttempted`, `r.warning` et `r.providerCalls`. Garder ces avertissements dans les traces privées du test.

### 9.2 Mission, contre-exemple et chronométrage

Les sondes suivantes sont des expériences d’audit. Leurs assertions caractérisent le SHA présent, y compris ses défauts. Les tests de la refonte devront exiger le comportement corrigé du §7. Sauver les blocs indiqués dans `build/audit/` et lancer les commandes depuis la racine du dépôt. Le faux fournisseur et le code Python exécuté sont ceux des fixtures locales et de la mutation indiquée. Les valeurs d’usage renvoyées par le serveur sont artificielles.

<details>
<summary>timing.py · exécuter avec python3 build/audit/timing.py</summary>

```python
from pathlib import Path
import tempfile, json, os, sys, subprocess
sys.path.insert(0,"tests/service")
from test_campaign_cli import WireFixture, hermetic_environment, priced_catalog, MODEL, PLAN, STEP, ORACLE
provider="openai-compatible"
cli=Path(os.environ.get("NIMFACTORY_CLI_BIN","build/nimfactory_cli")).resolve()
from time import perf_counter_ns
modes = ["original","sans_lf","strict","strict_ok"]
for i in range(8):
  for mode in modes[i%4:]+modes[:i%4]:
    with tempfile.TemporaryDirectory() as tmp, WireFixture(provider) as wire:
        t=Path(tmp)
        (t/"src").mkdir()
        (t/"catalog.json").write_text(json.dumps(priced_catalog(provider,wire.base_url)))
        env=hermetic_environment(t)
        env.update(NIMFACTORY_BASE_URL=wire.base_url,NIMFACTORY_PROVIDER=provider,NIMFACTORY_MODEL=MODEL,
          NIMFACTORY_PROVIDER_CATALOG=str(t/"catalog.json"),OPENAI_COMPATIBLE_API_KEY="fixture")
        bad=json.loads(STEP)
        bad["patched_content"]="print('bonjour',end='')\n"
        if mode=="sans_lf":
            wire.responses=(PLAN,json.dumps(bad))
        if mode.startswith("strict"):
            plan=json.loads(PLAN)
            case=dict(schema="nimfactory.command-case/0.1",argv=["python3","hello.py"],
                      exit_code=0,stdout_exact="bonjour\n",timeout_ms=9000)
            checks=["file_exists:hello.py","command_case:"+json.dumps(case,separators=(",",":"))]
            plan["steps"][0].update(target_files=["hello.py"],postconditions=checks)
            plan["final_criteria"]=plan["objective_contract"]["checks"]=checks
            wire.responses=(json.dumps(plan),json.dumps(bad),STEP) if mode=="strict" else (json.dumps(plan),STEP)
        cmd=[cli,"project","run","--store",t/"db","--project-id","hello","--cwd",t/"src",
          "--artifact-dir",t/"out","--worktree",t/"wt","--command-id","run-01",
          "--objective","Créer hello.py qui affiche exactement bonjour suivi de LF."]
        for _ in range(2):
            start=perf_counter_ns()
            data=json.loads(subprocess.run(cmd,capture_output=True,env=env).stdout)
            ms=(perf_counter_ns()-start+500000)//1000000
            assert data["verdict"]=="done" and data["replayed"]==bool(_)
            assert len(wire.records)==(3 if mode=="strict" else 2) and not wire.errors
            print("TIMING",mode,_,ms,flush=True)
            print(mode,{k:data.get(k) for k in ("ok","verdict","message","replayed","new_provider_calls",
                 "provider_calls_this_command","accepted_tree_hash","materialized_local","run_id")},len(wire.records))
        print("actions",[(i["kind"],i.get("verdict"),i.get("local_repair_attempted")) for i in data.get("interventions",[])])
        print("controls",[(i["name"],i.get("status")) for i in data.get("controls_executed",[])])
        events=subprocess.check_output([cli,"events","--store",t/"db","--run-id",data["run_id"]],env=env)
        print("events", [json.loads(e)["kind"] for e in events.splitlines()])
        print("cwd",list((t/"src").iterdir()))
        if data.get("accepted_tree_ref"):
            root=Path(data["accepted_tree_ref"])
            env["NF_CANDIDATE_TREE"]=str(root)
            print("stdout",repr(subprocess.check_output([sys.executable,root/"hello.py"],env=env)))
            rc=subprocess.run([sys.executable,ORACLE],env=env,capture_output=True).returncode
            print("oracle",rc)
            assert rc==int(mode=="sans_lf")
```

Les lignes `TIMING` donnent la variante, l’index de lancement (0 initial, 1 rejeu) et la durée en ms. Agréger par couple variante et index, puis calculer la médiane des huit observations.

</details>

### 9.3 Graphe et exécution déterministe

Le [témoin de recette](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/tests/fixtures/contracts/typed_recipe_ok.json) est réduit à un contrôle de présence sur un fichier existant et sa décision terminale. Cette sonde isole le défaut de séquencement. Elle ne prétend pas qu’un contrôle de présence suffirait à qualifier toute demande. Les projets temporaires `a` et `r` exercent le pas à pas et la boucle, `b` change le schéma du port, `c` publie depuis le brouillon. Attendus actuels au §2.2, dont les codes 2 et 3.

<details>
<summary>graphcomplete.py · exécuter avec python3 build/audit/graphcomplete.py</summary>

```python
from pathlib import Path
import tempfile, json, os, subprocess
os.environ.update(NIMFACTORY_DISABLE_KEYS_FILE="1", NIMFACTORY_ALLOW_NETWORK="0")
with tempfile.TemporaryDirectory() as tmp:
    t = Path(tmp)
    (t/"src").mkdir()
    (t/"src"/"hello.txt").write_text("Hello\n")
    r = json.loads(Path("tests/fixtures/contracts/typed_recipe_ok.json").read_text())
    r["objective"] = "Vérifier la présence de hello.txt"
    v,d = r["nodes"][2:]
    v.update(depends_on=[], dependency_ports=[])
    v["mandate"]["constraints"] = ["file_exists:hello.txt"]
    r["nodes"] = [v,d]
    def call(pid,cmd,cid,*args):
        p = subprocess.run([os.environ.get("NIMFACTORY_CLI_BIN","build/nimfactory_cli"),"project",cmd,"--project-id",pid,
          "--store",t/"db","--cwd",t/"src","--artifact-dir",t/"out",
          "--command-id",cid,*args],capture_output=True,text=True)
        a = json.loads(p.stdout)
        print(pid,cmd,cid,p.returncode,a.get("verdict"),a.get("message"),a.get("replayed"),
              a.get("provider_calls_this_command"),a.get("stop_reason"))
        return a
    f=t/"test.json"
    f.write_text(json.dumps(r))
    plan=["--objective",r["objective"],"--typed-recipe",f]
    call("a","ask","p",*plan)
    call("a","ask","p",*plan)
    call("a","ask","p","--objective","Test de conflit","--typed-recipe",f)
    call("r","ask","pra",*plan)
    call("r","run","prb")
    call("a","step","v")
    a=call("a","step","d")
    for s in call("a","snapshot","s").get("steps",[]):
        print(s["id"],s.get("status"),s.get("verify",{}).get("message") if s.get("verify") else "")
    d["dependency_ports"][0]["schema"]="nimfactory.prep-order/0.2"
    f.write_text(json.dumps(r))
    call("a","ask","p",*plan)
    call("b","ask","p2",*plan)
    d["dependency_ports"][0]["schema"]=v["evidence_ports"][0]["schema"]
    def draft(kind,cid,content):
        env = dict(schema="nimfactory.command-envelope/0.2",command_id=cid,kind=kind,
                   project_id="c",expected_plan_version=0,payload=dict(workflow_draft=content))
        return call("c",kind,cid,"--envelope-json",json.dumps(env))
    call("c","create","c0","--objective",r["objective"])
    draft("save_workflow_draft","c1",dict(r,base_plan_version=0,expected_draft_revision=0))
    data=call("c","snapshot","c2")["workflow_draft"]
    draft("publish_workflow_draft","c3",dict(expected_draft_hash=data["draft_hash"],
                                              expected_draft_revision=data["draft_revision"]))
    call("c","publish-revision","c4","--expected-plan-version","0")
    call("c","ask","c5")
    call("c","step","c6")
    call("c","step","c7")
```

</details>

### 9.4 Registre partagé entre deux processus

Un seul état jetable, deux ouvertures avant la première écriture. Le programme hôte attend les deux marqueurs `ready`, libère A et attend sa terminaison avant de libérer B. Il relit le registre depuis un troisième processus. Cette séquence déterministe isole l’effet d’une vue obsolète. Il n’y a aucune génération, aucun fournisseur et aucune clé.

<details>
<summary>budgetprobe.nim puis budgetprobe.py</summary>

```nim
import std/[os,json]
import nimfactory/budget/budget
let l = openFileBudgetLedger(paramStr(1))
case paramStr(2)
of "init": l.defineScope("default","100",1)
of "read": echo l.snapshot()
else:
  echo "ready"
  flushFile(stdout)
  discard stdin.readLine()
  echo l.reserve("default",paramStr(2),1,"100")
closeFileBudgetLedger(l)
```

```python
import tempfile,subprocess
with tempfile.TemporaryDirectory() as tmp:
    b=["build/audit/budgetprobe",tmp+"/ledger"]
    subprocess.run(b+["init"],check=True)
    kids=[subprocess.Popen(b+[id],stdin=-1,stdout=-1,text=True) for id in ["A","B"]]
    for k in kids: assert k.stdout.readline().strip()=="ready"
    for k in kids: print(k.communicate("go\n"),k.returncode,flush=True)
    subprocess.run(b+["read"],check=True)
```

```bash
nim c --parallelBuild:2 --hints:off --warnings:off --path:src \
  -o:build/audit/budgetprobe build/audit/budgetprobe.nim
python3 build/audit/budgetprobe.py
```

</details>

### 9.5 IDE et composeur dans Chromium

Exécuter le bloc de lancement dans un sous-shell Bash, une fois **par scénario**, en conservant les exports du §9.1. Utiliser une installation Playwright avec Chromium local disponible. Chaque essai doit partir d’un projet neuf, sans nœud préexistant.

<details>
<summary>Scénario de référence et deux sondes de diagnostic</summary>

```bash
set -eu
dir=$(mktemp -d)
mkdir "$dir/src"
echo 'echo "factory"' > "$dir/src/main.nim"
export PROJECT_ID=audit-studio IDE_TEST_PATH=main.nim IDE_TEST_QUERY=factory COMPOSER_DISPOSABLE=1
port=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')
export STUDIO_URL=http://127.0.0.1:$port
args=(--store "$dir/db" --project-id "$PROJECT_ID" --cwd "$dir/src")
"$NIMFACTORY_CLI_BIN" project create "${args[@]}" --objective "Examiner main.nim" \
  --command-id audit-create >"$dir/create.json"
"$NIMFACTORY_STUDIO_BIN" "${args[@]}" --port "$port" &
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT
sleep 1
python3 scripts/m12_ide_chromium.py
python3 scripts/m12_composer_chromium.py
```

**Référence.** [IDE](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/scripts/m12_ide_chromium.py) réussi. [Composeur](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/scripts/m12_composer_chromium.py) en échec au premier clic de connexion, après 30 000 ms.

**Diagnostic par clavier.** Pour un nouveau projet, remplacer les deux dernières commandes du lanceur par le bloc suivant après avoir enregistré la sonde `key.py`.

```bash
python3 build/audit/key.py
"$NIMFACTORY_CLI_BIN" project snapshot "${args[@]}" >build/audit/ui.json
"$NIMFACTORY_CLI_BIN" project publish-revision "${args[@]}" \
  --command-id audit-publish --expected-plan-version 0
```

```python
from playwright.sync_api import sync_playwright
import os
with sync_playwright() as pw:
    with pw.chromium.launch(headless=True) as browser:
        page=browser.new_page(viewport={"width":1600,"height":1000})
        page.on("pageerror", lambda e:print(str(e)[:184]))
        page.on("console", lambda m:print(m.text[:184]) if m.type=="error" else None)
        page.goto(os.environ["STUDIO_URL"])
        page.locator("[data-mode=Compositeur]").click()
        for k in ("prep","coder","verify","decision"):
            page.locator(f"[data-action=composer_add][data-kind={k}]").click()
        page.screenshot(path="build/audit/graph.png",full_page=True)
        print(page.locator("article.composer-node").evaluate_all("es=>es.map(e=>[e.dataset.node,e.getAttribute('style'),e.offsetLeft,e.offsetTop])"))
        for a,b in (("prep","coder"),("coder","verify"),("verify","decision")):
            page.locator(f"[data-action=composer_out][data-node={a}-1]").press("Enter")
            page.locator(f"[data-action=composer_in][data-node={b}-1]").press("Enter")
        page.locator(".composer-toolbar [data-action=save_workflow_draft]").click()
        page.wait_for_timeout(3800)
        page.screenshot(path="build/audit/keys.png",full_page=True)
        print(page.locator(".composer-state").all_inner_texts())
        btn=page.locator(".composer-toolbar [data-action=publish_workflow_draft]")
        if btn.is_enabled():
            btn.click()
            page.wait_for_timeout(3000)
```

**Contre-épreuve de positionnement.** Pour un troisième projet, reprendre une copie temporaire de `scripts/m12_composer_chromium.py`. Insérer le bloc suivant immédiatement après `page.goto(...)` et exécuter cette copie à la place des deux dernières commandes du lanceur. La sonde réapplique les seules propriétés de position et de dimension numériques des cartes et du canevas. Toutes les assertions du scénario initial sont conservées.

```python
        page.evaluate("""() => {
          const position = () => {
            for (const e of document.querySelectorAll('.composer-canvas[style], article.composer-node[style]')) {
              const props = [...e.getAttribute('style').matchAll(/(left|top|width|height):(-?[0-9]+)px/g)]
              if (!props.length) continue
              e.removeAttribute('style')
              for (const [,name,px] of props) e.style[name]=px+'px'
            }
          }
          new MutationObserver(position).observe(document.body,{childList:true,subtree:true})
          position()
        }""")
```

</details>

<a id="recu"></a>

## 10. Reçu d’audit

### 10.1 Identité des sources et outils

| Élément | Valeur |
|---|---|
| Dépôt | `ThomasValbret/nimfactory`, branche `main` mise à jour par avance rapide de 32 commits depuis `41e06d95d29a808f243af683ee2b8587eb6334d9` |
| Candidat audité | `10a1b48c9404950ad531e198e226d9785a709b24` |
| Arbre Git source | `941dfa562cc25fc072a67368c5158cbc9793169c` |
| Dépendances figées | NimAgentLibrary `7c8ce9233034fec7aa9743d30cd2a341a764c23a` et nimgraph `ea802b771f04369fd9227ddc15984e25f15f5a81` |
| Projet frère consulté à part | `7d8af1aa3ead10208aec5b5240f386e64a3aacd9` |
| Hôte | Linux x86_64, Nim 2.4.2, Nimble 0.26.2, GCC 16.2.0, Python 3.14.10, Playwright 1.55.0+ds avec Chromium |
| SHA-256 CLI release figée | `dbadd28211b712af3d115090788c6ac1afe55fd4b86478e9c83ba9d0bb6785fd` |
| SHA-256 Studio figé | `9d0fa5fac140c2a546fd428986f52e97b12b2e3e7e62ce74f287fbfc2c3b77e6` |
| SHA-256 lanceur E2E | `b965a609168770067a7bc7bc18b3c3dff7ccd071f8e163559d7dabdf6da24aae` |
| SHA-256 CLI du banc de campagne | `e59f0070ae1343791d8c8a49dab46faa0aa20050d17f80e7f12f67d9e1f84dd0` |
| SHA-256 témoin de registre | `8547bd8a6f30a5baae7234836392178ca992be53a2b0a3646efb2426f288c18b` |
| SHA-256 test recette initial | `bb9556c8da6c25d48b7aa6936d3700f9938401861a343966c43a533260b73065` |
| SHA-256 contre-épreuve C | `5f5155bd580271b23a08c34836b4583d38829554ff847df7184c9b58ba237ce6` |
| SHA-256 test d’étape initial | `a5d9f5c3796f9a712c38145c867b707c6920f6a1870b58ad2f553f1d05cbe65a` |
| SHA-256 étape instrumentée | `7c0ebd78ebcb90aa10e9d8162824fe8c3ae1f72d0009773683d13ac1e08b93e2` |
| SHA-256 test de reprise mission initial | `abc978faee3b564c9e84d57694c3227836aca10e513d7861f2e30e28ffdd9e02` |
| SHA-256 reprise mission instrumentée | `6135abd5bf0fcb4ce0365e869e6cb19802cabc6f71150d90806ee71794b6f7f0` |

### 10.2 Résultats

[CI Offline Qualification sur GitHub, exécution 53109951367](https://github.com/ThomasValbret/nimfactory/actions/runs/53109951367) réussie sur le SHA de main audité, événement `push`. Les résultats suivants sont ceux de la reprise locale. Les lignes se recouvrent et ne doivent pas être additionnées.

| Banc ou scénario | Résultat et portée |
|---|---|
| Contrats et fondation | Compilation pure, cas sans SDK, fixtures de transport et `testf0` réussis. Wave A, 21 suites réussies. |
| Wave B | `core` 14, `engine` 13 et `studio` 4 réussies. Chromium obligatoire, marqueurs `NF_R6_STUDIO_CHROMIUM_RUN_OK` et `LOT3_BROWSER_OK` présents. |
| Témoins T1, T2, T3 | [Suite dédiée](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/tests/project/test_witnesses_t1_t2_t3.nim) verte. Route en commentaire, absence d’attente satisfaite et clôture sans arbre restent bloquées. Le [test du carnet](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/tests/project/test_loan_adapter.nim) refuse aussi HTTP 200 sans mutation SQLite et transaction annulée. |
| E2E complet | `e2e_581e616b2f`, 100 positions, couverture validée avec binaires exigés. **98 PASS**, dont 39 en niveau 1, 41 en niveau 2, 12 en niveau 3 et 6 en niveau 4. **2 SKIP_REAL_API_DISABLED** en niveau 4, `E2E-T4-FA1-007` et `E2E-T4-FA4-008`. |
| Corpus figé | [CSV](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/tests/e2e/suites/tier1/E2E_T1_FA1_003.nim) 11 assertions et [carnet](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/tests/e2e/suites/tier1/E2E_T1_FA1_004.nim) 10 assertions réussies. Oracle Python du carnet réussi. `E2E-T1-FA3-006` exécuté et réussi dans le navigateur. |
| Panne et réservations | Autotests du lanceur et de la politique de campagne réussis. Coupure après un envoi simulé, une intention, zéro réponse durable, une réservation non résolue, audit refusé comme attendu. |
| Profils | 8 témoins, catalogue de 26 entrées, 9 cas négatifs du verrou, comparaison depuis le répertoire du module et verrou Nim réussis. Périmètre limité aux formes qualifiées hors ligne. |
| Intégrations | Étapes M11 2–7, comptabilité, baux, adaptateur nimgraph, enveloppes, interventions humaines, attribution atomique, routage de rôle, planificateur v2 et contexte réussis. |
| Campagnes | 12 suites Nim, témoins de protocoles, livraison et export. Les cinq groupes CLI passent, soit 26 + 3 + 13 + 5 + 2 tests. La [qualification intégrée C21](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/tests/service/test_campaign_21_cli.py) prépare les 96 positions sans inférence et exerce une récupération sur module importé avec contrôle transactionnel indépendant. |
| Omnitest | Passerelle synthétique de 2 cas et 4 envois puis variante appariée de 8 cas et 16 envois réussies. Altération et doublon refusés. |
| Fournisseurs | 12 suites réussies, avec transport simulé, catalogue, configuration, identité et comptabilité. Aucun envoi payant. |
| Programme de tests complémentaire du §9.1 | **9 sur 12 réussis**. Les trois programmes en échec sont `test_recipe_v02` (ligne 209), `test_step_contract` (ligne 88) et `test_noop_recovery` (ligne 117). Les assertions postérieures au premier échec de chaque programme ne sont pas comptées comme exécutées. |
| Expériences complémentaires | IDE réussi. Composeur standard en échec. La contre-épreuve de positionnement passe jusqu’à la publication. Les sondes CLI, exactitude de sortie et double ouverture du registre reproduisent les écarts des §2.2, 4.8 et 4.17. |
### 10.3 Portée du reçu et décision recommandée

**Conditions d’essai.** Les premiers essais en environnement restreint ont rencontré un refus d’ouverture des sockets locales. Des constructions concurrentes ont aussi partagé des sorties de compilation, et les témoins M1 ont produit des artefacts rendant la copie impropre au contrôle de propreté des profils. Les groupes concernés ont été repris avec les serveurs simulés locaux autorisés, les sorties de compilation séparées et les artefacts de test écartés du contrôle de source. Les échecs fonctionnels encore reproductibles restent consignés ci-dessus.

**Livraison de cet audit.** Le livrable se compose de ce Markdown et de trois captures de projets synthétiques. Les sondes sont reproduites au §9. Le contrôle initial de présence du document a échoué avant rédaction. Le contrôle final porte sur sa structure, les références internes, les images et la syntaxe des exemples exécutables. Aucune assertion du dépôt n’a été modifiée. Aucune correction produit, migration de pin, publication, campagne réelle ou dépense fournisseur n’a été effectuée. Cet audit ne vaut pas revue indépendante d’une future implémentation.

**Décision recommandée.** Lancer d’abord une tranche qui reçoit la même exigence par CLI et par le composeur, refuse un contrat affaibli, produit un candidat, répare un défaut observable et prouve la bonne version à destination. Y inclure les cas de refus, de coupure et de rejeu. Une fois cette tranche fiable, augmenter la quantité de travail indépendant en vol et comparer le délai de qualification sur des missions inconnues. Le coût en tokens devient alors un critère d’optimisation de résultats comparables.
