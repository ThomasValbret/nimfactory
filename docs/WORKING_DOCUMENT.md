# NimFactory 2 · Document de travail

Le moteur s'appuie sur le [dossier d'architecture](architecture/README.md).

- SQLite arbitre les commandes et les budgets. OpenSSL fournit SHA-256 et la bibliothèque standard Nim assure le transport TLS.
- Bubblewrap, coreutils, prlimit et GNU tar isolent les programmes, imposent les délais et fabriquent les paquets. GTK4 et GtkSourceView 5 sont des bibliothèques système pour Studio. Xvfb, xauth et xwininfo permettent le contrôle de démarrage d'une application native.
- Le courtier utilise les sorties structurées de Chat Completions. Le harnais assemble des propositions de fichiers déclarés dans un candidat. Le SDK et nimgraph restent des options à qualifier. Les travaux prêts dont les fichiers sont disjoints peuvent être produits par deux agents. L’intégration est séquentielle. Les projets indépendants peuvent avancer simultanément.
- Les contrôles proposés par le planificateur sont figés avant le codage. Les oracles ajoutés par l'utilisateur demeurent des entrées séparées. Les reçus distinguent les deux provenances.
