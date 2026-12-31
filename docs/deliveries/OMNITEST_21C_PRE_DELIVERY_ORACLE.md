# Lot 21c — oracle indépendant avant matérialisation

## Base

Le lot 21b (#125) est qualifié hors ligne sur `916ef3fe8cae8a3097b562d158388e36ff8726c6` :
[CI 52957498130](https://github.com/ThomasValbret/nimfactory/actions/runs/52957498130),
13/13 jobs verts ; les onze sous-cas de récupération du brief, les 24
méthodes du banc campagnes, les 13 méthodes du banc de récupération
et les suites historiques passent. #125 est prête pour fusion.
La fusion de #124 et sa CI post-fusion sont confirmées. La PR suivante
est construite sur le candidat qualifié de #125 ; fusionner #125 en
premier si elle est encore ouverte.

## Observation reproductible

C20 : trois livraisons moteur refusées ensuite par l'oracle indépendant
(jobs 2,28,70). Leurs dossiers privés sont toujours absents des preuves
publiques. Il n'est pas possible d'attribuer leur défaut fonctionnel.
Le contrôleur exécute actuellement l'oracle externe après l'exécution
de la commande de livraison. On peut reproduire cette limite sans
rejouer une mission live : un plan ne contrôle que la première sortie
d'une CLI variable, un programme constant satisfait ce plan mais
échoue sur la seconde entrée de l'oracle.

## Correction

Opt-in `scenario.pre_delivery_oracle: true`, strict, avec livraison
indépendante et préqualification compatible. Recette
`--pre-delivery-oracle yes`, scellée dans les options, manifeste et
jobs. Absent/faux ne change ni les empreintes des plans historiques
ni leur comportement.

Réutiliser le point unique de matérialisation du moteur, avec une
admission hôte interne (non exposée dans l'enveloppe publique, les
plans ou les prompts). Avant effet Git, le contrôleur exécute le même
oracle gelé avec CheckRunner sur une copie privée du candidat accepté,
atteste le projet, plan, hash et inventaire source, lie le contrôle et
l'empreinte de l'oracle gelé à la preuve d'exécution et son observation.
La relecture vérifie aussi le contenu adressé de l'observation et
ses champs d'exécution, sans recréer de répertoire de preuves manquant. Vérifie les entrées gelées, le candidat,
la copie et la destination initiale avant/après. Une mutation, une
preuve absente, une exception ou un refus empêche la matérialisation.
Pas de correction payante ni de révélation de l'oracle au modèle.

Le moteur contrôle le reçu lié à l'arbre et la version courants et
retourne delivery_pending sur refus. Les vérifications natives
habituelles et l'oracle sur destination réelle restent obligatoires.
Les preuves de préflight et de destination sont privées ; les
observations partagent l'inventaire oracle-observations déjà vérifié
au rejeu et exportable par le lot 20a. La synthèse publique conserve
uniquement codes fermés de statut, raison, résultat, et distingue
pre_delivery_oracle_failed / pre_delivery_oracle_integrity.
L'admission n'est pas une nouvelle autorité de planification.

## Qualification prévue

- Contrats : activation booléenne, identité historique inchangée,
  refus sans livraison indépendante, préqualification compatible.
- CLI réel/HTTP simulé : témoin historique du programme constant livré
  puis refusé, même défaut contenu avant livraison, candidat variable
  correct contrôlé sur copie puis destination, oracle mutateur refusé,
  observation altérée invalidant le cas au rejeu, succès du préflight
  mais refus spécifique à la destination (contrôle final obligatoire).
  Exactement deux
  appels simulés (plan, code), aucun appel de réparation ; preuve
  propriétaire et Git conservés sur les refus.
- Recette : option scellée, projection fermée, absence de fuite
  des contenus de l'oracle dans les prompts et rapports publics.
- Suites historiques inchangées.

```bash
bash scripts/test_campaigns.sh
python3 -B tests/service/test_omnitest_recipe.py
```

## Limites

Ce lot contient un défaut détecté sur la copie ; il ne corrige pas
le candidat et ne démontre pas la cause des trois cas historiques.
Il ne s'agit pas d'un sandbox contre un programme ou oracle
malveillant ; l'inventaire porte sur les fichiers réguliers de travail
hors métadonnées Git. Un échec spécifique à la destination peut
encore être détecté après matérialisation. La qualification exige
toujours le second contrôle. Aucune reprise d'une issue fournisseur
inconnue, aucun oracle, SDK ou plafond historique modifié. Pas de
compilateur Nim local revendiqué ; CI nécessaire. Aucun appel payant,
aucune fusion.
