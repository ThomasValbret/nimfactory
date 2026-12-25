# Lot 2b.3a — Correction du scénario de reprise E2E

CI rouge observée : [51741032342](https://github.com/ThomasValbret/nimfactory/actions/runs/51741032342), HEAD `275061186c264618e4b6f3f7dc52f0e76c603e9e`, job `offline-e2e-3` 159951744786. Le scénario E2E-T3-FA2-FA6-005 échoue sur une assertion après 14 réussites : `project resume verdict != done: interrupted`. Les onze autres scénarios T3 passent. Le lot introduit volontairement une séparation entre inspection d'une tentative inconnue et autorisation explicite de la répéter.

## Correction

Le scénario conserve la panne drop_connection, l'absence de faux done et la présence du coût inconnu. Après rétablissement du transport : resume --execute doit rester interrupted avec retry_step, automatic_relaunch=false, zéro appel déclaré et aucun nouvel envoi HTTP ; un run direct doit refuser reconciliation_required sans nouvel envoi. Un project step distinct autorise exactement un nouvel envoi ; il doit vérifier le pas. Un run final doit sceller done avec le contenu attendu, sans nouvel appel et sans convertir le coût inconnu antérieur en coût connu. Le rejeu du command_id en échec doit conserver son résultat historique et ne rien envoyer. Le moteur, les autres tests et les seuils CI sont inchangés.

## Qualification

Pas de compilateur Nim local dans cette session ; le scénario corrigé doit être exécuté par la CI du nouveau candidat. Les résultats du run rouge ne sont pas assimilés à une validation du correctif. Aucun appel de modèle externe, aucun changement de pin.

## Second passage — correction du champ de comptage public

Run [51742862132](https://github.com/ThomasValbret/nimfactory/actions/runs/51742862132), HEAD `397dbbdd98d7ba6157d6aa5ca15f2383a8be1e8d` : 11/12 jobs de contrôle réussis ; seul offline-e2e-3 échoue (job 159958077720). Le scénario corrigé obtient 41 assertions réussies et deux échecs : « resume spent a provider call » et « blocked run spent a provider call ». Les contrôles indépendants de callCount HTTP, le refus automatique, le retry explicite, done, le contenu final et la conservation du coût inconnu réussissent. Les deux assertions lisaient provider_calls_this_command avec défaut -1 alors que le reçu public garantit new_provider_calls et new_api_calls via annotateSpend (project_command.nim). buildGenericReceipt ne propage l'ancien champ interne que s'il existe. Le test doit utiliser le contrat public, pas un champ facultatif.

Correction : contrôler new_provider_calls et new_api_calls à zéro pour resume et run refusé ; exiger aussi un nouvel appel déclaré pour le retry explicite et zéro pour le rejeu historique. Conserver intégralement les compteurs HTTP indépendants et les autres assertions. Aucun changement du moteur ni du seuil CI. Résultat du candidat corrigé à établir par la CI ; compilation locale indisponible.
