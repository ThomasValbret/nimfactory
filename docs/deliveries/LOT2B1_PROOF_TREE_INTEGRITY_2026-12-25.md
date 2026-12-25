# Lot 2b.1 — intégrité des preuves de vérification

Base : `a045b9cb262d38a0482c22dfc180e386f4fd7259` (fusion #92). Le lot 2a prépare désormais le codeur natif à partir des fichiers du dossier Git courant. Le lot 2b est fractionné afin de qualifier séparément l'identité des arbres, la vérification des obligations sur la destination et la récupération des effets inconnus.

## Correctifs proposés

- La frontière commune `verifyStepCriteria` mesure l'empreinte réelle avant et après le contrôle, y compris pour les contrôles génériques et les recettes historiques. Une différence, une identité absente ou un reçu global associé à une autre identité invalide le résultat ; les résultats bruts sont conservés dans les détails mais ne sont pas publiables comme preuves actives. Les contrôles existants ne sont pas assouplis.
- `runFinalChecksOnFrozen` ne fait pas confiance à une empreinte live transmise par un appelant ; elle est recalculée et comparée aux observations après vérification. Pas de ledger de clôture sur un arbre périmé. Les deux voies de clôture du pipeline recontrôlent l'identité avant tryMarkDone ; le rafraîchissement d'une preuve périmée exige la même identité dans le résultat exécuté.
- Un aperçu doit être une copie identique avant exécution et rester identique après. Le candidat d'origine est également recontrôlé ; un oracle local doit rester hors du candidat et de la destination, avec son empreinte inchangée. Les vérifications de provenance de l'oracle précèdent les mutations Git de livraison. Les reçus d'aperçu et de destination identifient la portée preview_command_or_oracle : cela ne qualifie pas encore toutes les obligations de mission.

Les compilations génériques Nim/C écrivent maintenant leurs binaires (et le nimcache Nim) dans un dossier temporaire externe, supprimé à la fin de la vérification. Cela évite d'invalider la preuve à cause d'un artefact de compilation créé par le vérificateur lui-même. Un témoin supplémentaire compile réellement un programme Nim sans changer l'empreinte du projet.

## Qualification demandée

Les témoins ajoutés à test_m10_lota_delivery.nim et test_m11_etape2_delivery.nim sont dans des suites CI existantes. Ils exercent le port réel de contrôle structurel avec une modification bénigne injectée après un PASS (arbre jetable), le refus d'une empreinte live périmée, le recontrôle et le refus d'un aperçu dont l'oracle modifie sa copie malgré PASS. Ils vérifient aussi un aperçu stable et le refus d'un oracle situé dans le candidat/la destination. Aucune assertion historique n'a été retirée. Le compilateur Nim et le clone GitHub ne sont pas accessibles dans cette session ; le résultat de compilation et d'exécution doit être établi par la CI du candidat. Aucun appel de modèle, aucun changement de pin.

## Limites / suite

Ce contrôle observe l'identité de contenu aux frontières ; il ne rend pas les vérifications atomiques, ne détecte pas toute mutation transitoire et ne constitue pas un confinement système. L'algorithme de manifeste et ses exclusions historiques ne changent pas. Les divergences entre copie et identité à la publication, la réexécution des obligations de mission sur la destination réelle (au lieu de la seule preview), la séparation de ces verdicts dans les projections et la réconciliation J03 restent dans la suite 2b. La livraison automatique conserve pour l'instant sa précondition d'index propre ; les chemins legacy ne sont pas déclarés intégralement qualifiés.
