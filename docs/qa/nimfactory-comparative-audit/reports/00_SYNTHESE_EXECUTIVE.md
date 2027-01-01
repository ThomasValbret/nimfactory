# NimFactory · Quelle base pour la prochaine version ?

Audit du 1er janvier 2027, Linux amd64. Deux implémentations indépendantes vérifiées localement et à distance.

| Branche | Révision figée |
|---|---|
| [main](https://github.com/ThomasValbret/nimfactory/tree/10a1b48c9404950ad531e198e226d9785a709b24) | 10a1b48c9404950ad531e198e226d9785a709b24 |
| [nimfactory2](https://github.com/ThomasValbret/nimfactory/tree/c61d726e381c71d4dfe236f7a147155abde94ab5) | c61d726e381c71d4dfe236f7a147155abde94ab5 |

**PROPOSÉ · Décision.** Utiliser le parcours court de NimFactory 2 pour les petites missions Linux. Continuer main pour les fournisseurs multiples, Git et les fonctions d'atelier. Construire une autorité de vérification commune avant toute bascule. Suspendre la réutilisation automatique des brouillons entre projets et l'exécution sans isolation extérieure sur main.

## Ce qui fait pencher la décision

**OBSERVÉ** · Même instantané OpenAI gpt-5.4-mini-2026-03-17, 13 objectifs, six répétés trois fois. Les coûts sont des estimations d'usage, avec les échecs au dénominateur des tentatives et au numérateur des dépenses. Les projets sont délibérément petits.

| Configuration | done | Réussite indépendante | Estimé total | Par réussite |
|---|---:|---:|---:|---:|
| main, commande projet standard | 1/25 | 1/25 | 0,193447 USD | 0,193447 USD |
| main, plan compact et réparation de format | 13/25 | 13/25 | 0,521263 USD | 0,040097 USD |
| nimfactory2 | 24/25 | **20/25** | 0,189295 USD | **0,009465 USD** |

Pour dix paires où les deux configurations réussissent, NF2 consomme 0,066139 USD contre 0,199360 USD pour main compact. Sur les six objectifs répétés, main compact avec Ollama Cloud coûte 0,064962 USD pour 11/18 succès contre 16/18 pour NF2 OpenAI. Il s'agit d'une comparaison de produits configurés différemment. Le choix du fournisseur influe sur le classement. [Mesures](06_COUTS_ET_PERFORMANCES.md).

**Le verdict seul aurait masqué trois violations certaines.** NF2 déplace la fonction d'un module Go dans le fichier principal et duplique deux fois le calcul d'un module Python. Le quatrième écart est une ambiguïté du brief binaire. Les trois configurations échouent sur une nouvelle formulation non ambiguë. En contre-épreuve, les deux moteurs livrent des constantes quand leurs contrôles se limitent à l'exemple connu. [Résultats et mutants](03_RESULTATS_E2E.md).

**L'échec peut précéder le code ou suivre un candidat correct.** Sur main standard, 16 plan_failed et trois parse_failed sur 25. Réinjecter deux plans en corrigeant le profil du vérificateur puis les plafonds de l'agent rend possibles deux exécutions simulées réussies. Sur NF2, quatre versions successives d'une migration passent l'oracle externe et sont néanmoins écartées car une donnée initiale manque au contrôle interne. [Diagnostic](09_ANALYSE_CAUSALE.md).

**Les preuves favorables à main changent la trajectoire.** Sur une modification qui doit préserver le rôle du module existant, main compact réussit 3/3 contre 1/3 pour NF2. L'adaptateur Git respecte un index en conflit et sait compenser. NF2 refuse les importations de 100 fichiers. main parcourt 10 000 fichiers mais peut rater les deux modules nécessaires. Ni l'un ni l'autre n'est qualifié pour la grande maintenance. [Contexte](04_AGENTS_ET_ORCHESTRATION.md) et [Git](annexe_versions.md).

## Risques à traiter avant d'élargir l'usage

1. **Isolation.** Un programme vérifié par main écrit dans un dossier frère du laboratoire. NF2 l'empêche sur la même sonde, mais son Studio peut inclure le brouillon de beta dans la demande de alpha. Le test s'est arrêté sans transmission.
2. **Autorité budgétaire.** Deux processus du composant fichier de main réservent 140 sous plafond simulé de 100 dans 3 essais sur 3. Le compte indépendant de cet audit ne s'appuie pas sur ce composant.
3. **Vérification.** Une recette héritée de main admet certains blancs parasites. NF2 accepte un timeout comme sortie 124, une fenêtre inerte en rejeu et un contrôle HTTP insuffisant. Les essais interactifs ont aussi validé une réelle application GTK persistante générée par NF2.
4. **Workflow.** Dans Chromium les positions de nœuds de main sont bloquées par la politique de style et la décision finale attend sa propre fin. L'édition d'un graphe ne prouve pas son exécution. [Étude des deux Studios](07_STUDIO_ET_WORKFLOWS.md).

## Portée de la décision

**OBSERVÉ** · Deux builds locaux reproductibles par branche. main, 104/107 sources de tests Nim rattachées à un succès et 98/100 cas E2E natifs après relances, deux live désactivés. NF2, script natif et commandes Nimble réussis. Les séries comparatives ont leur propre banc. 91 verdicts locaux ont été reproduits sur des espaces neufs. [Reproduction](../REPRODUCTION.md).

**Économie globale** · 1,311560 USD estimés sur OpenAI et 0,064962 USD sur Ollama Cloud, aucun solde incertain sur les deux comptes plafonnés à 15 USD chacun. Le test local Qwen s'est arrêté sur expiration. Aucune publication distante. Les deux candidats et les dépôts amont sont restés intacts.

**NON TESTÉ** · Généralisation aux grands projets réels, toutes les fenêtres de panne, autres OS, sécurité complète et bénéfice qualitatif causal de plusieurs agents. Le résultat est une qualification partielle. Le prochain jalon doit exiger zéro acceptation des mutants critiques et une comparaison sur un corpus tenu à l'écart de la conception. [Trois options et 18 réponses](13_DECISION_RECOMMANDEE.md) · [Architecture](11_ARCHITECTURE_CIBLE.md) · [Dix premiers lots](12_FEUILLE_DE_ROUTE.md).
