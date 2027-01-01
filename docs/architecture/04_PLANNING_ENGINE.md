# 04 · Planification adaptative

[Sommaire](README.md) · Choix du mode, sous-plans et compilation du graphe

## Choisir combien planifier

L’entrée de `compilePlan` est un objectif admis, une base, un inventaire de capacités et une politique. Le résultat est soit un graphe exécutable borné, soit des lacunes explicitement liées à des obligations. Un plan écrit par un humain, une recette et une proposition IA passent par le même compilateur. Un plan sans modèle est possible.

| Mode | Décision | Appels de préparation par défaut | Exemple |
|---|---|---|---|
| Direct | Un changement, une interface connue, preuve locale disponible | Aucun planificateur | Produire la représentation hexadécimale d'un flux |
| Structuré | Plusieurs sorties liées, comportement exprimable en un petit graphe | Zéro pour une recette exacte, sinon une proposition | Export de données dans un programme existant |
| Hiérarchique | Plusieurs composants, risque élevé ou intégration incertaine | Une esquisse, puis détail limité aux frontières prêtes | Application GTK4 avec calendrier et persistance |

Les seuils H01 et les exceptions de sûreté décident du mode minimal. Le moteur peut descendre d’un niveau après une clarification si aucune action engagée ne perd ses garanties.

## Compilation du plan

1. Indexer les obligations, dépendances métier et capacités réelles. Toute référence pointe vers une version. Contrôler que chaque obligation obligatoire a un chemin de réalisation et un contrôle final.
2. Choisir les fragments de recette homologués. Résoudre un besoin par un outil déterministe dès que ses préconditions sont complètes. Demander au modèle seulement les choix restant ouverts.
3. Déclarer les ports avant les écrivains. Une entrée désigne le producteur, le nom de sortie, le schéma attendu, sa version et la cardinalité. Interdire une correspondance par titre ou par proximité graphique.
4. Substituer les commandes par identifiants de profil. Le planificateur choisit une intention `build`, une entrée et un profil. L'hôte génère les arguments. Rejeter une entrée compilée contenant des drapeaux arbitraires dès cette étape.
5. Valider identifiants, connectivité depuis l’entrée, absence de cycle, sorties obligatoires et dépendances de données. Le graphe d’une version est acyclique. Une répétition crée une tentative ou une nouvelle version explicite.
6. Calculer les ensembles de lecture et d’écriture, le chemin critique, les coûts minimaux de qualification et les travaux prêts. Une estimation de coût basse ne dispense pas de la réservation réelle.
7. Persister le plan compilé et ses empreintes. Si une proposition est mal formée, renvoyer une seule fois les champs rejetés avec un exemple valide. À nouvel échec, utiliser une recette compatible ou bloquer avec diagnostic. Ne pas redemander le plan complet indéfiniment.

## Sous-planification progressive

Une feuille a un comportement observable, une portée maîtrisée, une sortie nommée et un contrôle discriminant. Une tâche « écrire tous les fichiers » n’est pas une feuille si elle mélange des contrats non résolus. Une tâche par fichier est tout aussi inadéquate lorsqu'un changement atomique traverse trois fichiers.

```text
expand(parent, readyInputs, budget)
  si le contrôle peut être obtenu par une action admissible -> feuille
  si une preuve manque pour décider -> sonde en lecture seule
  si H03 interdit une nouvelle profondeur -> réduire la portée ou suspendre
  proposer les enfants en conservant les ports publics du parent
  vérifier union des obligations, compatibilité et absence de cycle
  rejeter une empreinte déjà rencontrée sans observation nouvelle
  remplacer le parent par le sous-graphe en une transaction
```

Le parent reste une vue de regroupement. Son succès exige le contrôle de composition et les obligations des enfants obligatoires. Les limites des enfants sont des sous-plafonds du même budget. Les travaux éloignés restent des jalons avec entrées et sorties. Détailler au maximum les deux prochains fronts prêts. Le graphe validé contient un nœud d'expansion explicite pour les jalons non résolus.

### Restaurant, première version

```mermaid
flowchart LR
  A["A · règles et ports"] --> B["B · stockage"]
  A --> C["C · occupation"]
  A --> D["D · formulaire sur doubles"]
  B --> E["E · service réel"]
  C --> E
  D --> F["F · interface intégrée"]
  E --> F
  F --> G["G · scénario et redémarrage"]
  G --> H["H · paquet testé"]
```

| Travail | Entrée → sortie | Écriture autorisée | Critère avant passage |
|---|---|---|---|
| A | R1–R4 → types et contrat de transaction | `domain/types.nim` | Les doubles et le contrôle de contrat compilent |
| B | Contrat → stockage | `storage/` | Réouverture et transaction annulée |
| C | Contrat → règle pure | `domain/time.nim` | +89, +90 et table différente |
| D | Contrat → écran | `ui/` | Saisie clavier sans téléphone contre double |
| E | B, C → réservation atomique | `service/` | Deux demandes simultanées, une seule admission |
| F | D, E → programme | Point d'entrée | Le formulaire appelle le vrai service |
| G, H | Programme → preuve et paquet | Sorties hors arbre | Scénario complet sur paquet extrait |

La découverte d’une autre granularité horaire ne doit pas obliger à refaire D si le contrat d’affichage et les lectures restent valides. Une modification de A invalide en revanche tout consommateur affecté. Un plan publié pendant une exécution active change de version. Les effets déjà partis sont rapprochés avant promotion.

**Tests.** Injecter un cycle caché dans un sous-graphe, deux producteurs d’un port unique, une commande compilée mal formée, un parent sans preuve finale et une révision purement cosmétique. Aucun ne peut provoquer une émission supplémentaire. Une translation graphique de D laisse l’empreinte sémantique inchangée.

---

[← Compilation de l’intention](03_INTENT_COMPILER.md) · [Sommaire](README.md) · [Fabrique des harnais →](05_AGENT_FACTORY.md)
