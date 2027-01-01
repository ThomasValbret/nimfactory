# 16 · Studio natif en Nim

[Sommaire](README.md) · Éditeur, IA contextuelle et reconnexion

## Interface de bureau Linux

Studio est une application Nim native. Le serveur héberge le projet et les processus. Le poste conserve les préférences d'affichage, les brouillons locaux autorisés, le dernier curseur reçu et les paquets explicitement exportés. Rien n’impose un navigateur pour développer ou piloter le builder.

```text
┌ Projet · branche · état du serveur · version · budget ─────────┐
│ Projets    │ Code / Diff / Graphe / Aperçu │ Conversation    │
│ Fichiers   │                               │ Intentions      │
│ Symboles   │ Surface centrale active       │ Hypothèses      │
│ Agents     │                               │ Décisions       │
│ Versions   │                               │ Actions permises│
├────────────┴───────────────────────────────┴─────────────────┤
│ Diagnostics · Tests · Sorties · Preuves · Activité · Coûts    │
└──────────────────────────────────────────────────────────────┘
```

Deux dispositions utilisent les mêmes commandes. La disposition guidée présente conversation, aperçu et décisions en attente. La disposition avancée expose l’arbre de fichiers, les vues techniques et les actions de workflow. Changer de disposition conserve le projet, les sélections et la mission.

### Composants et propriétaires

| Responsabilité | Proposition | Condition d’acceptation |
|---|---|---|
| Fenêtre, actions et raccourcis | GTK4 par interface C limitée écrite en Nim | Navigation clavier complète et fermeture fiable |
| Édition | GtkSourceView 5, un tampon par document et révision | Annuler, rétablir, recherche, marqueurs et sauvegarde conditionnelle |
| Langage Nim | `nimlangserver` dans l’espace serveur du projet | Définition et complétion reliées à la version visible |
| Repli Nim | `nimsuggest` isolé si profil qualifié | Statut visible et aucune écriture dans le projet |
| Workflow | Surface de dessin GTK et vue arborescente équivalente | Tous les gestes accessibles sans souris |
| Aperçu | Session distante de [Exécution et livraison](13_RUNTIME_AND_DELIVERY.md) et contrôles natifs | Lien entre capture, cible et version |
| Échanges | Processus de transport séparé, messages bornés | Déconnexion sans perte de brouillon ni nouvel effet |

### Choix des liaisons

Comparer une façade FFI Nim restreinte et un binding existant sur trois opérations identiques : ouvrir un tampon, appliquer un diagnostic UTF-8 et fermer la fenêtre pendant une notification. Retenir par défaut la façade restreinte pour maîtriser les objets étrangers et réduire la surface de dépendance. Préférer un binding existant si les versions, licences, callbacks et modèles de propriété sont qualifiés avec une charge de maintenance plus faible.

Le fil GTK possède tous les widgets. Un callback ne bloque pas en attente réseau. Un résultat externe revient par la boucle principale avec une référence identifiant le projet, le tampon et la révision. Une fermeture déconnecte les signaux, invalide les identifiants en vol et libère les références au bon propriétaire. Respecter les règles de [concurrence GTK](https://docs.gtk.org/gtk4/section-threading.html).

### Sauvegarde concurrente

1. Ouvrir un fichier avec `path, revision, contentHash`. Conserver la base de comparaison tant qu’un brouillon existe. Un changement de projet masque le tampon sans l'associer au suivant.
2. Chaque frappe incrémente une révision locale. Envoyer les modifications autorisées au serveur de langage dans une vue privée. Une réponse plus ancienne ne modifie pas les diagnostics actuels.
3. Sauvegarder par `file.save` avec empreinte de base et identifiant de commande. Si un agent a modifié la même région, montrer base, brouillon et serveur. Appliquer automatiquement seulement les changements disjoints et revérifiés.
4. Un enregistrement accepté crée une nouvelle pointe. Les résultats des agents sur une lecture incompatible restent privés. Une fermeture hors ligne conserve le brouillon pour la prochaine comparaison.

Pour LSP, négocier l'encodage des positions et maintenir la conversion entre indices de lignes, unités UTF-16 éventuelles et octets UTF-8. Tester emoji, accents combinés, CRLF et ligne finale vide. Un fichier binaire bascule en inspection sans normalisation silencieuse.

### Actions de l’IA

« Expliquer » transmet les extraits choisis et retourne une explication sans droit d’écriture. « Proposer » crée une modification privée et un diff. « Appliquer » vérifie de nouveau la préimage et publie le changement dans le projet. « Construire » ouvre une mission complète avec critères et preuves. Toute action visible est associée à sa consommation réelle.

Prévoir une [définition de langage GtkSourceView](https://gnome.pages.gitlab.gnome.org/gtksourceview/gtksourceview5/lang-tutorial.html) pour Nim après détection des langages fournis. Tester chaînes multilignes, commentaires imbriqués, pragmas et identifiants entre accents graves. Une coloration absente ne doit pas empêcher l’édition.

**Références.** [GtkSourceView](https://gnome.pages.gitlab.gnome.org/gtksourceview/gtksourceview5/class.View.html), [serveur de langage Nim](https://github.com/nim-lang/langserver), [LSP](https://microsoft.github.io/language-server-protocol/overviews/lsp/overview/). Le serveur inspecté expose GTK4 et GtkSourceView 5 à l'exécution. La présence des en-têtes et du serveur LSP reste à assurer dans l’image de développement du poste.

---

[← Coût par application réussie](15_ECONOMICS.md) · [Sommaire](README.md) · [Gestionnaire graphique →](17_WORKFLOW_EDITOR.md)
