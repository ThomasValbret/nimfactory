# 21 · Plan de construction

[Sommaire](README.md) · Lots, dépendances, livraison et retour arrière

## Quatorze phases et quarante-deux fiches

La première dépendance de validation est la phase précédente. Après fixation des interfaces, certaines tâches de la même phase s’exécutent en parallèle. Le [tableau des dépendances](work-packages/README.md) donne l'ordre exact. Les outils de mesure minimaux sont présents dès F0. F13 les exploite pour la comparaison complète.

| Phase | Objet | Fiches | Frontière de fin |
|---|---|---|---|
| F0 | [Fondations](19_CONTRACTS_AND_STORAGE.md) | [A](work-packages/00A.md) · [B](work-packages/00B.md) · [C](work-packages/00C.md) | Un client hors ligne admet une commande et la rejoue sans effet supplémentaire. |
| F1 | [Première livraison CLI](09_NIM_GENERATION.md) | [A](work-packages/01A.md) · [B](work-packages/01B.md) · [C](work-packages/01C.md) | N01 traverse la chaîne complète sur fournisseur simulé avec correction et refus du LF. |
| F2 | [Intention et plan](03_INTENT_COMPILER.md) | [A](work-packages/02A.md) · [B](work-packages/02B.md) · [C](work-packages/02C.md) | Une demande libre admise devient un plan borné modifiable. |
| F3 | [Harnais et contexte](05_AGENT_FACTORY.md) | [A](work-packages/03A.md) · [B](work-packages/03B.md) · [C](work-packages/03C.md) | Un profil SDK reçoit des outils bornés et des observations entièrement attribuées. |
| F4 | [Supports Nim](08_SUPPORT_LIBRARY.md) | [A](work-packages/04A.md) · [B](work-packages/04B.md) · [C](work-packages/04C.md) | Un verrou de recette permet de régénérer une base sans collision. |
| F5 | [Qualité et récupération](11_QUALITY_ENGINE.md) | [A](work-packages/05A.md) · [B](work-packages/05B.md) · [C](work-packages/05C.md) | Les deux réparations dangereuses du banc sont arrêtées et expliquées. |
| F6 | [Ordonnancement et intégration](06_EXECUTION_ENGINE.md) | [A](work-packages/06A.md) · [B](work-packages/06B.md) · [C](work-packages/06C.md) | Deux candidats indépendants sont intégrés sans perdre une modification concurrente. |
| F7 | [Applications natives](09_NIM_GENERATION.md) | [A](work-packages/07A.md) · [B](work-packages/07B.md) · [C](work-packages/07C.md) | Une application de gestion Nim GTK persiste les données après fermeture. |
| F8 | [Aperçu et export](13_RUNTIME_AND_DELIVERY.md) | [A](work-packages/08A.md) · [B](work-packages/08B.md) · [C](work-packages/08C.md) | Un paquet est essayé sur la cible et transféré avec preuve d’intégrité. |
| F9 | [Service multiprojet](18_MULTIPROJECT.md) | [A](work-packages/09A.md) · [B](work-packages/09B.md) · [C](work-packages/09C.md) | Deux projets se partagent la machine et la déconnexion ne crée aucun nouvel effet. |
| F10 | [Studio natif](16_NATIVE_STUDIO.md) | [A](work-packages/10A.md) · [B](work-packages/10B.md) · [C](work-packages/10C.md) | Un utilisateur crée, inspecte, amende et exporte sans terminal. |
| F11 | [Workflow graphique](17_WORKFLOW_EDITOR.md) | [A](work-packages/11A.md) · [B](work-packages/11B.md) · [C](work-packages/11C.md) | Un graphe édité au clavier ou à la souris produit le même plan qu’en CLI. |
| F12 | [Autres langages](10_LANGUAGE_PACKS.md) | [A](work-packages/12A.md) · [B](work-packages/12B.md) · [C](work-packages/12C.md) | Les profils historiques et les extensions sont activés capacité par capacité. |
| F13 | [Qualification et économie](20_BENCHMARKS.md) | [A](work-packages/13A.md) · [B](work-packages/13B.md) · [C](work-packages/13C.md) | Une comparaison appariée produit un reçu reproductible et expose les limites. |

## Première expérience discriminante

L’utilisateur saisit « convertis stdin en hexadécimal, sans saut de ligne ». La CLI démarre la mission avec un fournisseur simulé. Le premier candidat émet un LF supplémentaire. Un oracle externe refuse. Le second candidat corrige ce seul comportement, passe les vérifications, est conditionné et retesté après extraction. Couper ensuite la connexion avant la réponse finale et récupérer le même reçu.

Le témoin [N01](annexes/cli-cases.json) fournit les octets. L’implémentation minimale de F1 utilise une fixture de proposition structurée, une seule unité de travail et le profil CLI. Les mécanismes de réparation et de livraison y sont des versions limitées des mêmes ports que F5 et F8. Interdiction de créer une branche métier réservée à N01. Le serveur distant et GTK ne sont pas requis pour cet essai.

| Point d'arrêt | Observation attendue | Décision |
|---|---|---|
| Après la première construction | Programme compilé mais refus explicite sur LF | Autoriser une correction bornée |
| Après le second candidat | Contrôle indépendant réussi sur la bonne empreinte | Préparer le paquet |
| Après extraction | Mêmes comportements depuis le nouveau répertoire | Autoriser le sceau |
| Après perte de connexion | Même commande, même reçu et une seule livraison | Passer à F2 |
| Contrôle absent ou preuve d'une autre version | Aucune clôture | Corriger le contrat F0 ou F1 et son vecteur |

## Jalons utilisables

- **F1** établit la chaîne de preuve hors ligne. L'absence de modèle réel limite les conclusions à l'orchestration.
- **F5** permet d’évaluer la qualité d’une boucle de construction sur une tâche réelle derrière le courtier. Chaque qualification payante exige un mandat distinct.
- **F8** livre le premier paquet de bureau testé sur une cible Linux propre. Les opérations du serveur peuvent encore être pilotées localement.
- **F11** rend la chaîne accessible par Studio et le graphe. Éprouver le changement de demande et la reprise avec deux projets actifs.
- **F13** autorise une décision argumentée de promotion, de maintien en expérimentation ou de repli par capacité.

## Gestion des changements

Toute modification de contrat commence par une fixture positive, une négative et la stratégie pour les données antérieures. Toute nouvelle dépendance nécessite motivation et inscription préalable au document de travail du chantier. Les intégrations SDK, graphe et politique de modèle sont qualifiées séparément. N'activer qu'un changement expérimental à la fois sur un lot comparatif.

Une fiche rouge empêche la promotion de la phase. Les travaux indépendants peuvent rester en préparation sans revendiquer l’intégration. Le repli désactive la capacité récente pour les nouvelles missions, laisse les transactions anciennes se rapprocher et conserve les preuves. Un changement de version n’autorise pas à réémettre une commande restée incertaine.

---

[← Qualification expérimentale](20_BENCHMARKS.md) · [Sommaire](README.md) · [Sources et arbitrages →](22_SOURCES_AND_DECISIONS.md)
