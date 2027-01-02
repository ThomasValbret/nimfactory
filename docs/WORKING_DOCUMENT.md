# NimFactory 2 · Document de travail

Le moteur s'appuie sur le [dossier d'architecture](architecture/README.md).

- SQLite arbitre les commandes et les budgets. OpenSSL fournit SHA-256 et la bibliothèque standard Nim assure le transport TLS.
- Bubblewrap isole les programmes, le superviseur Nim applique les limites et les délais, GNU tar fabrique les paquets. GTK4 et GtkSourceView 5 sont des bibliothèques système pour Studio. Xvfb, xauth et xwininfo permettent le contrôle de démarrage d'une application native.
- Le courtier utilise les sorties structurées de Chat Completions. Le harnais assemble des propositions de fichiers déclarés dans un candidat. Le SDK et nimgraph restent des options à qualifier. Les travaux prêts dont les fichiers sont disjoints peuvent être produits par deux agents. L’intégration est séquentielle. Les projets indépendants peuvent avancer simultanément.
- Les contrôles proposés par le planificateur sont figés avant le codage. Les oracles ajoutés par l'utilisateur demeurent des entrées séparées. Les reçus distinguent les deux provenances.

## C01 · Isolation dans Studio

Le brouillon appartient au registre de l'espace de travail, à un projet et à une mission ou à la création initiale. La sélection conserve aussi les changements non enregistrés. La validation de la demande vérifie l'identité et la révision du brouillon avant sa lecture. Les anciens dossiers restent consultables manuellement. [Décision, compatibilité et qualification](deliveries/CONVERGENCE_C01_PROJECT_ISOLATION.md).

Le parcours d'interaction hors ligne ajoute uniquement des prérequis de test. AT-SPI et ses liaisons Python GI lisent les widgets réels, python-xlib injecte les clics et le clavier, D-Bus et Xvfb isolent le bureau. Le test d'admission utilise inotify via la bibliothèque standard Python pour détecter les lectures de fichiers refusés. Aucun changement de dépendance du produit. Le job c01-gtk exige ces outils et Bubblewrap. Il échoue si le bureau ou le confinement sont indisponibles.

## C02 · Terminaison des processus

Le superviseur utilise l'horloge monotone, `waitpid` et le statut JSON séparé de Bubblewrap pour distinguer une sortie volontaire 124 d'une expiration. Les limites passent par `setrlimit`. Les appels Linux `prctl`, `close_range` avec `CLOSE_RANGE_CLOEXEC` et la lecture de `/proc/thread-self/children` servent à isoler les descripteurs et collecter les descendants. Ces prérequis évitent d'attribuer le code d'un lanceur au programme. Le banc garde GNU timeout comme garde extérieure. La clôture exige les observations v1 sur le candidat et le paquet. Les anciens reçus restent historiques. [Qualification, limites et reproduction](deliveries/CONVERGENCE_C02_PROCESS_OUTCOMES.md).
