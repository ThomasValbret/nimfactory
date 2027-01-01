# 10 · Extension multilangage

[Sommaire](README.md) · Profils de piles et capacités déterministes

## Une pile est un ensemble de capacités

Le produit privilégie Nim pour les créations sans contrainte. Une demande explicite ou la pile d’un dépôt importé prime. L'utilisateur doit pouvoir ajouter une fonction à un projet Go sans le convertir en Nim. Le moteur générique ne connaît ni noms de fichiers métier ni drapeaux propres aux compilateurs.

Un profil expose `detect, resolve, prepare, check, build, test, run, diagnose, package`. Chaque opération déclare son niveau de support indépendant. `unsupported`, `unavailable`, `ready` et `qualified` ne sont pas interchangeables. Une pile pouvant être lue et modifiée peut rester non livrable si le test final manque.

### Résolution déterministe

1. Délimiter les racines selon les manifestes, les espaces de travail et les fichiers verrouillés. Ignorer sorties de compilation, dépendances vendues et code généré pour l'identification initiale.
2. Accorder 5 points au manifeste racine compatible, 3 au verrou associé, 2 aux entrées appelées par les tests ou le script documenté et 1 à un groupe de sources cohérent. Un signal ne compte qu’une fois. Un manifeste invalide provoque un diagnostic.
3. Sélectionner la pile demandée si elle est possible. Sinon choisir la première avec score ≥ 5 et avance ≥ 2. Pour un fichier isolé, un exécutable et une entrée non ambigus permettent un profil monofichier. Les projets multiples deviennent des racines distinctes reliées par des ports.
4. Si deux piles produisent le même livrable avec des contraintes incompatibles, demander laquelle préserver. Ne jamais lancer un installateur arbitraire pour lever le doute.
5. Construire les arguments, l'environnement, les sorties et les conditions d'échec à partir du verrou. Fixer la locale, l’heure simulée si nécessaire, les chemins temporaires et le réseau. Réserver les effets externes séparément.

## Matrice cible

Ces commandes sont des formes de référence à qualifier dans une image propre. Les chemins variables sont des arguments distincts et contrôlés. Les commandes de test d’un dépôt existant gardent leur portée et leur version.

| Profil | Détection | Compilation ou contrôle | Preuve minimale | Diagnostic prioritaire |
|---|---|---|---|---|
| Nim | `.nimble`, entrée Nim | `nim check` puis `nim c` | Exécutable essayé après extraction | Import, type, compilation C, liaison |
| Python | `pyproject.toml`, paquet ou script | Interpréteur isolé, `compileall` sur copie | Exécution et tests dans un environnement verrouillé | Import, syntaxe, conflit de version |
| JS / TS | `package.json`, verrou, `tsconfig.json` | `node --check` pour JS, compilateur TS local et commande déclarée | Tests et démarrage sur dépendances verrouillées | Modules, types, script absent |
| Go | `go.mod` ou fichier simple | `go build` et `go test ./...`, cache privé | Binaire et code de sortie vérifiés | Module absent, import, erreur de type |
| Rust | `Cargo.toml` et verrou | `cargo build --locked --offline` puis tests | Binaire exercé, scripts de compilation confinés | Propriété, dépendance ou liaison |
| Java | Maven ou Gradle et descripteur | Outil fixé en mode hors ligne | Archive démarrée avec JVM cible | Java incompatible ou plugin absent |
| C# | Solution ou projet SDK | `dotnet build --no-restore` sur restauration contrôlée | Tests puis sortie publiée exercée | SDK, runtime, paquet absent |
| PHP | `composer.json` ou entrée explicite | `php -l` et suite locale | Requête ou commande réelle | Extension ou chargement absent |
| C / C++ | Configuration CMake ou manifeste | Générateur et compilateur fixés, construction séparée | Tests et lancement sur ABI cible | En-têtes, symbole, liaison |
| SQL | Migrations reliées à une pile | Appliquer sur base jetable, contrôler schéma et version | Invariants, rollback et réouverture | Migration partielle, perte de données |

### Le défaut historique à éliminer

Les quatre essais Nim et Go du banc se sont arrêtés avant le code. Dans le nouveau contrat, le modèle remet `profileId, entry, caseRef`. Le profil produit la commande compilée. Une entrée absolue, une option injectée dans le nom ou une sortie hors du répertoire réservé est refusée avant le travail. Un diagnostic de syntaxe du plan est distinct d’un échec de compilation.

**Qualification d’un nouveau profil.** Fournir manifeste, versions, contrôles, test valide, programme défectueux, dépendance absente, commande interdite, dépassement de délai, projet importé et paquet réessayé. Marquer chaque capacité indépendamment. Commencer par Nim et les profils du banc. Étendre par F12 sans modifier le domaine. Les entrées historiques restent disponibles dans [le corpus d’essais](reference/cas.csv).

---

[← Production d’applications Nim](09_NIM_GENERATION.md) · [Sommaire](README.md) · [Preuves et contrôles →](11_QUALITY_ENGINE.md)
