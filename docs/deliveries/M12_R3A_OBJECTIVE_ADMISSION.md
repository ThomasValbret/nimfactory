# M12-R3a — Admission déterministe des contrôles déclarés

Base : main a00e53acc4dd29e1696232b0805b7a1c8ad580e1 (#76 fusionnée). Aucun appel fournisseur payant.

- Validation des contrats explicites avant fallback ; absence historique toujours compatible.
- Contrôle avant publication ask/revise des tokens du contrat actif, final_criteria et critères bruts de chaque étape. Les identifiants de recette sont résolus depuis la recette hôte, pas le candidat. Une obligation finale supplémentaire ne peut pas être effacée par normalisation, hors remplacement opérateur explicite.
- Réutilisation des parseurs command_case, stdout, cli_case et de la classification codeObjective R1. Les missions de code explicites nécessitent un contrôle comportemental potentiel dès admission. Les reçus physiques R1/R2 restent nécessaires à la clôture.
- Reçu host-owned objective_admission dans les rapports et événements de publication, identités R1b, rattachement aux étapes normalisées avant step sizing et gate de mission. Ce reçu n'est jamais une preuve d'exécution. Le champ semantic_coverage vaut not_established.

Tests : banc test_objective_pipeline.nim (Wave B engine), serveur HTTP local : token inconnu, obligation finale perdue, squelette avec smoke, contrat malformé, plan valide, révision rejetée sans changement de version. Aucun test retiré.

Limites : qualification CI nécessaire (pas de compilateur local). Pas de preuve de pertinence d'un cas par rapport au brief, pas de test secret ni analyse mutationnelle, pas de migration des contrats synthétisés, pas de garantie de faisabilité runtime ni d'exhaustivité de l'allocation des fichiers. Les recettes restent des politiques hôte. R3b : extraction et rattachement indépendant des exigences et qualification de leur pouvoir discriminant, avant R4.
