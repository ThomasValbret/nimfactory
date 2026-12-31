# Lot 20c — isolation contrôlée des cibles de campagne

Base : `6208c8d5f620ba99f4bd8c5e7f92196b1151664d`, fusion de #121. Le lot 20b2 a passé la CI de sa PR sur
`d3afe78` (13/13, onze méthodes de récupération). La CI post-fusion était
encore en cours au début de ce lot.

## Décision

La campagne 19 a laissé trois tentatives HTTP 500 incertaines et bloqué
18 cas supplémentaires. Le contrôleur arrêtait toute la série de scénario,
y compris les modèles distincts déjà admis. Cette PR ajoute une politique
optionnelle `budget.isolate_targets: true`, exposée par la recette
`--isolate-targets yes`, uniquement en mode strict avec séries budgétées.
Sans opt-in, le comportement historique et les empreintes des manifestes
restent inchangés.

Le groupe interrompu est le couple (série, empreinte du fournisseur/modèle/
endpoint canoniques). Un nouvel ID, une répétition ou des options différentes
ne rouvrent pas un groupe. Les gates restent propres aux cibles déclarées.
Le budget de série n'est pas subdivisé ou augmenté. Le ledger existant
compte toutes les réservations, y compris inconnues, dans les mêmes plafonds.

## Preuves et frontières

Les conditions antérieures sont conservées : échec fournisseur capturé,
invocation identifiée, coût inconnu correspondant à une seule nouvelle
réservation inconnue, destination intacte, aucun effet de livraison ni
exception non attribuée. Le mode opt-in exige aussi la sélection effective
admise et le fingerprint de la cible. Un broker n'accepte plus que le
scope du projet courant et ses descendants. La quarantaine volatile ne
contient que des lignes exactes inconnues ; une ligne modifiée, manquante
ou étrangère bloque. Il n'y a pas de règlement implicite ni de second
registre. L'état global ne devient jamais qualifié à la suite d'un incident.
Le redémarrage conserve l'arrêt global sans rejouer.

Les reçus distinguent l'arrêt de cible et l'arrêt de série par
`series_stop_scope`. La projection publique conserve les codes contrôlés,
pas les endpoints ni les empreintes privées. Les quotas de série et racine
restent communs. Cette politique ne prétend pas démontrer une indépendance
physique entre deux modèles sur la même infrastructure.

## Qualification prévue

- Contrats : activation scellée, refus sans séries/strict, types invalides,
  identité de transport indépendante des ID et options, distinction des
  modèles et endpoints.
- Broker : scopes de projets exacts, refus sibling/ancêtre, conservation
  des lignes inconnues, nouvelle réservation étrangère bloquante.
- CLI réel avec HTTP loopback : trois cibles déclarées (A1/B1/A2), gates
  séparées, HTTP 500 de A1 puis B1 qualifiée ou à son tour inconnue, A2
  bloquée, autre scénario poursuivi ; plafond de série commun atteint
  par une réservation inconnue ; aucun envoi au rejeu.
- Recette : option scellée, rétrocompatibilité, projection fermée des motifs.
- Le test historique d'arrêt par série et tous les autres bancs restent
  obligatoires.

```bash
bash scripts/test_campaigns.sh
python3 -B tests/service/test_omnitest_recipe.py
```

Qualification par la CI du candidat ; aucun compilateur Nim local revendiqué.
Pas de modification des oracles, SDK, pins ou plafond d'une fiche historique.
Aucun appel fournisseur réel ni nouvelle campagne payante. Une fiche future
devra explicitement activer la politique et être liée au candidat qualifié.
