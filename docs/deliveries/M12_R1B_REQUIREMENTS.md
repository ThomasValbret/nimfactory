# M12-R1b — Identité stable des exigences et amendement opérateur de contrôles

Base 595d138ddc520aee83c67e6a10089e86d32bf9e1 après #72, CI PR 48319946340 12/12 réussie. SDK et nimgraph inchangés. Cette tranche conserve les autorités RunStore/BudgetLedger/CheckRunner et l'ancien contrat ObjectiveContract /0.1.

## Identité et provenance

La projection requirements garde revision_id=plan_vN pour compatibilité. requirements_revision est SHA-256 du contenu canonique (projet, brief, goal, toolchain, ensembles triés et dédupliqués checks, expected_files, excluded_paths), indépendant de la numérotation du plan et de l'ordre des listes. requirement_id est SHA-256 du couple projet/check_id, stable quand les autres obligations changent. Il ne prouve ni équivalence sémantique de deux checks ni identité de leur implémentation de recette ; le vrai check_id, les preuves et la version de plan restent inchangés. Les sources de final obligations sont celles existantes (dérivation du plan, pas approbation humaine prétendue). Les reçus d'amendement host-owned sont persistés séparément de plan.raw dans ProjectDoc et exposés par requirements. CLI et Studio conservent leurs projections communes.

## Amendement opérateur explicite (pas de nouvelle commande)

Sur contrat explicite non scellé, exécuter project revise autonome, avec --command-id inédit, --expected-plan-version courant, --refinement 'objective-amendment:JSON'. Exemple (remplacer empreinte, version, chemins et contrôles par les valeurs réelles de project status) :

```bash
nimfactory project revise --store state.sqlite --project-id demo \
  --expected-plan-version 1 --command-id amend-001 \
  --refinement 'objective-amendment:{"schema":"nimfactory.objective-amendment/0.1","expected_requirements_revision":"requirements-EMPREINTE","reason":"Corriger une attente erronée","checks":["file_exists:hello.py","program_runs","stdout_exact:salut"]}'
```

La liste checks est une **remplacement complet autorisé**, pas une proposition LLM. Le brief d'origine, toolchain, expected_files et excluded_paths ne changent pas. Le moteur refuse avant appel JSON strict invalide/doublon/inconnu, version/empreinte obsolètes, raison vide, checks vides, absence command_id, tentative de retirer une obligation de présence d'un expected_file, contrat legacy, projet déjà scellé et route run imbriquée. La révision réussie publie contrat normalisé et reçu before/after, removed/added, command_id, versions sous le CAS et lease existants. Un échec du modèle ne publie pas l'amendement. Les contrôles retirés restent interdits aux futures propositions non autorisées, et le superviseur R1a ne peut pas sceller sur une preuve structurelle. Une révision ayant des étapes qui demandent encore un contrôle retiré est refusée. Le moteur ne transforme pas les anciens reçus en nouvelles preuves. Le plafond de réflexion demeure.

## Vérification

Nouveaux cas dans test_objective_pipeline.nim (serveur HTTP local, aucune API payante) : identité stable sous ordre/version, nouvelle empreinte quand check change, même requirement_id pour obligation conservée, refus avant POST (empreinte stale, champ excluded_paths, command_id absent), modification autorisée persistée/rechargée, conservation brief/fichiers/exclusions, ancien expected_plan_version refusé avant POST, proposition ultérieure ressuscitant un contrôle retiré refusée. Les tests précédents restent. Compilation Nim et CI à confirmer.

## Limites

Ce lot ne constitue pas un registre complet des exigences linguistiques. Les checks sont encore les tokens existants, pas des CheckSpec discriminants ; R2 s'en charge. Une correction de la demande en langage naturel ou une modification de fichiers/exclusions/toolchain nécessite un autre mécanisme explicite, non fourni ici. Les tests n'exercent pas encore l'UI interactive ou la réautorisation d'un contrôle retiré sur un projet réel. L'identité ne certifie pas la sémantique d'une recette, n'autorise aucun outil et ne modifie pas les historiques. Pas de migration automatique des contrats legacy. Le contrat explicite peut encore avoir des obligations initiales mal dérivées (R3). Pas de fusion ni appel payant.
