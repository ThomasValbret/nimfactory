# 12 · Revue et réparation

[Sommaire](README.md) · Diagnostic, contre-épreuves, retour arrière

## Décider ce que l’on doit corriger

Une réparation coûte du temps et peut détruire un comportement valide. Conserver avant chaque tentative le candidat, les contrôles connus, leurs versions et les observations qui ont conduit à la décision. L’échec d’une vérification ouvre un diagnostic. Le diagnostic peut conduire à conserver intégralement le code.

| Cause | Test de discrimination | Action minimale | Autorité |
|---|---|---|---|
| Environnement | Le témoin connu échoue aussi dans l’image | Restaurer le profil ou signaler la capacité manquante | Hôte |
| Attente incohérente | Le test contredit une citation ou un exemple admis | Mettre en quarantaine le contrôle proposé, recompiler sa justification | Responsable des contrôles |
| Entrée de plan invalide | Le profil refuse la forme avant toute écriture | Normaliser via le compilateur ou demander le champ manquant | Planificateur |
| Défaut local | Échec reproduit sur une fonction avec entrée réduite | Correction locale, puis voisinage des tests | Développeur limité |
| Défaut d'interface | Chaque unité passe, l’aller-retour échoue | Réviser le contrat et les consommateurs affectés | Architecte et intégrateur |
| Régression d'intégration | Base saine, candidats seuls sains, combinaison en échec | Isoler la paire et revenir à la dernière pointe valide | Intégrateur |
| Instabilité | Même arbre et mêmes entrées, observations contradictoires | Conserver les deux traces, isoler temps, ordre et ressources | Contrôle indépendant |
| Demande indécidable | Deux interprétations changent le résultat utilisateur | Poser une question ciblée, poursuivre les travaux indépendants | Utilisateur |
| Effet inconnu | Envoi possible sans retour attribuable | Rapprocher, garder le coût réservé, ne pas réémettre | Runtime |

Un test historique gelé ou un oracle contractuel n’est jamais désactivé pour débloquer une livraison. Sa remise en cause exige une décision documentée du propriétaire compétent. Une correction de test généré conserve la version rejetée et le raisonnement vérifiable qui la contredit.

## Revue indépendante

L’entrée du réviseur contient le besoin, le diff par rapport à la base, la cartographie des risques et les preuves exécutées. Omettre l’auto-évaluation persuasive du développeur. La sortie est une liste de constats comprenant gravité, obligation, emplacement, scénario minimal, observation et résultat attendu. Le réviseur n’écrit pas dans le candidat.

Un constat bloquant reproductible devient un nouveau contrôle de régression. Un constat plausible sans reproduction déclenche une sonde bornée. S’il concerne une perte de données possible, empêcher la finalisation tant que le doute n'est pas résolu. Un commentaire de style ne justifie pas une nouvelle génération complète.

## Politique de récupération

```text
failKey = hash(obligation, checkVersion, diagnostic normalisé, entrée réduite)
si contradiction d’attente -> geler le contrôle et revoir sa provenance
si environnement invalide -> restaurer ou bloquer la capacité
si effet incertain -> rapprocher
sinon proposer une hypothèse et une observation qui la réfuterait
si même cause, même stratégie et aucun fait nouveau -> interdire la répétition
essayer sur copie du meilleur candidat
relancer le contrôle causal, les voisins et les protections du candidat précédent
classer par H10 puis conserver ou revenir à la meilleure version
si le contrat public doit changer -> replanifier les descendants
```

Les diagnostics normalisés retirent adresses et identifiants aléatoires. Conserver type d’erreur, symbole, emplacement logique et assertion. Deux causes différentes ne doivent pas fusionner sous un libellé générique.

### Les deux expériences à reproduire

**Ordonnancement.** Le [reçu du graphe](reference/contre-epreuve-graphe.json) montre que l’exemple valide `{"A":[]}` devait rendre `["A"]`. Le plan demandait un code 1. Le correcteur a changé le retour réussi en erreur. La réinsertion du seul fichier antérieur faisait passer l’oracle complet. Dans la nouvelle architecture, figer le candidat, rejeter la polarité contradictoire du contrôle généré et réexécuter le témoin externe sur le candidat conservé.

**Intervalles.** Le [reçu des intervalles](reference/contre-epreuve.json) montre une règle spéciale ajoutée pour rejeter `[[1,2],[3,4]]`. Revenir au fichier antérieur rétablit ce cas, mais `{}` reste erroné. Construire un nouveau contre-exemple sur la forme de l’entrée. La livraison reste bloquée jusqu'au succès des deux cas et du reste de la suite.

### Sorties possibles

`repaired` réintègre un candidat dans le parcours normal. `replan` crée une nouvelle version du plan. `needs_input` conserve la question et l'état réversible. `blocked` remet la meilleure version privée avec la liste des écarts. Aucun de ces états de réparation n’autorise directement `done`.

**Test de terminaison.** Simuler trois reformulations d’une même correction sans nouveau diagnostic. Une seule tentative identique est admise. Une observation nouvelle peut autoriser une autre stratégie tant que la réserve finale reste disponible. Comparer les tentatives par signature de cause et différence de comportement, pas par similitude textuelle seule.

---

[← Preuves et contrôles](11_QUALITY_ENGINE.md) · [Sommaire](README.md) · [Exécution et livraison →](13_RUNTIME_AND_DELIVERY.md)
