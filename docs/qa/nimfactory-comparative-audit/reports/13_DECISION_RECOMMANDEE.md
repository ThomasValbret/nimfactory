# 13 · Quelle trajectoire financer

main `10a1b48c9404950ad531e198e226d9785a709b24` · nimfactory2 `c61d726e381c71d4dfe236f7a147155abde94ab5`

**PROPOSÉ** · Financer une convergence par preuves, avec le parcours de production de NF2 comme premier moteur de petites missions Linux. Continuer main pour les fournisseurs multiples, le travail Git et les fonctions d'atelier. Isoler d'abord les défauts de confiance. Retirer un composant seulement quand un remplaçant a passé ses contre-épreuves.

## Trois stratégies défendables

**INFÉRÉ** · Ordres de grandeur pour deux développeurs connaissant les sources, à temps plein, une cible Linux et des tests maintenus. L'horizon estimé est un premier pilote stabilisé sur le corpus, pas le constructeur universel complet. Pas de devis ni de projection mécanique des gains de tokens.

| Critère | A · Faire évoluer main | B · Continuer NF2 seul | C · Convergence progressive |
|---|---|---|---|
| Premier pilote, effort | 10–16 semaines, 20–32 personnes-semaines | 7–12 semaines, 14–24 personnes-semaines sur un périmètre réduit | 12–20 semaines, 24–40 personnes-semaines |
| Migration des projets | Faible, conserver commandes et historique | Forte, conversion des états, pas de parité Git initiale | Lecteur des historiques puis import d'une copie. Une seule autorité active par projet |
| Bases conservées | Contrats, catalogue, outils, Git, éditeur et API | Petite boucle, SQLite, sandbox, paquet et GTK | États et livraison NF2, contrats, fournisseurs et adaptateurs main |
| À reconstruire ou perdre | Exécution isolée, paquet, durée de vie des preuves. Pas de Studio natif immédiatement | Profilage d'agents, coût multifournisseur, contexte ciblé, Git et workflow distant | Adaptateurs de version et de preuve, installation et tests communs. Abandon des chemins hérités ambigus |
| Fiabilité | Refus fréquents, amélioration plausible par plan compact et quotas de rôle. Régressions sur vérifications multiples | Bonne exécution des cas courts. Obligation non contrôlée, faux succès et grand dépôt bloqué | Peut cumuler garanties, au prix d'incompatibilités de transition. Oracle extérieur obligatoire |
| Dette et maintenance | Très forte concentration du pipeline. Moins d'adaptateurs à court terme | Faible surface au départ, risque de recréer le pipeline à mesure des ajouts | Risque de deux systèmes permanents. Limiter la couche de traduction à la lecture des anciens formats |
| Performance et tokens | Appels outillés coûteux dans les tâches simples, marge de progression par routage | Bon coût sur la grille. Transmission intégrale des petits dépôts, plafond de taille | Préserver le chemin direct et ne payer l'exploration que lorsque l'information manque |
| Extension | La meilleure richesse immédiate, couplage coûteux | Rapide sur les profils voisins, limites nettes en dehors de Linux et OpenAI | Ports stables et profils optionnels. Aucun deuxième courtier, ordonnanceur ou registre d'effets |
| Quand choisir | Continuité Git et multi-LLM prioritaire, preuves de parité de livraison acquises | Produit assumé comme atelier local de petites applications Linux | Ambition universelle maintenue et capacité de financer une transition réversible |

Le pilote B est plus court car il livre moins de capacités. Une comparaison à périmètre constant doit ajouter Git, fournisseurs et orchestration à B. La trajectoire C coûte davantage au départ. Si l'équipe ne peut maintenir deux chemins pendant la transition, commencer par les lots P0 communs et un seul profil Python avec bascule explicite à l'échelle du projet.

## Réponses aux dix-huit questions

1. **Fiabilité actuelle.** NF2 mène sur les objectifs courts à modèle fixé, 20/25 contre 13/25 et 1/25. Son verdict est moins prudent sur la structure. main compact est meilleur sur le refactoring imposé, 3/3 contre 1/3. [Résultats](03_RESULTATS_E2E.md).
2. **Économie à qualité égale.** NF2 coûte environ trois fois moins sur les dix paires OpenAI doublement réussies. Main avec Ollama Cloud coûte moins sur ses dix paires gagnantes communes avec NF2, mais réussit moins de missions au total. [Appariement](../results/pairs.csv). Les tarifs appliqués et unités sont exposés en 06.
3. **Base architecturale.** Préférence pour la chaîne courte NF2, avec registre, instantané et extraction. Garder hors de sa boucle les politiques de rôle et les formats spécifiques à chaque pile. Le seul volume de source n'est pas le critère.
4. **Extensibilité actuelle.** main, par ses ports, rôles, recettes, outils et services. La taille de projectStep et les chemins d'admission distincts augmentent le coût de chaque extension. [Cartographie](01_ARCHITECTURES.md).
5. **Sûreté.** NF2 pour l'isolation du code produit sur Linux. Ni le Studio multiprojet ni les moteurs complets ne peuvent être déclarés sûrs. main conserve un avantage sur les refus de destination Git. [Frontières](05_SECURITE_ET_RESILIENCE.md).
6. **Projets complexes.** Aucun n'est qualifié. NF2 réussit trois fois la modification du dépôt de 64 fichiers puis refuse les imports à 100. main sait parcourir 10 000 fichiers mais peut manquer les deux sources utiles. [Sélection](04_AGENTS_ET_ORCHESTRATION.md).
7. **Vision initiale.** main couvre davantage d'étapes d'un atelier généraliste. NF2 va plus souvent jusqu'à un petit logiciel Linux utilisable et possède le Studio natif. Aucun ne réunit les deux propriétés.
8. **Défauts communs.** Exemple visible insuffisant, preuve de sortie confondue avec satisfaction complète, préparation d'état incomplète, garantie insuffisante de réutilisation sélective et absence de démonstration distribuée.
9. **Spécificités.** main peut invalider ses plans, plafonner le codeur avant écriture, tolérer du blanc dans une règle héritée et bloquer la décision du compositeur. NF2 fixe le modèle, limite l'import, accepte des fichiers omis, confond timeout et code 124 et mélange les brouillons GTK. [Causalité](09_ANALYSE_CAUSALE.md).
10. **Préserver de main.** Contrats d'obligation et de commande typée, profils, catalogue fournisseur, portes d'outils, sélection contextuelle à corriger, contrôles de version, worktree et compensation. [Décisions par composant](10_COMPOSANTS_A_CONSERVER.md).
11. **Préserver de NF2.** Instantané, contrôle local de manifeste, isolation de compilation et d'exécution, réservation SQLite, refus d'écrasement, vérification après extraction, boucle structurée et client natif corrigé.
12. **NimAgentLibrary.** Évaluer sessions outillées courtes, délégation bornée, mémoire sous contrôle, médiation MCP et confinement d'outils. Homologuer par rôle sous un seul budget. L'absence de gain justifie de ne pas activer un module.
13. **Déterminiser.** Valeurs techniques du plan, graphe et ports, préconditions, droits, calcul des coûts, transformation mécanique des fichiers, builds et contrôles, comparaison des arbres et reprise. Les ambiguïtés sémantiques reviennent au pilote.
14. **Multi-agent.** Gain temporel démontré sur attentes indépendantes. Les expériences ne démontrent aucun gain intrinsèque de plusieurs modèles en qualité. Réserver la délégation aux interfaces stables, lectures parallèles ou désaccords motivés. Éviter les écrivains concurrents sur le même état.
15. **Réduire le coût.** Écarter les plans impossibles avant émission, choisir le plus petit contexte pertinent, réutiliser une réponse réglée, diagnostiquer les prémisses avant réparation et stopper à répétition sans information nouvelle. Mesurer le coût par succès, échecs compris.
16. **Cible.** Un service de projet, une autorité de dépense, un graphe admis, trois modes d'exécution et une qualification indépendante sur destination. [Contrats et flux](11_ARCHITECTURE_CIBLE.md).
17. **Dix premiers travaux.** Brouillons, budget, isolation, statuts et octets, couverture, identité de publication, admission du plan, état de test, profils de construction, compositeur. Chacun a sa contre-épreuve et son repli dans [la feuille de route](12_FEUILLE_DE_ROUTE.md).
18. **Décisions ouvertes.** Modèle optimal à long terme, qualité comparative sur des centaines de tickets réels, effet causal du SDK, coût de maintenance, fiabilité des environnements distants, expérience Windows/macOS et sécurité multi-utilisateur. Les réponses exigent d'autres corpus ou plateformes.

## Ce qui ferait changer la décision

**PROPOSÉ** · Revenir à A si un main durci, à modèle identique et sur des projets nouveaux, rejoint la réussite externe de NF2, perd ses faux succès critiques, reste à moins de 20 % du coût par réussite et conserve son avantage Git. Préférer B si tous les projets visés tiennent dans les profils locaux ou si NF2 acquiert la parité Git, fournisseur et grand dépôt avec moins d'effort que les adaptateurs. Abandonner C si elle impose deux propriétaires d'un même effet, réintroduit une seconde hiérarchie de plans, ou ralentit durablement les missions simples sans gain de fiabilité. Le seuil de 20 % est une proposition de gestion et ne découle pas d'une loi statistique.

Le test de décision suivant doit figer un corpus neuf multi-projets, un même modèle, des budgets comparables et des contrôles opaques. Comparer les modes avec et sans outils sur les mêmes tickets. Mesurer le temps jusqu'au premier livrable correct et jusqu'à la destination finale, puis rejouer les régressions après une évolution du besoin. Toute preuve périmée acceptée ou tout franchissement d'espace doit suspendre la bascule.
