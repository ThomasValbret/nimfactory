# M12 P2.1f.4b.3b — Clôture de la campagne offline ciblée

Base 2e9cc5e23acd166d444a0eb4c9e5c125349b3143 (PR #68 fusionnée ; CI 48200661527, 12/12). SDK, catalogue, dépendances et matrice inchangés.

## Défauts et décisions

- Le SDK épinglé executeApprovedCommand utilise le timeout de la commande (30 s pour criteriaToApprovedCommands) ; le délai Factory ne préempte pas le subprocess déjà engagé. Aucune nouvelle boucle ou invocation directe d'outil. Recontrôle après exception SDK et phase de refus dans le reçu profilé. Un timeout avec delta ne suffit pas à confirmer l'ensemble des effets ; état indeterminate et pas de vérification de candidat suspendu comme max_steps_reached.
- Un fragment quelconque pouvait faire apparaître memory.project.read dans la composition, bien qu'aucune contribution ne soit préparée. Même filtre que knowledgeContributors (fkMemory, contenu, référence).
- La révision complète hybride/legacy acceptait silencieusement les invalidations inconnues, dupliquées, non textuelles ou mal typées. Pour le parcours profilé, référence unique à une étape existante et interdiction d'un delta et d'un plan complet simultanés. Compatibilité des dialectes valides maintenue ; parser historique non profilé inchangé.
- Le runner Python ne retenait pas la preuve NF_PROFILE_BUDGET_WITNESS de #68 ; elle devient obligatoire, ainsi que les observations des deux variantes spécialistes.

## Vecteurs

tests/qualification/test_native_profiles_v1.nim : vrai workCommand SDK avec observation ignorée du Git (start, sleep 6, finished), deadline agent 5 s, un broker, un dispatch, coût 5, aucun succès ni promotion, effet global indeterminate même si un delta est observé. Observation indépendante du fichier fixture, pas une preuve de préemption. Skill valide et mémoire référencée réellement présents dans les messages, fragment sans référence absent, options manquantes refusées explicitement sans bloquer, outil non accordé absent du schéma, skill obligatoire absent zéro envoi. Les deux spécialistes RO restent dégradés pour diagnose-readonly lorsque ses deux prérequis ne sont pas présents.

tests/qualification/test_plan_profile_results.nim : parcours ask/revise réel loopback/SQLite, six appels initiaux inchangés, deux refus full-plan (invalidation inconnue/dupliquée), publications hybrides v3 et legacy v4, relecture et empreintes de versions ; dix POST observés. Pas de preuve modèle retenue.

scripts/qualify_agent_profiles.py : témoins obligatoires, rapport exhaustif des huit identités testées, preuves supplémentaires collectées et limites actualisées.

## Reproduction et réserves

Job offline-profiles, script python3 scripts/qualify_agent_profiles.py ; toute la suite hors ligne reste requise. Compilation locale Nim non exécutée, CI à obtenir, aucune dépense fournisseur. Cette campagne ne garantit ni interruption atomique, ni confinement des effets arbitraires de commandes, ni résistance à tous les crashes, ni tokenisation exacte ni compatibilité de fournisseurs réels ; combinaisons facultatives et schémas métier exhaustifs non qualifiés. Le verrou P2.1f.5 devra refuser les extrapolations et distinguer témoin offline, configuration qualifiée et homologation indépendante. Pas de fusion.
