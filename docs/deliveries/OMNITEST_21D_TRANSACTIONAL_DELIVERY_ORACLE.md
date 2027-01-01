# Lot 21d — oracle indépendant dans la transaction de livraison

## Base

Le lot 21b (#125) est fusionné dans main au SHA
`019104bbc15d6875aff574d3bede68c7ca550f24` ; aucun fichier différent
du candidat qualifié. Sa CI post-fusion était en cours au départ du lot.
Le lot 21c (#126), SHA `e82f21fd72046a20bbf230924cd9fe2f51fdbff6`, a passé les
[13/13 jobs de CI 52985070182](https://github.com/ThomasValbret/nimfactory/actions/runs/52985070182),
dont les cinq trajectoires de préflight, 37 tests de recette, 25 méthodes
de campagne et 13 méthodes de récupération. Il est prêt pour fusion.
Ce lot part de ce candidat ; fusionner #126 avant la nouvelle PR si
elle est encore ouverte.

Les dossiers privés des faux positifs C20 restent absents du dépôt
de résultats. Le lot traite la limite vérifiée du lot 21c : un oracle
peut réussir sur copie et refuser le contexte réel de la destination.
Il ne prétend pas résoudre les défauts de code historiques.

## Contrat et point d'effet

Opt-in `scenario.transactional_delivery_oracle: true`, recette
`--transactional-delivery-oracle yes`, exigeant `pre_delivery_oracle`,
strict et livraison indépendante, préqualification compatible.
Absent/faux garde l'identité et le comportement des anciennes fiches.

Le contrôleur passe une admission hôte interne au point unique de
matérialisation. Aucun champ de plan ou d'enveloppe ne peut la créer.
L'oracle gelé est exécuté par le CheckRunner sur la destination réelle
après application du delta et vérification des obligations du plan,
avant staging et commit. Le contrôle préalable sur copie et le contrôle
final sur destination livrée restent obligatoires. Aucun appel de
réparation ni contenu de l'oracle dans les prompts.

Le reçu privé `nimfactory.delivery-commit-oracle/0.1` lie le projet,
la version, le hash candidat, le hash/inventaire destination,
l'empreinte de l'oracle gelé et le CheckResult à son observation.
Vérification des fichiers et de l'état Git avant/après, relecture
des entrées gelées et de l'observation adressée. Le journal d'effet
marque l'exigence d'oracle dès intent, puis enregistre aussi les
refus avant compensation. La preuve du commit et la projection
mission doivent conserver le reçu transactionnel ; la campagne
revalide les octets privés lors de la qualification et du rejeu.

## Compensation et incertitude

La route gardée exige un journal durable et une destination Git
déjà sur la branche de livraison, pour ne pas avoir à annuler une
initialisation ou une commutation de branche. Réutiliser applyDelta :
seuls les postimages gérés et encore attribuables sont restaurés.
Une mutation étrangère n'est pas écrasée ; l'état ne devient
compensated que si le journal, le hash et les modes gérés,
l'inventaire initial des fichiers réguliers (octets/bit exécutable)
et l'état Git initial concordent. Les métadonnées Git internes,
répertoires vides et permissions non observées ne constituent
pas un inventaire exhaustif du système. Ce n'est pas un sandbox.

Un refus compensé est un échec connu sans commit de livraison ;
une compensation non prouvée laisse un hold et un cas unknown,
avec arrêt global et sans rejeu, même si les coûts sont tous réglés.
Ne pas confondre cette incertitude d'effet avec une panne transport
isolable. Les preuves historiques et le candidat sont conservés.
Un succès avant commit ne prouve pas le comportement après commit :
un oracle sensible au commit peut encore refuser le livrable ;
la qualification finale reste alors refusée.

## Qualification prévue

- Contrats : activation et préflight requis, même gate,
  identité historique préservée, booléens stricts.
- CLI réel avec fournisseur HTTP loopback, deux envois par sous-cas :
  réussite triple contrôle, refus destination compensé, refus candidat
  avant transaction, mutation de mode propriétaire, mutation gérée
  non attribuable, succès avant commit mais refus après commit.
  Contrôle de HEAD, inventaire propriétaire et journal persistant ;
  en cas d'incertitude, aucun autre cas exécuté, aucun rejeu.
  Altération de l'observation au rejeu : qualification invalidée.
- Recette : option scellée et projection fermée des motifs/phases ;
  aucune sortie, chemin ou observation brute dans la synthèse.
- Les témoins 21c et toutes les suites historiques sont conservés.

```bash
bash scripts/test_campaigns.sh
python3 -B tests/service/test_omnitest_recipe.py
```

Pas de compilateur Nim local disponible. Qualification complète par
la CI requise. Aucun changement de SDK/pins/oracles/plafonds existants,
aucun appel fournisseur réel, aucune fusion. Pas de garantie causale
sur les trois cas C20, ni de correction automatique après refus.

## Correctif de CI — projection stable du registre budgétaire

[CI 53015131048](https://github.com/ThomasValbret/nimfactory/actions/runs/53015131048)
sur `af57442482362f74937cd823669ba7d0129184b1` : onze jobs indépendants verts, 38 tests
de recette et le nouveau banc transactionnel passent. Le banc campagnes
échoue sur une seule assertion de comparaison du snapshot au rejeu du
sous-cas historique `mapping_fixed` du lot 21b. La différence visible
commence par des identifiants de réservations à des positions différentes ;
le diff Python complet a été tronqué. Toutes les assertions précédentes
de ce sous-cas passent (qualification, livraison, oracle, traces et
compteurs d'envoi). La projection du FileBudgetLedger itérait directement
sur des tables de hachage : leur ordre n'est pas stable à la réouverture.

Corriger la source de l'instabilité, et non supprimer ou normaliser
l'assertion de comparaison : snapshot trie désormais les scopes par
chemin et les réservations par attempt_id, sous le verrou existant.
Aucun champ, règle de comptabilité, plafond, écritures de checkpoint,
ordre du journal ou mécanisme d'idempotence modifié. Nouveau témoin F14
avec réservations réglées, inconnues, réservées et libérées ; compare
tous les champs et la sérialisation après quatre réouvertures et reloads,
et vérifie les octets de state.json/journal.ndjson inchangés. Le témoin
mapping_fixed conserve son égalité intégrale et contrôle également les
octets des deux fichiers au rejeu. Fermeture explicite de la connexion
SQLite du nouveau témoin transactionnel pour retirer les ResourceWarning.
Les six trajectoires 21d et suites historiques restent obligatoires.

La fusion de #126 est confirmée (`d3a952a26e97caa580f519b78ddd1b38480b197e`),
sans fichier différent du candidat qualifié. La nouvelle CI et celle
de main doivent encore être vérifiées. Pas de compilation locale,
d'appel payant ni de fusion de #127.
