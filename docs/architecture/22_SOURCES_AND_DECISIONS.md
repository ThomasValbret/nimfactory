# 22 · Sources et arbitrages

[Sommaire](README.md) · Références commentées et décisions à réexaminer

## Registre de décisions

| ID | Décision proposée | Raison | Ce qui ferait réviser le choix |
|---|---|---|---|
| D01 | Nim sur serveur Linux et projets conservés sur ce serveur | Orientation du propriétaire, continuité hors connexion du client | Changement explicite du périmètre de déploiement |
| D02 | Monolithe de contrôle modulaire et processus isolés | État transactionnel local et contrôle de l’annulation | Plusieurs machines nécessaires après mesures de saturation |
| D03 | Plan hiérarchique conditionnel | Les tâches simples supportent mal un coût de coordination fixe | Une politique plus simple égale qualité, délai et coût sur la famille ciblée |
| D04 | Contrôle indépendant de la vérité des attentes | Deux corrections historiques ont dégradé un comportement attendu | Invariant à conserver, mécanisme révisable |
| D05 | SQLite local pour le contrôle | Admission et budget dans une transaction courte | Débit d'écriture ou besoin de plusieurs hôtes démontré |
| D06 | GTK4 et GtkSourceView 5 depuis Nim | Expérience de bureau native, édition spécialisée et clavier | Échec de qualification de la liaison Nim ou de distribution sur la cible |
| D07 | SDK derrière les ports Factory | Réutilisation de la boucle d’outils et des profils | Impossibilité de borner les capacités ou d’attribuer chaque émission |
| D08 | nimgraph pour la structure, un seul ordonnanceur Factory | Validation de topologie et gestion unifiée des effets | Écart sur l’identité des ports ou incompatibilité de reprise |
| D09 | Export de projet et paquet exécutable local | Produit utilisable sans abonnement au serveur | Mandat futur de publication ou d'hébergement |
| D10 | Coût complet par demande aboutie | Intègre les échecs et les reprises | Segmentation supplémentaire si créations et maintenance divergent |
| D11 | Debian 13 amd64 comme première cible de conditionnement à qualifier | Réduire la matrice Linux à une cible testable | Contraintes de la flotte réelle ou échec de compatibilité |
| D12 | SSH et aperçu par canal dédié | Limiter la surface de transport initiale | Besoin de partage inter-organisations ou latence interactive mesurée |

Les choix D01 et D09 reprennent les décisions du propriétaire. La préférence pour Nim natif est imposée, le choix précis de GTK4, du profil Debian, de SQLite et du protocole d'aperçu reste une proposition d’ingénierie. Aucun de ces choix ne vaut ajout de dépendance au dépôt.

## Pièces internes et périmètre de preuve

| Source | Apport | Limite |
|---|---|---|
| [Document de travail v0.2](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/docs/WORKING_DOCUMENT.md) | Principes P1 à P8, campagnes et deux surfaces | Le nouveau client est natif et la branche repart à vide |
| [Audit de l'existant](../qa/AUDIT_ARCHITECTURE_NIMFACTORY_2027-01-01.md) | Parcours, défauts observés et hypothèses de refonte | Les essais du navigateur concernent l'ancien Studio |
| [Banc, mesures par cas](reference/cas.csv) et [reçus structurés](reference/resultats.json) | Dénominateurs, délais, tokens et empreintes | Deux passages et un modèle, aucun comparatif commercial |
| [Contre-épreuve du graphe](reference/contre-epreuve-graphe.json) et [des intervalles](reference/contre-epreuve.json) | Séparer erreur de code et erreur du contrôle | Diagnostics sur deux scénarios identifiés |
| [Contrat command_case](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/contracts/command_cases.nim) | Séparation source, arguments et compilation | Les nouveaux profils demandent leur propre qualification |
| [Intégration des agents](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/docs/M12_P2_AGENT_INTEGRATION_PLAN.md) | Rôles du moteur et de l’agent | Contrats à adapter à la nouvelle branche |
| [Adaptateur nimgraph](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/adapters/nimgraph/typed_recipe_graph.nim) | Traduction des recettes typées | Vérifier les cardinalités et les décisions terminales |
| [Livraison historique](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/src/nimfactory/project/local_delivery.nim) | Préimages, conflits et rapprochement | Le paquet Linux demande une preuve supplémentaire |

### Révisions de dépendances

Le [pin Factory](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/SOURCE_REVISION) utilise le SDK `7c8ce9233034fec7aa9743d30cd2a341a764c23a`. La révision de [NimAgentLibrary examinée sur main](https://github.com/ThomasValbret/NimAgentLibrary/commit/7d8af1aa3ead10208aec5b5240f386e64a3aacd9) est `7d8af1aa3ead10208aec5b5240f386e64a3aacd9`. Les deux déclarent 0.5.1. Pour F3 comparer la même suite de profils sur ces deux révisions avec installation locale par chemin. Conserver l’ancienne comme témoin. Une migration exige refus d’outil, annulation, comptage, reprise et preuve finale verts. Le protocole public du SDK, notamment son type Message, ne doit pas être dupliqué.

La pointe de [nimgraph](https://github.com/ThomasValbret/nimgraph/commit/ea802b771f04369fd9227ddc15984e25f15f5a81) correspond au pin `ea802b771f04369fd9227ddc15984e25f15f5a81`. Étudier [validateGraph](https://github.com/ThomasValbret/nimgraph/blob/ea802b771f04369fd9227ddc15984e25f15f5a81/src/core/validate.nim) sur les graphes enregistrés. Traduire les diagnostics en erreurs du domaine et comparer au compilateur de référence avant de l'activer. Ne pas exécuter un second runtime de projet.

La [recette SDK de mission de code](https://github.com/ThomasValbret/NimAgentLibrary/blob/7d8af1aa3ead10208aec5b5240f386e64a3aacd9/docs/coder_mission_recipe.fr.md) inspire le mandat de fichiers et le contrôle après la dernière édition. Une publication locale du SDK ne remplace pas la qualification du paquet Factory.

## Sources externes commentées

Les liens ont été sélectionnés pour leur lien avec une décision précise. Les références aux produits et à leurs fonctionnalités sont datées de la consultation, le 1er janvier 2027. Les seuils de décision de ce dossier sont des propositions internes.

| Référence | Utilisation dans la conception |
|---|---|
| [Replit Agent](https://docs.replit.com/features/agent/overview) et [App Testing](https://docs.replit.com/features/agent/app-testing) | Étudier le passage conversation, essai et retour utilisateur. Les scénarios Linux et le choix d'un éditeur natif sont propres à NimFactory. |
| [Replit AI Billing](https://docs.replit.com/billing/ai-billing) | Distinguer unité commerciale et coût de revient. Comparer à périmètre constant. |
| [SWE-agent, Yang et coll.](https://arxiv.org/abs/2405.15793) | Traiter la forme des outils d'édition et du retour de diagnostic comme variable expérimentale. |
| [SWE-bench, Jimenez et coll.](https://arxiv.org/abs/2310.06770) | Motiver les exercices sur dépôts préexistants et la séparation entre demande et vérification. La qualification d’applications natives exige un corpus complémentaire. |
| [Bazel Skyframe](https://bazel.build/reference/skyframe) | Déclarer les dépendances de lecture et les absences observées avant réutilisation d'un résultat. |
| [Manuel Nim](https://nim-lang.org/docs/manual.html), [compilateur](https://nim-lang.org/docs/nimc.html) et [mémoire](https://nim-lang.org/docs/mm.html) | Objets variants, interface C, configuration, propriétaires de ressources. Vérifier les exemples sur le compilateur effectivement épinglé. |
| [GTK et concurrence](https://docs.gtk.org/gtk4/section-threading.html), [GtkSourceView](https://gnome.pages.gitlab.gnome.org/gtksourceview/gtksourceview5/class.View.html) et [AT-SPI](https://gnome.pages.gitlab.gnome.org/at-spi2-core/libatspi/) | Fil de présentation, édition et inspection indépendante des interactions accessibles. |
| [LSP](https://microsoft.github.io/language-server-protocol/overviews/lsp/overview/) et [nimsuggest](https://nim-lang.org/docs/nimsuggest.html) | Version des documents et intelligence des symboles. |
| [Transactions](https://www.sqlite.org/lang_transaction.html), [WAL](https://www.sqlite.org/wal.html) et [sauvegarde SQLite](https://www.sqlite.org/backup.html) | Un seul écrivain, base sur disque local, cohérence des instantanés. |
| [Bubblewrap](https://github.com/containers/bubblewrap), [cgroup v2](https://docs.kernel.org/admin-guide/cgroup-v2.html) et [OpenSSH](https://man.openbsd.org/sshd_config.5) | Définir les frontières à éprouver, les limites des processus et la délégation restreinte. |
| [RFC 8785](https://www.rfc-editor.org/rfc/rfc8785.html) | Canonicalisation avant empreinte. Un tri opportuniste du JSON ne garantit pas la conformité. |

### Incertitudes et expériences pour les lever

1. **Compétence en Nim.** Les essais historiques n'ont pas atteint le compilateur. Faire d'abord admettre le profil hors ligne, puis comparer les modèles sur les mêmes tâches en cas de mandat payant.
2. **Liaison native.** Vérifier les cycles de vie et le coût de maintenance des bindings. Valider GTK et les bibliothèques nécessaires dans une image de construction neuve.
3. **Aperçu.** Mesurer la latence de frappe, les reconnexions et le nettoyage de sessions. Si l’interaction distante est insuffisante, comparer à un lancement d’essai local explicite.
4. **Rentabilité.** Mesurer les coûts fixes et l’occupation de la machine sur une période réaliste. Le banc actuel ne chiffre que les modèles.

---

[← Plan de construction](21_IMPLEMENTATION_ROADMAP.md) · [Sommaire](README.md)
