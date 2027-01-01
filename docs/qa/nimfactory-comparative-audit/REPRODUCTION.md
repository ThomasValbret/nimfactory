# Refaire l'expérience et reprendre un essai

Révisions arrêtées au début de la mission, main 10a1b48c9404950ad531e198e226d9785a709b24 et nimfactory2 c61d726e381c71d4dfe236f7a147155abde94ab5. Les deux références distantes étaient identiques aux références locales et à celles du mandat. Le dépôt complet renvoie 1 pour git merge-base. Pas de comparaison par diff de branches. Dépôt d'origine lu seulement. Les modifications locales préexistantes, dont des rapports non suivis, sont exclues des exports.

## Vérification sans exécution des candidats

Depuis le dossier décompressé, avec Python 3, exécuter les deux commandes suivantes. Elles ne lisent pas le coffre.

~~~bash
sha256sum -c SHA256SUMS
python3 campaign/runner.py verify
~~~

Les JSON sont UTF-8. Les CSV à virgule ont une ligne d'en-tête. Les coûts sont en micro-USD entiers, les durées en secondes sauf indication contraire. Une case vide indique une mesure indisponible. Les chemins /work sont virtuels dans le bac. Les chemins temporaires et heures des reçus ne sont pas des références persistantes. Les identifiants NF2 sont locaux à chaque registre. Joindre les preuves avec la branche et l'id du banc. Le fichier comparison.csv regroupe 212 lignes du parcours comparatif, y compris les diagnostics, et non 212 missions autonomes. Les suites natives, annexes, coupures, UI et actions sur registres ont leurs propres fichiers. Ne jamais agréger les groupes de summary.json qui se recouvrent. Les indicateurs success et false_positive décrivent l'oracle logiciel sur la grille et les mutants. Pour les diagnostics négatifs et refus d'admission, lire le critère du cas. Un échec de production peut constituer le résultat attendu du test.

## Préparer une autre copie

Utiliser un serveur Linux jetable avec Bubblewrap et namespaces autorisés. Ce serveur Kali disposait de Nim 2.4.2 sous /opt/nim-2.4.2, d'outils de construction GNU, git, Bash, socat, prlimit, tar, SQLite, libcrypto, CA, Xvfb et xauth. [Inventaire](results/environment.json). Pour les contrôles graphiques ajouter Playwright avec Chromium système, GTK4, GtkSourceView 5, dbus-run-session, AT-SPI, PyGObject, Python Xlib et Pillow. Les paquets de développement GTK n'étaient pas requis ici. Les tests de bas niveau utilisent les privilèges du serveur dans des espaces isolés. Certaines recettes présument les chemins Debian amd64 et des cœurs 0 à 7. Modifier NF_CORES en conséquence pour les scripts main.

Le banc est indépendant des candidats. Ne jamais exécuter de test dans un dépôt de travail à conserver. Prendre un clone local complet du dépôt contenant les deux SHA. Les commandes ci-dessous partent de la racine du dossier livré. Remplacer la variable REPO par le chemin local. L'acquisition des deux pins de main nécessite que les objets Git soient accessibles. Les options NIMAGENT_SOURCE et NIMGRAPH_SOURCE du script de préparation permettent une copie locale lorsque le téléchargement n'est pas disponible.

~~~bash
set +x
umask 077
export REPO=/home/work/NimFactoryWork/nimfactory
export LAB=$(mktemp -d)
export NFC_WORK="$LAB/work"
cp -R campaign "$LAB/campaign"
cd "$LAB"
python3 campaign/runner.py init --repo "$REPO"
python3 campaign/runner.py build
python3 campaign/runner.py offline
~~~

La première étape détache les SHA, la deuxième utilise les chemins de build et pins, la troisième qualifie les oracles, produit les essais en rejeu et via serveur simulé, contrôle les deuxièmes essais de forme, les propriétés physiques et le graphe. Les scripts ne lancent aucun outil Omnitest. Les fichiers d'état checkpoint-* et les résultats déjà produits permettent de poursuivre les phases achevées. En cas d'interruption au milieu d'un essai gratuit, déplacer son seul répertoire incomplet vers une zone de diagnostic avant d'en refaire un neuf. Ne toucher à aucun répertoire d'essai payant pour contourner ce refus.

**OBSERVÉ** · Le lanceur hors ligne a été rejoué sur les binaires figés dans une deuxième arborescence vide, puis relancé avec ses checkpoints. [91/91 triplets identiques](results/reproduction.json) pour statut, code et résultat du contrôle quand présent. On ne compare pas les durées, chemins ou hash d'artefacts horodatés. Les scripts natifs ont été exécutés par étapes. Le lanceur regroupé n'a pas été intégralement relancé après assemblage. Les essais live dépendent du modèle et ne garantissent pas la répétition exacte d'une réponse.

## Autres phases sans paiement

~~~bash
python3 campaign/runner.py faults
python3 campaign/runner.py web
python3 campaign/versions.py --binary "$NFC_WORK/nimfactory2/build/nf"
python3 campaign/versions_boundaries.py --binary "$NFC_WORK/nimfactory2/build/nf"
python3 campaign/versions_main.py --repo "$NFC_WORK/main"
python3 campaign/versions_git.py --repo "$NFC_WORK/main"
python3 campaign/architecture_routes.py --binary "$NFC_WORK/main/build/nimfactory_cli"
bash campaign/studio.sh gtk "$NFC_WORK/nimfactory2"
bash campaign/studio.sh web "$NFC_WORK/main"
bash campaign/studio.sh product "$NFC_WORK/nimfactory2"
bash campaign/main_native_replay.sh "$LAB/native" "$REPO"
~~~

Les contrôles imbriqués ont besoin des montages du serveur. faults met notamment en jeu un serveur local sur 18589 et une expiration volontaire de 120 s. counter.py s'appuie sur les deux plans expurgés conservés dans campaign/fixtures. variant.json et publish_variant.json identifient les deux variantes. Conditions des sondes de modules et de langage dans les annexes. Le script NF2 complémentaire nf2_nimble.py reconstruit dans une autre copie. Les rapports d'exécution main produits par main_native_replay.sh se trouvent sous la racine choisie dans audit/. Les noms des exécutables, SHA et décomptes peuvent être inspectés dans [l'annexe main](reports/annexe_main.md). Pour une installation différente, adapter les chemins de l'annexe des langages et des scripts Studio plutôt que de changer les candidats.

## Répéter une mesure réelle

Cette section provoque des dépenses seulement si elle est lancée. Les prix de référence et les limites sont dans le [rapport 06](reports/06_COUTS_ET_PERFORMANCES.md). Revalider le tarif, le modèle et la disponibilité avant de démarrer une autre campagne, sans concurrence avec un ancien registre de la même enveloppe. Les 15 USD par fournisseur de la mission sont des plafonds totaux. Une nouvelle racine ne renouvelle aucune autorisation. La reproduction de l'audit publié n'exige aucun nouvel appel. Les requêtes d'origine sont closes. Une nouvelle campagne doit disposer de son propre mandat financier.

- La copie publiée sur GitHub remplace le chemin privé du serveur par la variable `NFC_CREDENTIALS_FILE`. Elle désigne un fichier local de configuration hors dépôt. Sa valeur est un chemin, jamais une clé. Elle est inutile pour la vérification hors ligne. Le lanceur ne la transmet qu’aux scripts de pilotage des essais distants.
- providers.py lit comme données seulement les noms actifs OPENAI_API_KEY et OLLAMA_API_KEY de la section NimFactory du fichier désigné. Les lignes commentées ou désactivées sont ignorées. Aucune évaluation shell, aucune impression de valeur. Les contrôles de disponibilité sont des requêtes de catalogue. Les autres comptes et variables sont exclus. Un modèle Ollama local doit être vérifié comme réellement local avant toute déclaration de coût API nul.
- Le serveur main reçoit un marqueur factice sur une adresse loopback configurée explicitement. Dans un espace de noms privé, socat rejoint le relais de confiance sur socket Unix. Le relais valide chemin, modèle et type, réserve puis réémet le corps sans modifier les messages vers api.openai.com ou ollama.com uniquement. NF2 emploie son endpoint et son courtier natifs. L'environnement du compilateur et du logiciel généré est reconstruit sans clé. Le plafond de relais est 20 demandes par essai, le workflow main est plafonné à 6 étapes.
- Le premier essai livré a porté sur D1_pairs. Pour répéter un seul essai sous autorisation dans une nouvelle arborescence préparée, l'interface est `python3 campaign/runner.py live --branch main --provider openai --case D1_pairs --repeat 1`. Ajouter `--compact` pour activer les deux options natives. L'autre branche accepte seulement openai. Les listes sont consignées dans series.sh, compact.py, special.py, clarify.py, unambiguous.py et evolution.py. Un numéro est un identifiant de tirage et ne commande aucune relance automatique.
- Si l'issue financière est inconnue, préserver results/reservations.json, les registres et les répertoires de travail. Ne pas réémettre. Le rapprochement doit être effectué avant toute nouvelle tentative. Une ligne en cours avec une réserve extérieure entière est possible après SIGKILL. Le coût inconnu est alors la réserve et non zéro. Les bibliothèques d'outils sont limitées aux actions locales, sans service facturant séparément une recherche.
- Les prompts et réponses de main, sans en-têtes et avec identifiants de transport réduits, sont dans evidence/sanitized-traces. Pour NF2, contenu structuré de réponse et empreinte de requête proviennent de effects. Les gabarits exacts sont dans nf2/engine.nim aux SHA figés. Une requête HTTP complète ou la sortie interne de raisonnement n'est pas enregistrée. Les cas de l'option --oracle sont considérés comme publics. Les contrôles cachés ne sont jamais montés dans le candidat.

Les oracles et scripts de diagnostic sont destinés à des produits non fiables dans leurs enceintes prévues. Ne pas donner de secret à un programme produit. L'audit ne demande jamais de clé dans un argument. Pour reconstruire les agrégats à partir des résultats, travailler dans une copie, préserver les reçus, et lancer runner.py stats avec Python 3. La génération HTML par reading.py utilise Markdown et BeautifulSoup. Les mesures physiques de structure, galerie, et analyse des réponses nécessitent les artefacts correspondants si elles sont réexécutées.

## Reconstituer les vues de lecture

Travailler dans une copie complète distincte. Pour recalculer les tableaux avec `python3 campaign/runner.py stats`, retirer le fichier SHA256SUMS uniquement de cette copie. La taille des archives est une mesure physique. Les fichiers de la campagne privée sont absents de l'archive partageable. Le calcul lit les tailles mesurées dans [delivery_recheck.json](results/delivery_recheck.json), après rapprochement avec l'empreinte du reçu. Le script delivery_recheck.py lui-même exige les fichiers physiques d'une campagne complète. Il ne lance pas les programmes générés. Les tables statiques et les verdicts de la revue causale restent des documents de l'expérience initiale. Les sondes personnalisées ne sont pas ajoutées automatiquement à une nouvelle série. `python3 campaign/reading.py` produit le lecteur HTML à partir des rapports et captures, avec son encadré chiffré relatif à cette expérience. `python3 campaign/summary_pdf.py` crée ensuite le PDF du premier chapitre avec Playwright et Chromium. Le registre de dépenses, les résultats et les traces ne sont pas modifiés par ces commandes de mise en page.
