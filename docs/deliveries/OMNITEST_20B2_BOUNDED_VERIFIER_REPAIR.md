# Lot 20b2 — réparation active bornée après vérification déterministe

Base : `391ba6359ef2f26cfff3f2aa56b3d435cf44c187`, après fusion de #120.
Le présent reçu décrit le candidat ; sa qualification est consignée dans la PR.

## Fil vertical

Sous activation explicite de l'hôte, `project run` peut traiter un échec
comportemental attesté d'un nœud `deterministic_verify` : conserver la preuve
et l'arbre d'origine, publier une révision déterministe du même graphe,
rouvrir le codeur responsable, puis rejouer le vérificateur inchangé.
Le codeur utilise les adaptateurs, outils, baux, budgets et vérificateurs natifs.
Aucun appel de planificateur ou de réviseur n'est nécessaire pour programmer
cette réparation. La réparation du code reste agentique, donc probabiliste.

Le cycle est **unique par projet**. Son reçu est enregistré dans le document
RunStore avant la prochaine inférence. Un nouveau command_id, un redémarrage,
une nouvelle version de plan ou un reçu malformé ne rendent pas ce quota neuf.
Ce plafond porte sur un cycle de reprise : un codeur natif peut effectuer
plusieurs envois dans ses limites existantes. Il ne s'agit pas d'une limite
d'un seul appel LLM ni d'une garantie de réussite.

## Admission conservatrice

Le nœud échoué doit disposer de la preuve `deterministic_recovery` du lot 20b1,
recalculée et identique au résultat natif enregistré. La source acceptée doit
être encore intacte. Le seul prédécesseur direct doit être le codeur auteur
du dernier arbre accepté, avec un périmètre d'écriture explicite. L'entrée
de chaque commande échouée doit appartenir à ce périmètre. Une réparation
multi-codeurs ou un choix de responsable ambigu est refusé, pas deviné.

La proposition ne modifie aucun contrôle, résultat attendu, cible autorisée,
profil, dépendance, objectif ou exclusion. Les mandats sont copiés vers la
nouvelle version sans élargissement. La rétention sélective existante garde
les preuves indépendantes ; seules celles du codeur et de ses descendants
sont invalidées. Les résultats originaux restent archivés, jamais actifs
comme preuves de la réparation.

Le vérificateur reste non écrivain et sans LLM. Les erreurs d'intégrité,
coûts ou effets inconnus, pauses, confirmations en attente, recettes typées,
plafonds et conflits de version restent des motifs d'arrêt. Le cycle exige
au moins deux places restantes dans le plafond de workflow. Il ne réinitialise
pas les plafonds du broker ou du codeur et ne réaffecte aucune enveloppe.

## Activation

Désactivé par défaut. CLI : `project run --verifier-repair` (ou `resume
--execute --verifier-repair`). La commande commune accepte le booléen strict
`payload.verifier_repair`; une valeur texte, numérique ou null est refusée.
Un cycle programmé mais non terminé exige à nouveau cette option et le même
mode d'exécution lors d'une reprise. Une tentative échouée n'est pas réémise.

Dans un manifeste natif :

```json
{"id":"gate","phase":"prequal","coder_mode":"json_patch",
 "verifier_repair":true,"max_steps":6,"max_agent_iterations":6}
```

Cet extrait n'est pas un manifeste complet : objectif, oracle indépendant,
cible, identité source et budget restent obligatoires. La politique participe
à l'empreinte approuvée. Un scénario principal avec réparation ne peut pas
utiliser la préqualification d'un scénario sans réparation. Les manifestes
historiques omettant l'option conservent leur représentation canonique.

## Traces et vérification

Le document natif conserve `verifier_repair` : versions, étapes, mode,
empreintes, source originale, vérification échouée et anciens résultats.
L'événement `project.verifier_repair_scheduled` et les rapports communs
projettent l'identité et le plafond, sans recopier les sorties privées.
L'artefact privé `verifier_repair_v2.json` conserve les preuves complètes.
Le `plan_v2.json` permet de comparer directement les obligations avant/après.
Aucun reçu de programmation ne qualifie le programme ; seuls les contrôles
réexécutés puis la livraison et l'oracle indépendants peuvent le faire.

Qualification prévue : tests Nim du vrai vérificateur et de la transition,
contre-épreuves de persistance/permissions/preuves ; douze trajectoires CLI
avec fournisseur HTTP loopback en `json_patch` et `tooled` : correction réelle,
seconde erreur, HTTP 500, option absente, plafond workflow et plafond d'envois.
Les parcours historiques et les tests du lot 20b1 restent obligatoires.

```bash
bash scripts/test_campaigns.sh
```

## Limites et provenance de construction

Aucune réparation universelle multi-modules, redistribution de budget,
réconciliation d'issue inconnue, génération de nouveaux tests ou récupération
des traces manquantes de la campagne 19 n'est revendiquée. Le contrôle des
copies n'est pas une sandbox système. Une empreinte n'est pas une signature.
L'isolation des pannes de campagne par cible reste un chantier distinct.

Le poste d'édition ne dispose pas de compilateur Nim ni de clone réseau.
Un atelier GitHub Actions temporaire, isolé de main, applique des remplacements
exactement ancrés à cette base et compile le candidat propre avec les pins du
dépôt. Ses fichiers d'assemblage et son workflow ne font pas partie du candidat
final ; la CI normale de la PR reste obligatoire et inchangée. Aucun résultat
natif local n'est revendiqué. Les résultats réellement obtenus, leurs SHA et
leurs limites doivent être lus dans la PR, pas déduits de ce document.

Aucun fournisseur réel ni campagne payante lancé ; SDK, catalogue, dépendances,
oracles historiques et plafonds existants inchangés. Aucune fusion automatique.
