# Fiche 9 — Autocorrection et comparaison des modèles

## Incident du 26 décembre 2026

La [synthèse de la fiche 9](https://github.com/ThomasValbret/Omnitest/blob/99bc032fe7d0f6c21605a2f5d539ffbd96912487/runs/run-20261226T031249-f419248059452524/evidence/attempt-20261226T031249-c26d7654cf666bd7/2/nimfactory-summary.json)
porte sur `82e718d6aee6d320c792d2a342d294294ea13352`, dont l’arbre Git est
celui de la fusion de la [PR 107](https://github.com/ThomasValbret/nimfactory/pull/107).
La préqualification et l’agrégation multifichier sont livrées en trois et
six envois. L’extension de la commande existante échoue en seize envois.
Les deux vérifications échouent. La première révision est admise, la
seconde est refusée. Le moteur conserve la version 2 sans livrer la
modification. La synthèse ne permet pas de savoir quel contrôle du programme
a échoué ni pourquoi le dernier plan a été refusé. Le plafond de 5 USD
n’est pas atteint.

En rejouant les trois missions hors ligne avec le moteur de la fiche 9,
trois refus distincts donnent la même suite de verdicts et 25 envois.
Un plan vide, un identifiant répété et un inventaire de mission invalide
ont le même premier rejet `revision_wire_or_json` suivi de `plan_failed`.
Ces témoins expliquent l’ambiguïté du rapport historique. Ils ne permettent
pas de reconstituer la réponse réelle du fournisseur.

## Comportement attendu

Après une révision automatique, le codeur repart de la base autorisée. Le
moteur rattache un diagnostic à l’étape en attente qui a échoué dans la
version précédente. Il exige le même identifiant, le même groupe, le même
périmètre explicite de fichiers, la même affectation et le même profil.
Il filtre les contrôles retirés et limite le contexte à trois échecs et
2 000 octets, notes de révision comprises. Le diagnostic reste privé.
Il ne contient ni le diff complet ni un arbre à réutiliser. Aucune preuve
de réussite ne peut en être déduite.

Pour un codeur outillé, une correction locale exige un candidat terminé
dont les effets, l’empreinte et le coût sont connus. Un seul fichier doit
être autorisé et modifié. Chaque échec doit provenir d’un `command_case`
comportemental exécuté sur ce fichier et sur ce même arbre. Un fichier
manquant, une erreur de configuration, une vérification suspendue ou une
modification multifichier ne suffisent pas. La révision habituelle ou le
traitement des contrôles bloqués s’applique alors.

Le moteur enregistre l’intention avant l’envoi au courtier. Une seule
proposition de correction est autorisée sur ce candidat. L’application
se fait dans une copie isolée. L’identité de la source, celle du candidat
rejeté, le remplacement du seul fichier autorisé et les preuves des
contrôles rejoués conditionnent l’acceptation. Le contrôle externe sur la
destination livrée reste obligatoire pour qualifier la mission.

## Témoins hors ligne

Les tests utilisent des tarifs et des réponses HTTP synthétiques sur la
boucle locale. Les outils, les écritures Git, le journal, le budget,
les vérifications et les oracles sont ceux de la CLI.

| Témoin | Résultat requis |
| --- | --- |
| Sortie incorrecte puis correction juste | Livraison en quatre envois, plan v1, une correction locale, aucune réparation de compilation |
| Tentative d’écriture hors cible puis plan vide | Fichier interdit absent, aucun livrable, refus `empty_steps` |
| Nouvelle sortie incorrecte puis identifiant répété | Seconde vérification en échec, aucune livraison, refus `invalid_step_id` |
| Fichier obligatoire omis parmi plusieurs | Aucune réparation locale, contrôle manquant et notes transmis à l’étape révisée uniquement |
| Plan réparé mais revue indépendante défavorable | Refus à l’étape `brief_review` |
| Rejeu d’une commande terminée | Aucune émission supplémentaire |
| Données privées ou codes inconnus | Aucune chaîne libre dans les nouveaux champs publics |

## Protocole de la fiche 10

Le corpus, les oracles et les paramètres de génération restent ceux de
la fiche 9. La comparaison porte sur `gpt-oss:120b` (A) et
`mimo-v2.6-pro` (B) avec Ollama Cloud. Les quatre passages partagent
5 000 000 micro-USD et 192 envois au maximum. Chaque requête est limitée
à 8 192 jetons de sortie, avec un contexte de 32 768 jetons. Une seule
inférence peut être active. La préparation exige des tarifs connus pour
les deux modèles et l’exécution exige une approbation du plan scellé.

| Numéros dans la synthèse | Passage | Missions dans chaque groupe |
| --- | --- | --- |
| 1 à 3 | A1 | Préqualification, agrégation, extension |
| 4 à 6 | B1 | Préqualification, agrégation, extension |
| 7 à 9 | B2 | Préqualification, agrégation, extension |
| 10 à 12 | A2 | Préqualification, agrégation, extension |

Les quatre préqualifications sont exécutées avant les missions principales.
Comparer par modèle les livraisons qualifiées sur quatre missions principales,
le nombre de corrections locales tentées et vérifiées, les révisions,
les envois, les jetons, les coûts estimés et les durées. Dénombrer aussi les
blocages et les résultats inconnus. Le coût total inclut les échecs. Deux
répétitions permettent de détecter une divergence entre passages. Elles ne
suffisent pas à établir une supériorité générale. Un passage sans échec
localisable ne mesure pas l’efficacité de la correction locale.

## Reproduction du correctif

Le [commit de code](https://github.com/ThomasValbret/nimfactory/commit/54de25bd19fdbbe5d13f034a0952b81da1f32d7e)
et le témoin local `72e52858b95fb45e61d5d11c0b9c35c30c3d2867` partagent
l’arbre Git `src` de référence `e6dcb8b508df04c4896117956411cad0b49f157e`.
Avec Linux x86_64 et Nim 2.4.2, le binaire local de contrôle compilé
sans le mode release a pour SHA-256
`b66df5724ac2806d5bfcd150c872a2257d7eb0294f08f99ce9ee67f5105866fd`.
Une recompilation depuis le commit publié embarque une autre identité.
La fiche référence le SHA publié. La préparation scelle son propre binaire.

Sur l’ancien moteur, la première relance locale attendue est absente et le
codeur révisé reçoit « aucune ». Sur le correctif, le test de la CLI observe
une correction locale, zéro réparation de compilation et aucune dépense
supplémentaire au rejeu. Les deux contre-épreuves conservent le même
premier rejet de catalogue et distinguent le plan vide de l’identifiant
répété. Les réponses simulées ne mesurent pas la capacité des modèles à
produire spontanément ces corrections.

Pour rejouer les contrôles avec les dépendances épinglées et un arbre de
sources propre, depuis la racine du dépôt, utiliser les commandes suivantes.

```bash
export NIMFACTORY_ALLOW_NETWORK=0 NIMFACTORY_DISABLE_KEYS_FILE=1
mkdir -p build
nim c --hints:off --warnings:off --path:src -o:build/nimfactory_cli src/nimfactory_cli.nim
python3 -B tests/service/test_campaign_cli.py build/nimfactory_cli \
  CampaignCLI.test_tooled_behavior_repair_and_revision_diagnostics \
  CampaignCLI.test_tooled_revision_preserves_rejected_candidate_and_reuses_step_id \
  CampaignCLI.test_corrected_plan_still_requires_independent_review
python3 -B tests/service/test_omnitest_recipe.py
nim c -r --hints:off --warnings:off -o:build/test_tooled tests/project/test_m10_lotb_tooled_coder.nim
nim c -r --hints:off --warnings:off -o:build/test_witnesses tests/project/test_witnesses_t1_t2_t3.nim
```

La CI exécute aussi `tests/service/test_omnitest_bridge.py` avec la CLI
Omnitest du commit `537368758cb6d25c35f2f9c2d877e43644cf2920`. Ce test
utilise une clé factice et un serveur HTTP de boucle locale. Il vérifie
l’ordre des modèles sur les requêtes réellement reçues, le nombre de cas
dans le plan scellé et le plafond unique du journal de dépenses.
