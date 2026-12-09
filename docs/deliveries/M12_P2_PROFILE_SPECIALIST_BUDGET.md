# M12 P2.1f.4b.3a — Budget individuel du spécialiste

Base : 05d9c1ada468e1c49ac77f1f5fc5a2fb02bb0cb7 (PR #67 fusionnée). CI main 48193442077 observée en cours au démarrage. Aucun changement de SDK, catalogue, dépendance ou oracle.

- ensureBudgetLeaf redéfinissait les scopes existants avec les valeurs par défaut. Création conditionnelle sous le verrou du FileBudgetLedger ; redéfinition explicite toujours possible. Restauration de l'état mémoire si persistance échoue.
- SpecialistDiagnoseRequest.budgetMicroUsd était lu mais non appliqué à l'instance. Un scope enfant unique porte le plafond et le nombre d'inférences ; la réservation existante traverse chaque parent. Ledger absent/non compatible, parent absent ou montant invalide : refus. Runner de démonstration startDelegation hors périmètre.
- Après comptabilisation, neutralisation via effectGuard de la réponse à coût inconnu ou excédentaire avant dispatch SDK. Aucun écrêtage. Coût absent = inconnu, non plafond demandé.

Vecteurs dans tests/qualification/test_native_profiles_v1.nim : budget inférieur à la réservation et négatif => zéro envoi ; deux scopes distincts, coûts remontés au parent ; préservation du plafond parent ; réponse facturée 6000 pour plafond 5000 => coût intégral, zéro dispatch. Broker scripté, SDK et ledger réels. Reproduction : job offline-profiles, script scripts/qualify_agent_profiles.py.

Limites : compilation/CI à vérifier ; plafond de réservation estimée, pas garantie de coût fournisseur exact ; fallback inchangé. Pas de test payant. Restent qualification des effets déjà engagés, variantes métier et capacités facultatives (P2.1f.4b.3b). Aucun verrou ni promotion, ne pas fusionner avant CI verte et revue.
