# P2.1f.2 — Catalogue de production v1, sans homologation implicite

Base Factory e3703b089a20d9e2a4bcd61a0c363d6fe4c7299a, CI main 47568421839 verte (11/11). SDK inchangé. Le catalogue embarqué dans agents/profile_catalog_data.nim contient les seize définitions de référence exactes, protégées par les fixtures F0 précédentes (empreintes identiques). Pas de fichier JSON mutable à l'installation ni de dépendance supplémentaire. Le module pur contracts/agent_catalog_v1.nim expose parsing strict, sérialisation canonique, empreinte du catalogue, recherche id/version exacte (aucun latest/alias/fallback), aperçu d'enveloppe et état de route. Le module agents/profile_catalog.nim est l'unique point de lecture du catalogue embarqué. Aucun certificat n'est émis ici.

## Inventaire

Sept routes candidates : direct, planner, reviser, coder.edit, coder.create, coder.verify, specialist.ro. Neuf profils planifiés : reviewer, repair, researcher, documentalist, browser.qa, machine.qa, coordinator, procedure, longrun. Chaque entrée porte des blockers explicites. Le catalogue n'accepte pas un état homologated : la qualification appartiendra au verrou distinct P2.1f.4–5. Une définition de profil future peut être consultée et composée sans être exécutable. Une entrée planifiée ne peut exposer de route.

## Traduction candidate dans adapters/nimagent/profile_bindings.nim

| Capacité logique | Binding candidat |
| --- | --- |
| model.text | BrokerPort.text ou AgentBuilderPort.text selon route |
| model.structured | BrokerPort.structured (planner/reviser) |
| file.search / read | workSearch / workRead sur routes natives |
| file.edit | workEdit (codeurs uniquement) |
| file.create | workCreate (création uniquement) |
| machine.command | workCommand (coder.verify uniquement) |
| memory.project.read / skill.select | sélection Factory et ContextContributor SDK, codeurs et spécialiste |
| evidence.report | non traduit dans ce lot ; qualification sémantique nécessaire |

Projection exacte des capacités demandées, non des capacités du profil entier ; refus d'enveloppe avant projection, pas de traduction pour profil planifié. Les capacités non traduites sont distinguées en requises/facultatives. Même si toutes sont traduites, execution_authorized=false. Aucun binding exécutable, registre d'outils, provider ou appel SDK nouveau. La sélection pure du codeur distingue edit/create/verify et signale machine.command indisponible lors d'une demande de création + commande ; pas d'élargissement de profil silencieux. Le moteur actuel reste inchangé.

## Écarts observés à résoudre dans P2.1f.3

- Plafonds de référence 8 inférences/16 outils/4096 tokens de sortie pour les codeurs ; le parcours actuel autorise max_iterations 1..16 et un binding de sortie configurable. Ne pas tronquer silencieusement : établir limites physiques et politique de migration avant enforcement.
- Le spécialiste legacy accepte des demandes search-only ; specialist.ro v1 requiert file.read. Refuser explicitement ou définir une nouvelle composition homologable sans auto-attribution de lecture.
- La création SDK 0.5.1 ne lie pas workCommand ; les contrôles indépendants Factory restent disponibles, ne pas présenter cette capacité agentique comme active.
- Planner/reviser ont des routes structurées existantes, mais le result_schema target-v1 doit être raccordé au résultat réel et les contributeurs de mémoire/skills ne sont pas reliés à ces routes directes.
- L'homologation doit porter sur le tuple profil, contrat, adaptateur, SDK, options et témoins. Le présent lot n'en établit aucun.

## Qualification

Tests F0/Wave A : 16 identités et empreintes comparées aux fixtures historiques, tri canonique et round-trip, refus doublons/états/routes/champs/schémas non valides, recherche exacte, refus de capacités et limites hors profil, mapping des sept routes, non-exécution des neuf profils planifiés, absence de droits implicites dans création/spécialiste. Les tests existants sont conservés. Pas de compilation locale Nim disponible, pas d'appel fournisseur ni livraison binaire ; qualification CI requise. Prochain lot : P2.1f.3 raccordement obligatoire au constructeur et reçus, sans confondre projection candidate et admission des outils réellement liés.
