# 09 · Production d’applications Nim

[Sommaire](README.md) · Profils, compilation reproductible et génération

## Profil Linux de référence

Nim 2.4 ou ultérieur, cible Linux amd64, backend C et ORC. Figer pour chaque construction la version exacte du compilateur Nim, de Nimble, du compilateur C, de l’éditeur de liens, de la libc, des bibliothèques et de l’environnement. Le serveur observé possède Nim 2.4.2. Un binaire produit sur ce serveur n’est pas présumé compatible avec toutes les distributions Linux.

La première cible distribuable proposée est **Debian 13 amd64** dans une image de construction et une image d'essai distinctes, identifiées par empreinte. Qualifier cette cible avant d'en annoncer la prise en charge. La machine de développement actuelle sert à vérifier les exemples. Toute autre cible exige sa propre matrice de compatibilité.

### Arbres produits

```text
projet/
  projet.nimble
  src/main.nim
  src/domain/       règles et types, sans GTK ni SQL
  src/service/      cas d’usage et ports
  src/storage/      dépôt SQLite et migrations
  src/ui/           fenêtres et présentateurs
  tests/            tests appartenant au projet
  assets/           ressources en lecture seule
  README.md
```

Le générateur omet les répertoires inutiles. Une CLI sans état tient dans un point d’entrée et des tests. Les contrôles privés, caches, clés, journaux de construction et bases utilisateur restent hors de l'arbre. Pour un dépôt importé, conserver son organisation et mesurer les écarts avant de proposer un déplacement.

## Pipeline de génération reproductible

| Opération | Responsabilité de l'hôte | Sortie |
|---|---|---|
| Découvrir | Identifier manifeste, racine, modules, points d’entrée et configurations | Profil et liste des inconnues |
| Préparer | Résoudre dépendances approuvées par révision, en lecture seule | Verrou et chemins autorisés |
| Construire | Instancier structure et contrats, puis demander le code spécifique | Candidat avec préimages |
| Analyser | Exécuter `nim check` dans l’espace isolé, normaliser les diagnostics | Chemin relatif, ligne, colonne, cause et chaîne d’import |
| Compiler | Exécuter `nim c` séparément, contrôler l’artefact produit | Binaire identifié et journal |
| Éprouver | Exécuter les tests du projet, puis l’oracle indépendant | Preuves attribuées |
| Conditionner | Recompiler la cible de livraison, extraire le paquet et réexécuter les contrôles | Reçu du paquet réel |

### Exemple de résolution par l’hôte

L’agent fournit une référence de profil et une entrée relative. Le profil de CLI neuve sans dépendance produit les tableaux d’arguments suivants. Les chemins `/src` et `/out` sont privés à chaque tentative. Ne pas passer par une chaîne shell assemblée à partir du prompt.

```json
[
  ["nim","check","--skipUserCfg:on","--skipParentCfg:on","--skipProjCfg:on","--path:/src/src","/src/src/main.nim"],
  ["nim","c","-d:release","--mm:orc","--skipUserCfg:on","--skipParentCfg:on","--skipProjCfg:on","--path:/src/src","--nimcache:/out/cache","-o:/out/app","/src/src/main.nim"]
]
```

Le fichier de configuration d’installation est fixé par l’image. Pour un projet existant, inventorier les configurations nécessaires et calculer un profil qui les conserve en confinement. Un script Nimble, une macro ou une évaluation statique peut produire des effets pendant l’analyse. Les opérations de lecture exécutant un compilateur ou un serveur de langage utilisent donc le même isolement. Aucun téléchargement implicite de dépendances pendant la compilation.

### Outils spécialisés prioritaires

| Outil | Contrat minimal | Échec exploitable |
|---|---|---|
| `nim.entrypoints` | Arbre → candidats justifiés par manifeste, imports et usage | Plusieurs exécutables, choisir selon la mission |
| `nim.symbol` | Version, fichier et position → définition et références | Index périmé, reconstruire ou lire une plage |
| `nim.signature` | Contrat de type → déclarations et tests de compilation | Type inconnu, dépendance circulaire |
| `nim.editImport` | Import attendu et préimage → changement syntaxique local | Branche conditionnelle ambiguë, refuser la transformation |
| `nim.check` et `nim.build` | Profil, entrée et verrou → diagnostics ou artefact | Séparer syntaxe, types, génération C, liaison et environnement |
| `nim.runCase` | Artefact et entrée bornée → octets, code et durée | Délai, signal, sortie tronquée, état non conforme |

L’outil qui ajoute un import s’appuie sur une transformation syntaxique qualifiée. Une simple substitution textuelle dans un commentaire ne satisfait jamais le contrat. Lorsqu’une transformation n’est pas qualifiée, le développeur IA propose un patch privé soumis aux mêmes preuves.

### Application GTK4 et SQLite

Centraliser la liaison C dans un module Nim restreint. Exposer des valeurs métier au présentateur. La fenêtre appelle le service, le service utilise un port transactionnel. Interdire les callbacks GTK depuis un thread de compilation. Garder les références Nim nécessaires aux callbacks vivantes jusqu’à la déconnexion des signaux. Tester fermeture et réouverture répétées et annulation pendant une requête.

Pour R2, lire les occupations puis vérifier et écrire dans la même transaction d’écriture. Un second processus qui reprend après attente doit relire la situation. Un contrôle préalable dans la seule interface est insuffisant. Les données utilisateur résident dans le répertoire de données du poste. Les migrations travaillent sur une copie de vérification avant toute évolution de format.

**Référence de démarrage.** [Vecteur CLI](annexes/cli-cases.json), [contrats Nim illustratifs](annexes/contracts.nim), [guide du compilateur](https://nim-lang.org/docs/nimc.html), [intégration de nimsuggest](https://nim-lang.org/docs/nimsuggest.html).

---

[← Bibliothèque de supports](08_SUPPORT_LIBRARY.md) · [Sommaire](README.md) · [Extension multilangage →](10_LANGUAGE_PACKS.md)
