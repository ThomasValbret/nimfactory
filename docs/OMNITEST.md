# Omnitest : campagnes NimFactory

La couche de test du constructeur reste native : `campaign prepare/run/inspect`,
RunStore, BudgetLedger, BrokerPort et CheckRunner. Omnitest fournit les copies
Git isolées, l'approbation par empreinte, les capacités et la publication.
Le kit de recettes opt-in d'Omnitest (#13) fournit les primitives génériques
de lecture, empreinte, scellement, copie, clés, capacité, preuve. Il est figé
dans le dossier du plan. Pas de dépendance Omnitest dans le produit compilé.

## Hors ligne

Après installation d'Omnitest, enregistrer le checkout NimFactory si nécessaire,
puis `omnitest nimfactory --offline --wait --no-publish`.
Le manifeste .omnitest.json exerce Wave A, les campagnes natives simulées et
les contrôles de l'adaptateur ; pas d'inférence. Les tests de CI restent en place.

## Campagne réelle

La [fiche 11](qa/OMNITEST_FICHE_10.md) compare deux modèles sur un parcours
de bout en bout et un parcours de reprise. Les 48 cas prévus partagent un
plafond de 5 USD. Avant validation, vérifier le SHA de la carte, les deux
tarifs et les deux corpus scellés.

### Configuration historique de la première carte

La carte omnicards/omnicard-1.json sélectionne un modèle représentatif
(gpt-oss:120b, Ollama Cloud), une préqualification et deux missions publiques
distinctes : programme multifichier et modification d'un dépôt propre.
Ce n'est pas le paquet privé du lot 4, ni un benchmark aveugle.
Une seule campagne native sérialisée ; grant modèle 1, pool nommé facultatif
mais demandé par cette carte. Le bail nommé est réservé durant le run complet
(et non uniquement pendant les requêtes), ce qui est volontairement conservateur.

Après mise à jour d'Omnitest incluant le kit, contrôler la section locale
`nimfactory` du fichier de clés (ou sa liaison locale), configurer si nécessaire
le pool `inference-ollama` dans Omnitest et la profondeur de preuve 2.
Exécuter `omnitest run nimfactory --latest --wait`. Examiner le SHA,
les paramètres, le prix et le plafond USD avant approbation explicite du plan.
Le budget de la carte est une proposition et non une autorisation préalable.
Aucune clé lue pendant la préparation. La carte autorise le rafraîchissement
anonyme des métadonnées publiques, jamais une génération. En cas d'échec
du catalogue ou d'identité de modèle, aucun substitut automatique.

L'adaptateur accepte tous les identifiants du registre natif ; pour les
fournisseurs sans découverte tarifaire publique, passer `catalog` avec un
snapshot vérifié local et `metadata-refresh: no` dans les paramètres. Aucun
tarif codé en dur. Le chemin des clés est fourni par Omnitest, non par la carte.
Les endpoints nécessitent une sélection explicite et un tarif correspondant.
Les modèles locaux exigent une carte à budget absent et local-only: yes.

Un pack d'évaluation privé peut remplacer le pack public : même contrat
scenarios.json (scenarios avec CheckSpec oracle), références relatives à
des fichiers et seeds du pack, jamais d'oracle dans la destination générée.
Le pack, le catalogue, le binaire et le helper sont scellés dans le plan.
Les modifications, le SHA compilé, les paramètres, le budget et l'identité
du journal natif sont revalidés avant exécution. La reprise conserve la
même racine ; absence de journal ou effet inconnu bloque tout renvoi.
NimFactory reste responsable de la dépense et de la preuve de livraison.
Omnitest reçoit uniquement une projection structurée des verdicts, des
métriques par cas et du scope budgétaire natif au niveau de preuve 2.
Les preuves brutes, les missions, les sorties et les clés ne sont pas publiées.
Un contrôle sans mesure conserve null, jamais un zéro supposé.
Les journaux locaux restent privés. Une copie isolée ne constitue pas un
sandbox de sécurité pour du code hostile ; exécuter sur un hôte de test
dédié. Aucun appel réel dans la CI.

## Vérification inter-dépôts

Le job offline-campaigns de CI compile Omnitest à une révision exacte,
puis utilise la CLI réelle pour préparer, refuser une empreinte modifiée,
approuver et lancer deux cas avec le moteur natif. Le fournisseur est une
fixture HTTP de boucle locale (clés et tarifs synthétiques). Le reçu exige
les deux preuves de livraison, exactement quatre envois simulés, puis le
refus d'une approbation dupliquée sans nouvel envoi. Ce témoin ne mesure
pas la compétence d'un modèle réel.

## Diagnostic d'un refus avant inférence

Lors d'un refus de préparation, le code 2 ne consomme aucun envoi de modèle.
La dernière ligne du journal privé de préparation porte le code Omnitest V1.
La ligne précédente, `OMNITEST_DIAGNOSTIC_V2`, précise aussi le champ
`checkpoint`. Pour l'examiner, lire uniquement les deux dernières lignes
du fichier `*-preparation.log` indiqué par Omnitest.

| Point de contrôle | Vérification |
| --- | --- |
| `vendor_checkout`, `nim_compile`, `nim_compile_timeout` | Contrôler les révisions et le journal privé de compilation. |
| `binary_identity`, `native_identity` | Vérifier le SHA, la propreté du checkout et l'empreinte du binaire. |
| `models_transport`, `models_http`, `pricing_transport`, `pricing_http` | Examiner l'accès au catalogue ou à la page de prix. |
| `pricing_format` | Vérifier le format de la source officielle. Voir le [rejeu de la fiche 8](qa/OMNITEST_FICHE_8.md). |
| `model_not_observed`, `target_price` | Vérifier le modèle exact, l'endpoint, la présence du tarif et sa fraîcheur. |
| `scenario_pack`, `native_admission`, `seal_plan` | Examiner le paquet de missions, les motifs d'admission ou le scellement. |

La préparation n'exige aucune clé. Un refus ne justifie ni le passage en mode
non strict ni la substitution d'un tarif ou d'un modèle. Un nouveau plan
requiert sa propre approbation. Conserver les anciens diagnostics privés.

La fiche 1 du 25 décembre a préparé un plan, mais le runner s'est arrêté
avec le code 2 et le diagnostic générique configuration, en 203 ms.
[Rapport original](https://github.com/ThomasValbret/Omnitest/blob/16e2bc5a5b0d6580644fd187541f1b795171c5fc/runs/run-20261225T161014-1c10f64a375738fb/report.json).
Ce rapport ne démontre ni une erreur de clé ni une erreur de modèle.
Les exceptions de prévol sont désormais distinguées : arguments, intégrité
et approbation, checkout, journal natif, capacité, disponibilité, credentials
et bail de ressource. Les diagnostics V2 emploient l'allowlist d'Omnitest.
Au niveau de preuve 2, nimfactory-preflight.json indique le point de refus
et l'absence de dispatch du run natif. Aucun texte d'exception ni clé.
Le premier kit v1 regroupait section absente et clé manquante. Les nouveaux
plans exigent CREDENTIAL_FORMAT_VERSION=2 (Omnitest #14), compatible avec le
lecteur historique de NimAgentLibrary. Rubriques nues, INI et Markdown,
alias ollama_key, séparateurs =, : et espace ; accès selon les permissions
du système, fichier régulier borné sans symlink, aucun chmod/chown.
Section locale exacte uniquement : aucune clé d'un autre projet, aucun
repli global. Le diagnostic distingue section et clé absentes. Une mise à
jour d'Omnitest est nécessaire avant une nouvelle préparation.
Le témoin inter-dépôts vérifie maintenant le véritable en-tête Authorization
sur Ollama simulé, avec clés factices dans des sections adjacentes et mode
0640. Il vérifie aussi que les métadonnées du fichier restent inchangées.
Une exception après dispatch reste d'issue inconnue, sans reprise automatique.
Le test de prévol injecte les refus et exige l'absence d'appel au run natif.

### Comparaison avec les campagnes NimAgentLibrary

Source : [fiche 533](https://github.com/ThomasValbret/NimAgentLibrary/blob/omnicards/omnicard-533.json), [lecteur](https://github.com/ThomasValbret/NimAgentLibrary/blob/3c35a28df3a1b148248ee6a2c1bb48f1ba24b94d/scripts/qa/campaign_credentials.py), [gateway](https://github.com/ThomasValbret/NimAgentLibrary/blob/3c35a28df3a1b148248ee6a2c1bb48f1ba24b94d/scripts/qa/campaign_gateway.py). Les deux contrôleurs prennent le chemin de clés transmis par Omnitest. NimAgent choisit sa rubrique exacte, lit un fichier régulier selon les droits de l'OS et acquiert le bail inference-ollama à chaque envoi. NimFactory utilisait à tort un nouveau lecteur INI strict et un contrôle propriétaire/mode. La correction est mutualisée dans Omnitest ; aucune modification de NimAgentLibrary. Les campagnes NimFactory de qualification restent exclusivement Ollama Cloud (demande de Quentin), gpt-oss:120b, 3 USD proposés, sans petit modèle de remplacement. Le registre natif et la réservation de campagne entière sont conservés dans ce correctif ; déplacer le bail au niveau du broker physique nécessite un chantier distinct. Les autres fournisseurs du produit restent disponibles hors de cette carte. Aucun accès aux clés réelles ni envoi Cloud.

## Fiche 3 — refus natif avant émission (25 décembre 2026)

[Reçu](https://github.com/ThomasValbret/Omnitest/blob/c1ec308ce7bb9e98addbdff361b1445298f1ba15/runs/run-20261225T165030-b68d4b2ee7e7525b/report.json) : le runner et le journal natif ont démarré ; une tentative broker, zéro échange physique, zéro token, zéro coût, 523 ms. Le motif détaillé n'était pas publié. L'analyse du SHA exécuté met en évidence un conflit déterministe : le devis du planificateur utilisait le défaut historique 4096, malgré max_output_tokens=8192 dans le manifeste. Le broker refuse correctement une demande au-delà du devis. La source et le témoin reproduisent cette incompatibilité ; ils ne récupèrent pas rétroactivement le motif privé de la fiche 3.

Le calcul de maxTokens emploie désormais l'option déclarée avant le défaut du rôle, lorsque le caller n'a pas déjà fixé son plafond. Les limites de profil, le devis et le registre restent obligatoires. Pour les recettes Omnitest, le manifeste scellé sélectionne explicitement bounded_generation_limits=true : max_output_tokens et timeout_ms sont des plafonds positifs, pas des minima ; le délai restant ou un profil plus restrictif peuvent les réduire. Toutes les autres options sélectionnées restent exactes, et toute augmentation ou valeur manquante est refusée. Les anciens manifestes sans ce champ conservent leur égalité stricte. La politique est intégrée à l'empreinte de cible et de binding ; les preuves rapprochent requête, reçu SDK et valeurs effectives. La projection publique ne transmet que des codes contrôlés et les valeurs numériques de devis/refus, jamais les textes privés. Le témoin inter-dépôts utilise désormais 8192/32768 comme la fiche réelle et exige ces valeurs sur les quatre échanges Ollama simulés. Aucune inférence Cloud.

## Fiche 4 — première préqualification réelle, 25 décembre 2026

[Rapport](https://github.com/ThomasValbret/Omnitest/blob/685ece46a62562d605ad7163a8506d2ed0bd344f/runs/run-20261225T175345-00179199e6735868/report.json) : sur le SHA 27281e4, gpt-oss:120b a livré et qualifié la porte publique (4 échanges). Les deux missions principales ont échoué avec parse_failed (1 échange chacune), aucune livraison. Total 6 échanges, 7136 tokens entrants, 4643 sortants, 3859 micro-USD estimés, aucune réservation restante. Aucun refus avant émission. Les détails privés du rejet du plan ne figurent pas dans le résultat publié ; ce reçu ne permet pas de choisir entre JSON externe, schéma compact et contrôle mal formé.

Le moteur dispose déjà d'une correction bornée du format, mais le contrôleur nettoyait l'environnement et ne déclarait pas cette politique dans le manifeste. La carte suivante active explicitement `plan-format-repair: yes`, scellée par l'approbation et l'empreinte de cible. Le défaut historique reste désactivé ; les anciens manifestes gardent leur identité. Un plan rejeté, dont la réponse complète est connue et imputée, peut déclencher une seule réémission du plan dans la même commande. Les vérifications ordinaires et la revue indépendante du brief restent obligatoires après correction ; leurs éventuels appels supplémentaires sont comptabilisés dans la même enveloppe. Aucun rejeu d'une issue inconnue. Les rejets de plan sont projetés par catégories fixes (JSON extérieur, contrat wire, catalogue de contrôles, command_case, binding du brief, validation de domaine) et le nombre de tentatives de correction de format, sans publier les prompts ou les messages d'exception. Le témoin HTTP simulé vérifie l'activation par manifeste, les deux refus successifs, les métriques et l'absence de troisième réémission ou de replay à la reprise. La qualification des deux missions reste à réaliser avec Ollama Cloud.

Le témoin de revue après correction emploie la même fixture hello et un inventaire ancré sur le brief. Deux variantes de mapping : couvert (oracle final obligatoire) ou uncovered (aucun codage/livraison ni troisième plan). Ces témoins utilisent exclusivement des échanges synthétiques, distincts des trois missions réelles.

## Fiche 5 — contrôle exécutable mal formé (25 décembre 2026)

[Reçu](https://github.com/ThomasValbret/Omnitest/blob/5d534c118e675616ab968903d25b3cb3377931c1/runs/run-20261225T183032-6bba29928b2ef50a/report.json) : le candidat 3dc32de confirme la préqualification (livraison Git, quatre échanges) mais les deux missions principales échouent encore après une correction de plan chacune. 8 échanges physiques, 10754 tokens entrants, 7036 sortants, 5839 micro-USD estimés, 21345 ms, zéro réservation restante. Les deux rejets initiaux sont command_case. La réponse brute et le détail du rejet après correction n'étaient pas publiés. Aucun diagnostic plus précis ne peut être attribué rétroactivement.

La documentation de forme du planificateur omettait les types exacts des champs stdin_text, stdout_contains, stdout_json, exit_code et plusieurs restrictions argv. Le guide est désormais adossé au module command_cases avec quatre exemples génériques contrôlés par le vrai codec (JSON entrée/sortie, rejet non nul, sous-chaînes, unittest). Aucun exemple des oracles de campagne. La forme reste stricte ; aucun contrôle n'est supprimé ou réécrit. Un refus produit un code hôte stable, transmis via les refs de l'erreur du compilateur de wire. La projection publie initial et last_observed sur les objets command_case de la planification initiale et de sa réémission, via allowlist ; pas de valeur, message libre, argument ou chemin. Le correcteur reçoit ce code en plus du diagnostic privé existant. Le diagnostic détaillé du chemin historique de révision n'est pas ajouté ici. Toujours une seule correction par plan et revue indépendante obligatoire ensuite. Les tests hors ligne vérifient les exemples, les refus de types/commandes, la conservation de la preuve et deux refus successifs distincts. Aucune inférence distante nouvelle. La fiche 6 conserve le même modèle, pack, enveloppe et politique de récupération.

## Fiche 6 — correction localisée des objets de contrôle (25 décembre 2026)

[Reçu](https://github.com/ThomasValbret/Omnitest/blob/d4c6c2334abb3caf4060f6a72497d0d8be0053e1/runs/run-20261225T185752-687775f82e575dec/report.json) : candidat af1bcd1, préqualification parse_failed, unknown_field avant et après correction. Deux échanges, 2685/1632 tokens, 1382 micro-USD estimés, 4505 ms, aucune réservation restante ni refus avant émission. Les deux missions principales n'ont pas été exécutées. Le champ exact n'est pas publié. Un seul passage ne démontre pas à lui seul un effet causal du nouveau prompt.

La récupération complète demeure disponible pour les formes non localisables. Lorsque le rejet initial est unknown_field et concerne des objets du catalogue isolables sans réécrire les champs reconnus, la même unique correction est désormais ciblée sur ces objets. L'hôte conserve le plan original (topologie, brief, exclusions, références, autres contrôles) et exige un objet replacements avec exactement les alias concernés. Les valeurs des champs déjà reconnus sont immuables. Les champs absents peuvent être explicitement fournis. Le modèle propose la conversion des champs inconnus ; le moteur ne les supprime jamais automatiquement pour admettre un plan. Le probe de forme n'est pas une admission. Le plan recomposé repasse le codec, la validation de domaine et la revue indépendante du brief. Une réponse de correction refusée ne déclenche aucun troisième appel. Les intentions des champs hors schéma ne sont pas présumées démontrées : les obligations du brief restent l'autorité. Cette voie ne concerne pas les révisions ni les tokens legacy mal formés.

Le guide utilise la liste de champs du codec, sans liste concurrente de noms interdits. Les diagnostics publics ajoutent un libellé de champ uniquement s'il appartient à une liste finie de noms usuels ; tout autre nom devient other. La preuve privée distingue les empreintes de réponse initiale, de remplacement reçu et de plan recomposé. La projection publique ne transmet que statut, nombre d'objets et motif contrôlé de refus. Tests purs et témoin CLI Ollama simulé : correction acceptée puis revue et oracle, champ inconnu persistant, modification d'une attente ou alias incorrect refusés, comptabilité et reprise sans nouvel envoi. Aucun appel Cloud lancé. Même pack et modèle pour la fiche suivante.

## Fiche 7 — progression et limite d'envois

[Rapport](https://github.com/ThomasValbret/Omnitest/blob/8ea37ba29bf13683a00f7c46c8ef30a0829871a5/runs/run-20261225T195526-2041438b0a1481b4/report.json) : candidat 9e3fc36, préqualification livrée et qualifiée (4 envois), multifichier non livré (15 envois, une révision automatique), modification issue indéterminée (5 envois). Aucun rejet de format rapporté. 24/24 envois consommés, 15942 micro-USD estimés, zéro réservation restante. Exécution 42483 ms hors 1276888 ms d'attente de capacité. Le plafond atteint est certain ; l'exception exacte de la troisième mission et le verdict moteur de la deuxième ne sont pas publiés. Il ne faut pas attribuer rétrospectivement ces causes au seul plafond.

La nouvelle projection conserve les verdicts de fin de commande et d'intervention sur une liste fermée, les codes d'exception FactoryError avec phase et stade contrôlés, les compteurs avant/après de la même autorité budgétaire, la complétude des échanges et la progression observée dans le journal durable. Un verdict non reconnu devient other plutôt que d'être indistinguable d'un verdict absent. Aucun nom de fichier, message, prompt, identifiant d'étape ou contenu privé n'est publié. Le statut unknown et la barrière sans replay restent inchangés : une exception budget_exhausted n'atteste pas à elle seule tous les effets du moteur. Le témoin hors ligne fixe un plafond de trois envois et exige l'absence de quatrième requête, la conservation de la preuve typée, de la comptabilité et du blocage à la reprise.

La fiche suivante propose 48 envois au maximum, toujours 3 USD à approuver, même modèle, mêmes missions et oracles. Le doublement du plafond est une nouvelle configuration explicite, pas une prolongation de la fiche 7. Aucun appel de modèle effectué pour ce correctif.
