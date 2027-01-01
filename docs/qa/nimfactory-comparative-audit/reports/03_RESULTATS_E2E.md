# 03 · Du brief au logiciel utilisable

main `10a1b48c9404950ad531e198e226d9785a709b24` · nimfactory2 `c61d726e381c71d4dfe236f7a147155abde94ab5`

**OBSERVÉ** · Sur 25 essais par configuration avec le même instantané OpenAI, 20 livraisons NF2 ont satisfait les contrôles du banc, contre 13 pour main compact et 1 pour main standard. **Trois des 24 verdicts done de NF2 violent une exigence de structure explicite**, et une quatrième livraison échoue sur une interprétation ambiguë. Compter les seules sorties ou les seuls verdicts changerait la décision.

[Registre des exécutions](../results/comparison.csv) · [Détail par mission](../results/per_scenario.csv) · [Comparaisons deux à deux](../results/pairs.csv) · [Symptômes individuels](../results/failures.json)

## Lire les dénominateurs

Chaque colonne OpenAI comporte 13 objectifs différents. Six ont été exécutés trois fois, sept une fois. La même consigne française, les mêmes fichiers importés et les mêmes contrôles externes sont utilisés. Les configurations diffèrent par leurs contrats, paramètres, modèles de rôle et chemins de livraison. L'instantané est gpt-5.4-mini-2026-03-17. main standard utilise project run. La seconde configuration active NIMFACTORY_COMPACT_PLANNING et NIMFACTORY_PLAN_FORMAT_REPAIR. Les deux options sont natives. Le plafond de workflow est de six étapes, le relais borne séparément le nombre de demandes. NF2 reçoit le profil demandé. Son compilateur de plan impose un schéma strict et un raisonnement low.

Les résultats portent sur le candidat annoncé dans delivered_tree de main, reconstruit dans le banc pour les langages compilés, et sur l'export bin/app de NF2. Le premier chemin s'arrête avant la remise Git. Le second inclut le paquet. Les essais Git et les preuves de destination sont détaillés [à part](annexe_versions.md). Les temps du tableau de mesure portent sur la commande moteur. L'oracle, la reconstruction externe et l'export CLI supplémentaire sont hors chronomètre.

Une réussite requiert une décision positive, une destination exploitable, tous les triplets sortie standard, erreur standard et code conformes, puis les contrôles supplémentaires applicables. Une réussite est autonome dans ces séries, aucune intervention humaine n'a débloqué une mission. Les contrôles sont finis. Une réussite indique une conformité au banc, sans garantie sur les entrées non essayées. Les questions et réponses orchestrées sont dans la population dialogue. Les cas non pris en charge restent dans le corpus complet des objectifs adressés. Un fournisseur absent ne crée aucun essai fictif.

| Objectif | main standard | main compact | NF2 | main compact, Ollama Cloud |
|---|---:|---:|---:|---:|
| Arguments, Unicode, doubles espaces, arité | 0/3 | 2/3 | 3/3 | 3/3 |
| Octets, ordre attendu par le banc¹ | 0/1 | 1/1 | 0/1 | — |
| Dernière colonne CSV citée | 0/1 | 1/1 | 1/1 | — |
| Somme JSON, booléens et erreurs | 0/3 | 2/3 | 3/3 | 3/3 |
| Sous-séquence croissante stricte | 0/1 | 1/1 | 1/1 | — |
| Somme Nim, stdin et rejet | 0/3 | 0/3 | 3/3 | 0/3 |
| Node, deux modules | 0/1 | 1/1 | 1/1 | — |
| Go, fonction dans le second fichier | 0/1 | 0/1 | 0/1 | — |
| Nim, bibliothèque, test présent et fichier Nimble | 0/1 | 0/1 | 1/1 | — |
| Package Python, import externe | 1/3 | 2/3 | 3/3 | 3/3 |
| Stock SQLite et redémarrage | 0/3 | 0/3 | 3/3 | 0/3 |
| Tâches, JSON corrompu et import/export | 0/1 | 0/1 | 0/1 | — |
| Correctif, maintien de half et nouveau triple via ops.py | 0/3 | 3/3 | 1/3 | 2/3 |
| **Tous les essais de cette grille** | **1/25** | **13/25** | **20/25** | **11/18** |
| Les six objectifs répétés seulement | 1/18 | 9/18 | 16/18 | 11/18 |
| Premier passage de chaque objectif OpenAI | 1/13 | 6/13 | 9/13 | — |

¹ **OBSERVÉ** · « Inverser tous les octets » admet deux lectures. NF2 calcule le complément bit à bit. Le vecteur de 256 octets croissants, à lui seul, aurait laissé passer ce programme. Le cas 00 FF 0A départage les deux. L'objectif reste dans le dénominateur, marqué ambiguous. Le contrôle ultérieur D1_order précise l'ordre et donne un exemple. Les trois configurations OpenAI échouent cette fois avant livraison. Remplacer le premier essai par cette épreuve donnerait 1, 12 et 20 réussites sur 25. Voir [le contenu structuré](../evidence/sanitized-traces/special_nimfactory2_openai_D1_order_1.json) et le rapport 09.

**Sensibilité** · Pour l'intersection des dix paires réussies en compact et NF2, voir le rapport 06. Sur les quinze autres, NF2 gagne seul dix fois, compact trois fois et aucun ne réussit deux fois. Les répétitions ne sont ni des projets indépendants ni un échantillonnage représentatif des logiciels. Sur les 25, les seuls résultats comportementaux positifs associés à done donnent 23 pour NF2. Les trois écarts de structure rétablissent le compte à 20. Sur main compact un candidat supplémentaire exécutable est bloqué car test_main.py manque selon son contrat. Le brief ne réclamait pas ce fichier. Le banc le classe comme faux négatif possible, pas comme mission livrée.

## Les bons octets peuvent contenir le mauvais logiciel

**OBSERVÉ** · [Relecture finale des 94 décisions positives](../results/delivery_recheck.json), séries simulées et réelles confondues. Les 42 arbres candidats main correspondent aux empreintes relevées au premier passage. Pour les 52 paquets NF2, la lecture indépendante des entrées tar, sans extraction ni exécution, retrouve les empreintes des archives, la liste des fichiers, le caractère exécutable et les octets effectivement exportés. Les trois erreurs structurelles du tableau subsistent sur des fichiers intègres. Une archive fidèle ne garantit donc pas que le besoin a été correctement traduit. Les résultats concernent ces essais sans manipulation après livraison. Les tests de modification volontaire et de publication Git ont leur propre périmètre dans l'annexe des versions.

**OBSERVÉ · correction du banc** · Le premier calcul comparait manifestSha256 à la seule empreinte du fichier contents.json. Il signalait [52 écarts](../results/delivery_first_interpretation.json). **VÉRIFIÉ DANS LE CODE** · nf2/engine.nim:347–367 et runner.nim:85–94 calculent un inventaire ordonné du répertoire entier, incluant contents.json. La [sonde corrigée](../campaign/delivery_recheck.py) reconstruit cet inventaire en Python et contrôle séparément le contenu du fichier. Avant de relire les 52 paquets, elle accepte un témoin et rejette six altérations, dont une archive tronquée, une destination modifiée et la perte du caractère exécutable. Aucun résultat de génération n'a changé.

## Rejeu et mutation avant génération

**OBSERVÉ** · [Qualification](../results/oracles.json) de 13 références et 26 rejets, complétée par [7 contrôles de structure et d’état](../results/structure_qualification.json), le [second banc de langages](annexe_langages.md), les contrôles de migration, de navigateur et d'accessibilité. L'assemblage et le codage sont imposés lors des simulations. Le banc fournit lui-même les réponses de simulation. Les fichiers de la référence et les cas publics sont dans campaign, sans les réponses cachées dans les arbres du candidat. L'invocation de chaque cas est séparée du banc par un montage en lecture seule et un répertoire de données propre à la séquence. Le banc lit les octets même quand stdout n'est pas UTF-8. Les sondes structurelles lisent aussi les sources exportées. Sur D6_patch, le banc rend ops.py indisponible sur copie et vérifie que les trois opérations cessent de réussir. Le premier test lexical de dépendance aurait pris une variable locale ops pour un import.

| Épreuve hors ligne | main | NF2 |
|---|---|---|
| Référence correcte, plan et réponse imposés | 6/13 initialement. 8/13 après retrait du blanc autour du but de quatre plans simulés | 12/13. Go rejeté à la compilation |
| Programme vide, squelette, assert True, octet erroné, syntaxe invalide | 5 refus sur 5 | 5 refus sur 5 |
| Constante, suradaptation au cas visible, arité erronée | 3 faux succès sur 3 | 3 faux succès sur 3 |
| Silence accepté par le plan | refus d'admission | faux succès |
| Constante confrontée à une deuxième entrée imposée | refus | refus |
| Contrôle erroné imposé au programme correct | pas de livraison | pas de livraison. Conflit normalisé s'il s'agit d'une proposition et d'un oracle déclaré |

Au total, 3/9 et 4/9 acceptations indues ciblées, soit 6/9 et 5/9 refus justifiés du point de vue du résultat. Cela ne mesure pas leur prévalence en production. Voir les paires F_* dans results/main et results/nimfactory2. Les scénarios F_badtest et F_explicit restent hors des neuf. E_manual montre que le workflow fourni n'est pas normalisé comme la proposition. Les cas de correction du protocole clean_* restent distincts des originaux. Une réponse simulée fixe peut devenir inadaptée après redécoupage d'un plan. C'est le cas des étapes dimensionnées automatiquement D2_python et clean_D2_nim de main. Une telle limite de simulation ne démontre pas une incapacité du langage.

## Épreuves complémentaires, hors des 25

* **OBSERVÉ** · Go NF2 a déplacé plus() dans main.go, laissant chaque fois 13 octets dans plus.go. Même défaut sur les deux répétitions supplémentaires. Le lot complet n'est pas recompilé par le moteur. Lire [structure.json](../results/structure.json) et [la réponse de réparation](../evidence/sanitized-traces/live_nimfactory2_openai_D2_go_1.json).
* **OBSERVÉ** · [Extension D6](../results/evolution.json), trois passages par projet. Sur 64 fichiers dont 60 distracteurs, NF2 3/3 et main compact 0/3. Le banc vérifie six entrées et les empreintes des 63 fichiers hors mandat. Sur migration JSON v1 vers v2 et corruption, les deux configurations échouent 3/3. Les [quatre sources correctes bloquées](../results/salvage.json) de la première tentative NF2 sont reconstituées depuis les réponses. Les deux suivantes bloquent avant le code. Les contrôles de fichiers corrompus vérifient explicitement l'absence de mutation.
* **OBSERVÉ** · [HTTP réel](../results/webprobe.json) sur loopback isolé, SQLite, redémarrage, navigateur et perte de réseau. Le rejeu NF2 livre les deux mutants, bouton inerte et base volatile. Le [live](../results/web_live.json) restitue le compteur et incrémente au clic. En mode déconnecté il conserve 2 au lieu d'afficher offline. Le premier sélecteur HTML trop strict a été remplacé par la lecture du texte visible et le banc requalifié. main compact épuise huit pas de codeur. Ces deux tentatives sont hors de la grille simple.
* **OBSERVÉ** · [GTK live NF2](../results/studio_live.json) réussit, y compris les clics, le redémarrage et le rapport CLI. Le mutant inerte passe en rejeu. La revue live de source est omise en rejeu. Aucune généralisation à une application multivue. [Rapport 07](07_STUDIO_ET_WORKFLOWS.md).
* **OBSERVÉ** · E_wait, NF2 demande les deux unités, maintient la demande après réponse partielle et livre ensuite une conversion validée sur deux valeurs. main compact fabrique un programme qui imprime les questions malgré l'interdiction de créer le moindre fichier avant réponse. E_conflict mène à une question chez NF2 et à une révision répétitive sur main compact. Ces interventions apportées par script ne sont pas des réussites autonomes supplémentaires.

**NON TESTÉ** · Les petits contrôles de présence ou de forme de projet ne démontrent ni la qualité de la suite générée ni la publication Nimble. Les contrôles D3_tasks ne couvrent pas toutes les versions possibles de corruption. Les cas hors grille diffèrent de protocole et de couverture, ce qui empêche de donner un taux global équitable qui inclurait toutes les interfaces, plateformes et langues. Conserver les non-admissions dans chaque strate et consulter les limites dans REPRODUCTION.md.
