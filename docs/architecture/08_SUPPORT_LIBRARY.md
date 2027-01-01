# 08 · Bibliothèque de supports

[Sommaire](README.md) · Patterns, skills, recettes, outils et composants

## Fonction de chaque support

Le catalogue décrit les capacités réutilisables du builder. Un support peut réduire un appel de préparation ou rendre une opération reproductible. Il ne valide pas lui-même le produit auquel il contribue.

| Famille | Entrée → sortie | Exemple | Autorité |
|---|---|---|---|
| Pattern | Problème et compromis → choix d’organisation | Séparer domaine, dépôt et vues | Conseil sourcé |
| Skill | Mandat → procédure courte, exemples et pièges | Lier un signal GTK sans conserver une vue détruite | Instructions uniquement |
| Recette | Paramètres validés → fragments de graphe | Ajouter persistance à une application locale | Compilation obligatoire |
| Template | Paramètres → arbre initial identifié | Projet Nim CLI avec tests et manifeste | Écriture dans un candidat vide autorisé |
| Outil | Arguments typés → observation | `nim.check`, `sqlite.describe`, `git.diff` | Effet borné par adaptateur |
| Oracle | Arbre et environnement → preuves | Fermer le processus et relire la base | Détenteur indépendant en lecture seule |

Les composants de code réutilisables sont des artefacts versionnés attachés aux templates ou recettes, avec licence, propriétaire et périmètre d’édition. Le profil de langage décrit comment découvrir et exécuter ces supports. Un pattern ou un skill ne peut pas exécuter une commande.

## Contrat et résolution

```json
{
  "schema": "nf.support/1",
  "id": "nim.cli.stream",
  "version": "1.0.0",
  "kind": "recipe",
  "requires": ["nim.compiler", "linux.process"],
  "provides": ["cli.binary_io"],
  "parameters": ["entry", "transform"],
  "steps": ["prepare", "implement", "compile", "probe", "package"],
  "checks": ["cli.bytes", "cli.exit", "release.smoke"]
}
```

Ce manifeste d'auteur décrit le contenu. L’index de publication, tenu séparément, attache l’empreinte des fichiers et dépendances, les versions compatibles, l’origine, la licence, les preuves positives et négatives, le profil matériel et la date. Les valeurs `draft, qualified, deprecated, revoked` sont des états du catalogue. Un support révoqué ne peut commencer une nouvelle tentative. Un travail en cours est suspendu si la révocation affecte sa sûreté.

1. Filtrer par capacités, droits, cible, licences et compatibilité avec le projet. Un manifeste ne fournit aucune permission.
2. Résoudre les dépendances sans cycle. Une version par identifiant dans un plan. Rejeter les paramètres absents, collisions de chemins et exigences impossibles.
3. Classer avec H08 de [Heuristiques calculables](14_HEURISTICS.md). À égalité, préférer le support déjà verrouillé dans le projet puis l’identifiant lexical. Écrire un verrou de mission avant expansion.
4. Substituer des valeurs typées dans les emplacements déclarés. Sérialiser les littéraux avec le générateur du langage. Conserver les parties rédigées par le propriétaire. Toute collision irrésolue produit un diff pour arbitrage.
5. Compiler avec les mêmes contrôles de ports, obligations et droits qu’un plan libre. Un échec de qualification invalide le support dans la portée concernée et conserve le diagnostic.

## Recette guidée de gestion locale

| Fragment | Précondition | Production déterministe | Décision restant à prendre |
|---|---|---|---|
| `desktop.shell` | GTK qualifié | Fenêtre, actions ouvrir et quitter, ressources | Terminologie et hiérarchie des écrans |
| `sqlite.repository` | Entités typées | Connexion, transaction, migrations versionnées et base temporaire | Contraintes métier et politique de conservation |
| `form.edit` | Types de champs | Saisie, erreurs accessibles, ordre de navigation | Validations dépendant du contexte |
| `list.filter` | Source de données et vue | Filtre, état vide, sélection | Colonnes utiles et tri initial |
| `linux.release` | Programme qualifié | Paquet, empreintes et guide de lancement | Configuration explicite de la cible |

Pour les réservations, aucun template ne peut déduire le temps d’occupation d’une table. Cette règle arrive de R2 et de ses exemples. Une recette joue les mêmes étapes techniques sur un carnet de prêts sans connaître son vocabulaire.

## Cycle d’amélioration

Capturer les actions répétées ayant réussi sur plusieurs projets. Produire une proposition de généralisation hors production, retirer secrets et détails du domaine, reconstruire les préconditions, documenter les contre-indications. Exiger une revue indépendante, deux exemples positifs de domaines distincts et un contre-exemple qui doit être refusé avant promotion. Comparer couverture, délai et coût avec le chemin sans support sur un jeu tenu à l’écart.

**Tests contractuels.** Un skill déclarant une commande non admise reste inutilisable. Un template aux mêmes paramètres et au même verrou produit le même manifeste. Une recette changeant de version pendant une mission ne modifie pas le verrou courant. Un oracle modifié par le candidat reste inadmissible. Référence historique : [skills de Factory](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/contracts/agent_skills.nim).

---

[← Contexte et mémoire](07_CONTEXT_AND_MEMORY.md) · [Sommaire](README.md) · [Production d’applications Nim →](09_NIM_GENERATION.md)
