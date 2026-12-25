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

La fiche 1 du 25 décembre a préparé un plan, mais le runner s'est arrêté
avec le code 2 et le diagnostic générique configuration, en 203 ms.
[Rapport original](https://github.com/ThomasValbret/Omnitest/blob/16e2bc5a5b0d6580644fd187541f1b795171c5fc/runs/run-20261225T161014-1c10f64a375738fb/report.json).
Ce rapport ne démontre ni une erreur de clé ni une erreur de modèle.
Les exceptions de prévol sont désormais distinguées : arguments, intégrité
et approbation, checkout, journal natif, capacité, disponibilité, credentials
et bail de ressource. Les diagnostics V2 emploient l'allowlist d'Omnitest.
Au niveau de preuve 2, nimfactory-preflight.json indique le point de refus
et l'absence de dispatch du run natif. Aucun texte d'exception ni clé.
Le kit v1 regroupe section absente et clé manquante : le checkpoint
credential_section_or_key_missing conserve cette incertitude.
Les refus de permissions conservent le contrôle strict (fichier régulier,
propriétaire courant, sans droits groupe/autres) ; aucune dérogation root.
Une exception après dispatch reste d'issue inconnue, sans reprise automatique.
Le test de prévol injecte les refus et exige l'absence d'appel au run natif.
