# Annexe D2 · Du compilateur installé à la livraison

**main** `10a1b48c9404950ad531e198e226d9785a709b24` · **nimfactory2** `c61d726e381c71d4dfe236f7a147155abde94ab5`.

**OBSERVÉ** · Le serveur sait construire les sept exemples. Les contrôles typés de main savent en exercer quatre après préparation de l'arbre. Le profil Python de NF2 peut livrer un programme qui lance Node et un autre qui dépend d'un module local épinglé. Une lecture limitée aux noms de profils aurait raté le premier cas. Aucune de ces observations ne mesure la probabilité qu'un modèle écrive correctement ces programmes.

## Protocole

Lancer depuis l'audit, sur les deux arbres exportés. Aucun accès à un fournisseur. Le premier script produit [le détail des sondes main et des oracles](../results/architecture_d2.json) et [la matrice plate](../results/architecture_d2.csv). Le second produit [les six rejeux NF2 avec reçus et oracles](../results/architecture_d2_nf2.json).

```bash
python3 campaign/architecture_d2.py --repo /tmp/nfc27/main
python3 campaign/architecture_d2_nf2.py --binary /tmp/nfc27/nimfactory2/build/nf
```

[Les fixtures](../campaign/architecture_d2_fixtures.py) demandent une valeur entière x en argument, une sortie décimale de 3x+4 suivie de LF, code zéro et stderr vide. Deux fichiers ou plus sont nécessaires par projet. Le mutant calcule 2x+4 avec les mêmes fichiers et passe le cas public x=0. L'oracle extérieur lance le programme avec 0, −7, 19 et 87. Les trois derniers cas sont gardés hors des arbres et des demandes. Le banc exige le bon résultat sur les quatre entrées de chaque référence et uniquement sur 0 pour chaque mutant avant d'exercer les candidats. Un défaut de compilation ou de lancement ne compte jamais comme discrimination du mutant. Chaque outil est lancé en espace Bubblewrap privé et hors réseau. NF2 est lancé depuis un espace réseau isolé et utilise lui-même Bubblewrap pour les commandes. Délai extérieur de 40 s par lancement pour les sondes main, 60 s pour la CLI NF2, 8 s par exécution de son oracle.

**OBSERVÉ** · Les sept références réussissent 28 observations sur 28 et les sept mutants 7 sur 28 avec code de sortie zéro. Les trois paires Python rejouées sur NF2 sont requalifiées après ajout d'un changement de répertoire vers celui du fichier d'entrée, nécessaire aux chemins relatifs car NF2 démarre dans un répertoire de données. Le premier montage du banc omettait les alternatives Debian et privait Cargo de son éditeur de liens `cc`. L'ajout de ce répertoire système en lecture seule a rétabli l'outillage. Ce défaut de préparation reste distinct des refus des moteurs.

## Quatre niveaux à distinguer

| Fixture | Construction externe | Admission et contrôle typé de main | NF2 |
|---|---|---|---|
| TS | Deux modules, tsc 6.0.3 strict, CommonJS et Node 24.22.2 | `tsc main.ts` et `node main.ts` refusés. `node out/main.js` admis et exécuté. | Profil typescript inconnu, code 2. Injection du JS transpilé **NON TESTÉE**. |
| C | Deux unités et en-tête, GCC 16.2.0, C11 | gcc et exécutable local refusés | Profil c inconnu, code 2 |
| CPP | Deux unités et en-tête, G++ 16.2.0, C++17 | g++ et exécutable local refusés | Profil cpp inconnu, code 2 |
| Rust | Cargo 1.99.1, verrou hors réseau et bibliothèque locale en version exacte 1.0.0 | rustc, cargo et exécutable local refusés | Profil rust inconnu, code 2 |
| Polyglot | Python 3.14.10 appelle delta.js par Node | Entrée Python admise et exécutée | Profil mixed inconnu. Profil Python accepté, deux exports exécutés. |
| Pinned | Python vérifie le SHA-256 d'un module fourni dans vendor | Entrée Python admise et exécutée | Profil Python accepté, deux exports exécutés |
| Binary | Python lit les coefficients d'une ressource de quatre octets incluant NUL | Entrée Python admise et exécutée, ressource déjà dans l'arbre | Rejeu de la réponse contenant cette ressource bloqué à l'écriture, code 3 |

**VÉRIFIÉ DANS LE CODE** · La [sonde](../campaign/architecture_d2.nim) est compilée hors dépôt, importe les modules de main et n'altère aucun candidat. Première voie, contrat `command_case`, analyse par `contracts/command_cases.nim:139–202`, admission des obligations par `project/objective_admission.nim:67` puis, en cas d'accord, contrôle avec stdout exact par `adapters/checks/check_runner.nim:1404`. Pour les compilateurs non admis, les noms et cibles sont présentés selon la convention symbolique compilateur, entrée, argument de Nim et Go. Le parseur les refuse et l'admission confirme avant exécution. Seconde voie, le banc agit comme hôte de confiance, fournit la commande concrète d'exécution de l'arbre déjà préparé au même `LocalCheckRunner`, cette fois en `ckCommand` générique, code zéro et recherche de sous-chaîne. Cette voie mesure un adaptateur et une permission différente. Elle ne prouve aucune installation automatique, aucun modèle de recette exposé à l'utilisateur ni la compilation par le moteur.

**OBSERVÉ** · Sur x=0 le contrôle typé accepte les 4 références et les 4 mutants admis. En lui fournissant ensuite un cas public supplémentaire x=8, il valide les 4 références et refuse les 4 mutants. Le contrôle générique suit ce même schéma pour les 7 paires. Ces appels séparés ne produisent aucun verdict global de mission. En contre-épreuve d'intégrité indépendante, la dépendance modifiée en version 1.0.1 bloque Cargo, le module modifié bloque Python, et la modification du facteur binaire change la sortie. Les trois protections proviennent du harnais, de l'outillage ou de l'application.

**OBSERVÉ** · Les fichiers `results/nimfactory2/D2_profile_*.json` mesurent uniquement l'admission du profil. Les essais complémentaires injectent par rejeu natif le plan et les fichiers, avec x=0 pour seul contrôle. NF2 déclare `done` les deux références et les deux mutants Polyglot et Pinned. Après export, le banc monte le répertoire livré en lecture seule dans un nouveau confinement et exécute `bin/app`. Les références réussissent 4/4 et chaque mutant 1/4. **Deux faux succès construits** confirment la faiblesse d'un test partagé par plusieurs implémentations incompatibles. Les reçus portent `proof.independent=[]`. La réponse contenant le NUL provoque « Champ hors limites » sur les deux variantes Binary, sans livraison. Aucun taux de fiabilité en production ne se déduit de ces injections.

**VÉRIFIÉ DANS LE CODE** · `nf2/buildtools.nim:7–36,116–136` sélectionne le compilateur ou l'interpréteur de l'entrée et emballe les sources. La présence de Node sur la machine de destination reste requise par l'exemple Polyglot. Le profil Python ne déclare pas cette dépendance indirecte. `nf2/contracts.nim:52–55,182–194` interdit NUL dans le champ texte d'un fichier généré. Cela ne préjuge ni du traitement de stdin binaire ni des ressources importées. **NON TESTÉ** · Résolution de paquets distants, génération autonome sur ces sept fixtures, exécution des exports après suppression de Node et portabilité hors de Linux.

**PROPOSÉ** · Séparer description d'une construction, provenance des dépendances, commande de test et préconditions de la destination. Faire déclarer aussi les interpréteurs secondaires. Exercer les profils par compilation en environnement vide, mutation de dépendance, remplacement du binaire par une ancienne version puis réexécution après installation. Un nouveau compilateur doit être un profil hôte borné, sans introduire de commande libre fournie par le modèle.
