# Lot 3 — Contrôle de Studio pendant une exécution

Le 25 décembre 2026, sur la fusion de [#96](https://github.com/ThomasValbret/nimfactory/pull/96) à `3ccc5a32aab49d651942b12fad585a1dd224a460`. Les treize contrôles de [main](https://github.com/ThomasValbret/nimfactory/actions/runs/51753859900) ont réussi.

## Parcours et garanties

- Studio demande `Prefer: respond-async`. Le serveur signale la prise en charge après l’inscription de la commande et la validation de la version. Les commandes et les lectures coûteuses passent dans des threads distincts de la boucle HTTP. Pour les clients antérieurs, les opérations historiquement synchrones attendent le résultat sans monopoliser cette boucle. Les traitements de lecture, de mutation et d’intervention disposent de places séparées (8, 8 et 4). Ces limites locales du serveur ne changent aucun quota de modèle. Une saturation renvoie 503.
- Avant le POST, l’onglet enregistre ensemble projet, commande et identifiant dans `sessionStorage`. Aucun texte de fichier ou de prompt n’y est stocké. Les interventions conservent leur propre identité. Après une coupure, un 404 ou une réponse étrangère, Studio consulte le reçu par GET. Le suivi reprend au rechargement. Une réponse incertaine ne déclenche aucun nouveau POST automatique. Si l’écriture initiale du suivi échoue, l’envoi est refusé avec un message.
- Le journal SQLite décide de la pause sous transaction. Un travail actif produit `project.pause_requested`. Une écriture concurrente ne peut pas effacer la demande. Le moteur s’arrête à la frontière de l’étape. La libération du dernier bail couvre aussi une étape directe et les sorties sur erreur, en conservant le verdict obtenu. Une pause atteinte exige une reprise explicite. Après perte du processus, une demande sans exécution active peut être confirmée par l’opérateur.
- Les lignes du graphe et l’inspecteur utilisent les agrégats de `usage_by_task` par identifiant. Le coût inconnu est distinct du zéro mesuré. Les compteurs absents restent absents ou nuls au sens JSON. L’affichage ne complète pas les mesures manquantes.
- La récupération interactive propose les actions admises par le moteur. Réconciliation du journal et restauration des fichiers demandent deux autorisations distinctes selon l’action choisie. Le serveur compare le plan et l’identifiant d’effet affiché, y compris sous le bail de récupération. Un journal remplacé entraîne `stale_delivery_effect`.

## Qualification locale

Le code testé est [ab1522d4](https://github.com/ThomasValbret/nimfactory/commit/ab1522d4fb1502e1a933fefc8e4747d2313ec7fc), arbre Git `2bca8f5f623ea9d79a9d40bc01139d9ece88fbe3`. Compilation Linux x86-64, Nim 2.4.2, threads et ORC, version de production. Les révisions de `SOURCE_REVISION` sont inchangées.

| Artefact local | SHA-256 |
| --- | --- |
| `build/nimfactory-studio` | `3cb5babf014290f312f7ee044460b1b69754f4609edfbb6e65c7782fb111dee7` |
| `build/studio/client.js` | `6ad7d40571809c6b312168c0c016d010c2b12a6a7fa80a596cc8a8e68a2ca933` |

Les quatre contre-épreuves initiales ont échoué sur la base. Les cinq cas SQLite du lot passent sur le candidat. Le parcours HTTP réel vérifie l’accès à l’instantané pendant une opération longue, la déduplication et la pause entre deux contrôles Python déterministes. La première étape conserve son arbre accepté, la seconde reste en attente puis se termine après reprise, avec zéro appel fournisseur. Chromium 140 a confirmé la perte du POST après acceptation, le rechargement, les consultations 404 et étrangères, une intervention concurrente, l’annulation de la restauration et le refus d’un effet remplacé. Les contre-épreuves T1, T2 et T3 sont restées bloquées.

Chromium a aussi vérifié deux défaillances du suivi. Un refus de stockage de l’identifiant empêche tout envoi. Une commande active inscrite dans le journal sans thread associé reste d’issue inconnue. Annuler puis confirmer l’arrêt du suivi laisse l’enregistrement serveur intact, sans nouvel envoi. Pour ce dernier cas le test insère un enregistrement orphelin dans SQLite.

### Publications concurrentes

Le test de charge a révélé une collision de fichiers temporaires entre deux écritures de manifeste. Le nouveau témoin F1 a également détecté plusieurs premiers créateurs pour le même contenu sur la version initiale. La publication utilise désormais des fichiers temporaires créés de façon exclusive. Un verrou par groupe d’empreintes protège la lecture, la fusion des origines et le remplacement atomique du manifeste dans un même processus. Cela ne coordonne pas deux serveurs indépendants sur un dossier partagé.

Six passages complets de F1 ont réussi. Sur chacun, huit threads écrivent quatre fois le même contenu via des instances distinctes. Un seul dépôt crée le manifeste, les huit origines sont lisibles et aucun fichier temporaire ne subsiste.

Le test complémentaire `tests/studio/test_studio_command.nim` a terminé ses seize projets concurrents et ses vingt écritures partagées. Sur cette machine, son client historique expire parfois après cinq secondes à la première étape synchrone. Deux compilations à froid avec GCC ont pris 3,28 et 3,61 secondes dans l’arbre de travail et l’arbre vérifié. Un chronométrage séparé de la boucle HTTP a atteint la fin du parcours, y compris le second projet. Le cache GCC réduit la durée sans garantir ce délai. Le test et ses seuils sont inchangés. Le parcours asynchrone du lot est contrôlé séparément en CI.

## Reproduction hors ligne après installation des outils et des révisions épinglées

```bash
export NIMFACTORY_DISABLE_KEYS_FILE=1
unset NIMFACTORY_E2E_REAL_API
nim e scripts/build_studio.nims
sha256sum build/nimfactory-studio build/studio/client.js
nim c -r --hints:off --warnings:off -o:build/lot3art tests/f1/test_artifacts.nim
nim c -r --hints:off --warnings:off -o:build/lot3 tests/studio/test_lot3_control.nim
python3 tests/studio/lot3_browser.py
nim c -r --hints:off --warnings:off -o:build/witnesses tests/project/test_witnesses_t1_t2_t3.nim
NIMFACTORY_REQUIRE_CHROMIUM=1 bash scripts/test_wave_b_m1.sh studio
```

Le test navigateur utilise Playwright et Chromium, avec `NF_CHROMIUM_BIN` facultatif pour désigner le binaire du nouveau scénario. La CI complète qualifie la PR sur son propre environnement.

## Limites

La pause est coopérative. Un sous-processus ou un appel déjà engagé peut finir. La fermeture définitive de l’onglet ou la suppression de son stockage peuvent perdre le suivi local. Le journal serveur reste l’autorité. Arrêter explicitement un suivi ne tue aucun traitement et ne tranche aucune issue externe inconnue. Les brouillons non enregistrés ne sont pas sauvegardés par ce mécanisme. Les vérifications du lot 2b.3b continuent de conditionner la restauration. Le test Chromium couvre l’annulation et le refus d’une restauration périmée. Les tests de livraison M11 couvrent les effets Git et fichiers réels. Aucun modèle payant ni campagne généraliste n’a été lancé.
