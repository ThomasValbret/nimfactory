# P2.1f.1 — Contrat consommateur d'agents v1 (proposition normative, à qualifier)

Base Factory 4cee2562b62357f1f57bd2b7885e8cad2f93f7b7, SDK inchangé 7c8ce9233034fec7aa9743d30cd2a341a764c23a. Décision : la surface logique de Factory ne dépend pas des noms ou types internes du SDK. L'homologation d'une implémentation est distincte du contrat de profil. Le présent lot introduit le contrat pur et ses vecteurs ; ni le catalogue de production ni le verrou ni la liaison au constructeur ne sont livrés ici.

## 1. Dimensions

- Identité : profil id/version, instance, mandat, budget scope ; en production ajouter les références de projet/run/plan/étape/activation/epoch et du parent via l'autorité RunStore existante. Pas de clé API dans la spec.
- Capacités logiques : identifiants stables, version exacte, requis/facultatif, effets minimaux. Les descriptions de bindings disponibles et leurs prérequis restent les CapabilityDescriptor existants. Un identifiant ne confère pas d'autorité et n'implique pas que le SDK le supporte.
- Enveloppe : profil borne les inférences physiques, appels outils, tokens d'entrée et sortie par inférence, durée, profondeur de délégation, total enfants descendants par mission, messages cumulés, tours réflexifs et transitions. L'instance ne peut qu'en demander un sous-ensemble. Les plafonds de sous-arbres doivent être réservés globalement, pas multipliés par les enfants ; le BudgetLedger est l'autorité monétaire.
- Exécution : direct (une inférence), ReAct, procédure, machine à états ; distinguer la boucle agent locale du DAG et des révisions de plan de Factory. Modes et sémantique du résultat sont invariants de profil ; lifecycle fresh, checkpoint ou durable_session. Aucun faux resume : format/version et empreinte du checkpoint, revalidation du mandat, du bail, du contexte et des effets. Si incompatible : reprise sémantique explicitement autorisée, jamais assimilation à une reprise exacte.
- Contrat JSON strict (schémas agent-profile/1.0 et agent-composition/1.0) : aucun champ inconnu, doublon ou major inconnu ; version de capacité exacte, listes canoniquement triées ; empreinte de profil. Résultat schema est un identifiant à résoudre et qualifier, non une promesse de validation actuelle. AgentSpec/AgentResult/HostServices et BrokerPort existants restent les ports d'exécution ; pas de second constructeur. Les specs de profil ne contiennent ni prompts, ni closures, ni symboles SDK, ni mécanisme de planification.
- Les limites ci-dessus sont des plafonds de contrat, pas des limites déjà imposées par le runtime. Admission pure nécessaire, jamais suffisante : intersection avec mandat concret, descripteurs de capacités, disponibilité du binding, budget, périmètres et verrou d'homologation avant le premier effet. Les paramètres opérationnels (paths, domains, approved commands, endpoints MCP, secret refs, recipients, child roles, quotas) appartiennent aux mandats versionnés et aux bindings du host, pas au profil.

## 2. Extensions anticipées

| Domaine | Contrat logique | Règles opérationnelles à qualifier |
|---|---|---|
| Sous-agents | agent.delegate / agent.collect | Demande de sous-mission, parent/child ids, objectif, profils admissibles, scope et enveloppe enfant strictement inclus ; RunStore crée/attribue, BudgetLedger réserve ; annulation propagée, résultat et preuves, pas de fork illimité ni attribution de nouveaux droits. |
| Communication | agent.message / agent.collect | Messages adressés, types request/observation/proposal/result/failure/cancel, id/correlation/causation, références d'artifacts au lieu d'historiques, limite de taille/nombre, déduplication et ordre causal ; message non autorité, pas de chat global ni secrets partagés. Réception async via host, jamais accès direct à une session sœur. |
| Réflexion | reflection.critique / compare / repair / plan | Cycles bornés, budget par inférence, critère de progrès, arrêt stagnation et escalade. Retour structuré : hypothèse, preuve, choix, risque, action proposée ; aucun besoin d'exposer chaîne de pensée privée. Réflexion ne peut pas modifier oracles, plan accepté ou droits. |
| Machines | machine.command / process / desktop.observe / desktop.act | argv et commandes préautorisés, workspace isolé, identité de processus, délai, annulation et effet incertain ; capture écran/observation en lecture seule séparée de clic/saisie ; VM/container ou OS isolé, pas accès au poste réel par défaut. |
| Navigateurs | browser.read / act / download / upload, network.fetch | Session par mandat, domaines et destination, distinction lecture/actions et transferts, pas de cookies/secrets ambiants ; confirmation sur action sensible/externe, preuve (URL, artefact, état avant/après). DOM/web = données non fiables. Tests QA distincts de recherche. |
| Skills | skill.select / compose / activate | Identifiant/version/hash/source, prérequis, taille, confiance, permissions explicites ; sélection déterministe ou classée, admission par budget ; instructions non fiables ne changent pas le mandat. Composition ne vaut pas installation ni exécution de scripts ; script dépend d'une capacité machine homologuée. |
| Machines à états | state.transition / checkpoint / resume | Définition versionnée, états/transitions/guards/ports, événements idempotents, bornes de transitions, suspension/annulation, checkpoint avec révision de définition et effects ledger. Transition peut être proposée par modèle, validée par host. Workflow projet reste autorité ; sous-machine n'est pas un second scheduler. |
| Mémoire | memory.project.read / session.read / session.checkpoint / semantic.retrieve / candidate.propose | Projet durable, session propre, lecture scoped, provenance et contradictions ; écriture via candidature + contrôle/promote host, pas d'auto-validation de souvenirs ; références, pas copie entière. |
| Autres | model.* / document.* / research.* / mcp.invoke / git.* / artifact.propose / evidence.report / human.request | Multimodalité négociée ; recherche et citations ; documents versionnés ; MCP effets réels explicités, pas de wildcard ; Git propose uniquement, merge/push au moteur ; preuves ne deviennent pas verdict ; intervention humaine via commandes existantes. |

Les effets minimum du contrat ne remplacent ni les permissions natives ni les contrôles d'effets externes. Par exemple browser.read autorise une lecture réseau, pas un envoi de formulaire. Une capacité mcp.invoke n'autorise aucun endpoint particulier. Un profil critique ne peut pas modifier les fichiers qu'il juge. Les capacités agent.delegate, state.transition, memory.candidate.propose, git.propose ne donnent jamais un accès direct à l'autorité correspondante.

## 3. Profils (fixtures, non catalogue de production)

| Famille | Mode | État au départ |
|---|---|---|
| direct | direct | parcours BrokerPort existant, à qualifier par contrat |
| planner / reviser | direct structuré | chemins existants, adaptateur à qualifier ; schéma résultat cible à raccorder au plan réel |
| coder.edit / coder.create / coder.verify | ReAct | compositions existantes, à homologuer séparément ; commande facultative absente en création, pas de faux support |
| specialist.ro | ReAct | lecture seule existante |
| reviewer | ReAct réflexif | candidat : critique sans écriture |
| repair | ReAct réflexif | candidat : réparation de candidat, contrôles indépendants |
| researcher | ReAct | candidat : recherche et preuves |
| documentalist | ReAct | candidat : documents, extraction, artefacts |
| browser.qa / machine.qa | ReAct | candidats : observation et interaction séparées, tests isolés |
| coordinator | ReAct | candidat : délégation et messages bornés, pas de mutation Git autonome |
| procedure | state_machine | candidat : sous-procédure locale, checkpoints |
| longrun | ReAct durable_session | candidat : reprise réelle de session |

Les profils exemples ne sont pas des certificats ; aucun profil n'est automatiquement exécutable. Les plafonds exemples sont des paramètres de conception et non des mesures de performance. Un agent concret peut combiner rôles et capacités admises ; nouvelle enveloppe = nouveau profil/version et qualification. Aucune matrice exhaustive de toutes les combinaisons n'est nécessaire : qualifier familles, invariants et interactions à risque, puis vérifier les instances par sous-ensemble. Les capacités nouvelles dans une version SDK doivent être traduites en identifiants logiques et testées avant promotion. Ajouter une nouvelle capacité logique nécessite un amendement explicite et fixtures ; une version inconnue est refusée.

## 4. Contrat de résultat et événements (spécification sémantique, codecs ultérieurs)

Les sorties standard utilisent AgentResult existant, normalisé par adaptateur : arrêt/erreur, coût et incertitude, références de preuves, capacité/contexte et résultat métier. Succès d'agent != réussite de tâche. États d'exécution à préserver : demandé, admis/refusé, actif, suspendu (humain, budget, dépendance), interrompu, à réconcilier, terminé ; la machine du projet et le RunStore demeurent autorités. Événements : run/instance/parent/activation/epoch, id stable, causation, type, timestamp, payload ref ; inférence envoyée/réponse connue ou inconnue, outil préparé/effet observé/indéterminé, enfant créé/résultat, message, transition, checkpoint, contrôle. Studio lit les événements ; pas de verdict calculé en UI.

## 5. Suite

P2.1f.2 : catalogue réellement centralisé ; traduction logique vers bindings natifs (file.read -> workRead etc.), profils et contraintes de mandat. P2.1f.3 : raccordement obligatoire au constructeur et reçus de résolution. P2.1f.4–6 : homologation par profil/contrat/SHA adaptateur/SDK/options et preuves, verrou de compatibilité, repin et retour arrière ; ancienne implémentation préservée. Aucun nouveau module SDK exigé avant cette qualification.

Tests du lot : compile pure sans SDK ; JSON strict, round-trip, empreinte, refus d'élargissement, limites réflexives/délégation/messages/états, effets navigateur, checkpoint durable. Fixtures 16 profils + composition ; intégrés à F0 et Wave A. Pas de compilation locale ni de réel fournisseur ; CI requise. La validation présente ne prouve ni disponibilité, ni qualification, ni effet, ni conformité d'un adapter ; elle ne change pas les parcours de production.

Complément : `schemas/agent-profile.v1.schema.json` et `schemas/agent-composition.v1.schema.json` exposent la structure JSON Schema 2020-12 (pas les invariants interchamps ni l'admission). Un consommateur Python stdlib indépendant teste les mêmes fixtures et quatre contre-exemples structurels en Wave A. Version logique actuelle exacte `1`; versions inconnues rejetées, transitions/checkpoint indispensables ne peuvent être déclarés facultatifs. Les limites sont encodables sans perte d'entier JSON dans Studio.

Correction CI 47548679679 : 9 jobs indépendants verts, offline-foundation bloqué par staticRead en contexte runtime dans test_agent_contract_v1.nim:5. Lecture des deux fixtures déplacée dans des constantes compilées, parsing toujours à l'exécution ; aucun test ou invariant affaibli. Qualification fonctionnelle du nouveau contrat encore requise.
