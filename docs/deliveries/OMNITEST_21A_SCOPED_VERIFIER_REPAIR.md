# Lot 21a — récupération d'une source dans les dépendances du vérificateur

Base `f51155272c5dbf45bb5964c77f54a7a54dc24d2c`, fusion de #123 ; [CI main 52903507613](https://github.com/ThomasValbret/nimfactory/actions/runs/52903507613) réussie. Comparaison avec le candidat C20 : aucun fichier différent. Voir [analyse C20](../qa/OMNITEST_20_ANALYSIS.md) ; deux refus pré-réparation observés, cause exacte non attribuable à partir de la synthèse.

## Périmètre

Conserver l'autorisation hôte `deterministic_repair_once`, le claim durable unique et les gardes de 20b2. Une preuve comportementale revalidée permet désormais de préparer un choix borné dans les dépendances terminées du vérificateur, pour des commandes Python directes ancrées dans des entrées admissibles. Les candidats sont des sources .py existantes, explicitement attendues au contrat, écrites par un codeur admis, avec un propriétaire d'écriture unique dans le plan. Les exclusions de l'objectif et des mandats, les chemins de fixtures et de tests identifiables (dont unittest), liens et fichiers spéciaux sont exclus.

Le cône est une **autorité de proposition**, pas une preuve d'attribution causale. Au plus quatre fichiers, 16 000 octets par source, 32 000 octets de prompt ; refus si le contexte ne tient pas. Une seule cible de la liste peut être patchée, dans une nouvelle copie. Les attentes, le plan, les autres fichiers et les preuves historiques restent inchangés. Les contrôles de toutes les étapes terminées et du vérificateur sont rejoués, les empreintes des arbres et observations restent obligatoires. Le moteur historique de livraison/oracle est inchangé. La route directe historique garde son prompt quand le périmètre est mono-fichier ; les autres langages ne gagnent pas la nouvelle route de cône.

Un reçu préclaim séparé `verifier_repair_admission` distingue les refus de preuve, budget, périmètre, source, contexte, contrôle opérateur et plafond d'actions. Il indique zéro invocation de réparation, pas zéro dépense de toute la commande. Le reçu de réparation conserve l'empreinte du périmètre et le fichier/écrivain sélectionnés en privé. La projection publique ne conserve que les codes fermés, le type de périmètre et le nombre de cibles.

## Qualification prévue

- Nouveau témoin Nim de cône de dépendances : source transitive admise, test et source hors dépendance exclus, exclusion explicite, propriété ambiguë et ancêtre inachevé refusés.
- Témoins CLI sur moteur compilé : correction d'un module importé sans changer l'entrée ni le plan dans les deux modes, preuves fraîches, conservation du candidat historique, hors périmètre refusé, rejeu à zéro envoi. Renforcement des refus de source/observation.
- Témoin Python de projection fermée des reçus d'admission et de cône. Suites existantes intégralement conservées.

```bash
bash scripts/test_campaigns.sh
python3 -B tests/service/test_omnitest_recipe.py
```

Qualification complète à établir par la CI ; compilateur Nim local indisponible. Aucun appel fournisseur réel, aucune modification du SDK/pins/oracles/plafonds. Ce lot ne donne pas une garantie de localisation sémantique du défaut, de reconnaissance de tout test arbitrairement nommé ou de réparation multifichier. Les deux refus C20 et les trois faux positifs nécessitent les dossiers historiques privés. La prochaine fiche live doit être épinglée et approuvée après qualification.
