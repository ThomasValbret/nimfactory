# M12 P2 — Architecture de robustesse et intégration SDK

Principe : souple sur la stratégie, stricte sur les invariants. Ne jamais confondre objectif vérifié, réponse modèle, effet confirmé, coût inconnu et capacité non disponible. Une erreur locale n'est pas forcément l'échec de la mission.

## Lots ordonnés

1. P2.1a (ce lot) : fidélité SDK, comptabilité et registre candidat, vérification après arrêt récupérable.
2. P2.1b : qualification du repin SDK 0.5.1 à SHA exact; inventaire des exports et migration adaptateurs, test intégral offline, aucun fallback silencieux vers ancien SDK. Tester outillage, messages, hooks, journal, mémoire, provider, supervision Linux; features facultatives, port métier stable.
3. P2.1c : registre de capacités déclaratives Factory (types d'agent, tools, skills, fournisseurs, modalités, prérequis, scopes, budgets, risques); résolution déterministe de profils, capacités facultatives dégradables vs indispensables bloquantes, provenance des versions, interdiction de permissions auto-élargies; construction dynamique via AgentBuilderPort et SDK, aucun registre parallèle d'outils exécutables.
4. P2.1d : supervision de mission et récupération. Catégories : interruption connue -> reprendre candidat avec hash/checkpoint; plafond -> vérifier progrès, sinon réparation bornée ou décomposition; indisponibilité avant send -> autre binding autorisé ou pause; 429 -> backoff borné et nouvelle réservation seulement si autorisé; réponse perdue -> coût inconnu conservé, réconciliation des effets avant relance; échec d'outil -> diagnostic puis alternative autorisée; refus sécurité -> aucun contournement; erreur test -> réparation isolée, pas de modification oracle; absence de progrès -> changement de stratégie, pas de boucle infinie. Gardes bail/epoch avant chaque effet, preuve de reprise, annulation et contrôle humain.
5. P2.1e : contexte et mémoire SDK, sélection par mandat, fragments référencés, mémoire projet séparée de la mémoire agent/session, admissibilité de souvenirs avec provenance et non-duplication, compaction et budgets mesurés. Reprise avec historique réel si compatible; sinon reprise sémantique explicite, jamais fausse continuité. Skills/MCP et récupération documentaire selon besoin, sans donner tous les outils à tous les agents.
6. P2.2 : orchestration adaptative, sous-plans et agents spécialistes RO, delegation bornée, workers isolés par worktree, branches/merge avec conflits et validation commune. DAG indépendant des rôles et modèles; exécution indépendante si les dépendances le permettent; décisions de replanification et budgets par sous-mission; escalade graduée vers humain lorsque aucune stratégie sûre ne reste. Studio affiche états, coûts, checkpoints, raisons et options réellement disponibles. Qualification missions inédites multifichiers/multilangages, pannes injectées et redémarrage; réel fournisseur uniquement sous enveloppe explicite.

## Matrice de sortie minimale

- Succès agent + checks rouges => réparation/replanification, jamais done.
- Agent suspendu + checks verts => continuer selon preuve et contrat.
- Agent suspendu + checks rouges => conserver candidat, diagnostic, budget restant puis stratégie différente.
- Coût/effet incertain => journal distinct, aucune remise à zéro, pas de répétition automatique d'effet externe.
- Dépendance ou capacité facultative indisponible => dégradation explicite si contrat final maintenu.
- Permission indispensable refusée ou preuve impossible => suspension explicable, action humaine ciblée; ne pas bloquer les branches indépendantes sûres.

Tous les lots réutilisent l'autorité unique BudgetLedger, BrokerPort, RunStore et dispatch SDK. Pas de nouvelle couche de fournisseurs ou de boucle ReAct maison. Tests positifs/négatifs et reçus par PR, pas de fusion avant CI verte.


### P2.1f — contrat consommateur et profils homologués

Décision du 5 décembre : avant P2.2, stabiliser le contrat des capacités et des enveloppes de profils, y compris les extensions futures de délégation, interaction, réflexion, machines/navigateurs, skills et états. Voir `docs/decisions/2026-12-05-agent-contract-v1.md`. P2.1f.1 introduit le contrat pur et ses fixtures ; P2.1f.2–6 doivent encore centraliser, raccorder, homologuer, verrouiller et éprouver les migrations. Aucun changement de pin ni nouvelle dépendance SDK dans le lot 1.


P2.1f.2 : catalogue embarqué de production, recherche exacte des profils et projection candidate des bindings logiques. Voir `docs/deliveries/M12_P2_AGENT_PROFILE_CATALOG.md`. Aucune route candidate n'est un certificat ; P2.1f.3 impose le catalogue aux chemins d'exécution puis P2.1f.4–6 homologuent et verrouillent.


P2.1f.3b : admission des appels directs, planificateur et réviseur sur le BrokerPort existant, catalogue 1.2.0 (trois variantes 1.1.0, définitions historiques préservées). Aucun retry caché dans les appels profilés ; le budget, le résultat métier et la qualification restent séparés. Voir docs/deliveries/M12_P2_DIRECT_PROFILE_ADMISSION.md.


P2.1f.4a : campagne d'homologation hors ligne des huit compositions de production. Nouveau shard CI obligatoire `offline-profiles`, preuves par profil et empreintes de binaire ; aucun certificat universel ni verrou automatique. Voir `docs/deliveries/M12_P2_PROFILE_QUALIFICATION.md`.


P2.1f.4b.1 : plafonds d'instance outils transmis au contrôle natif, correction spécialiste, qualification exacte aux frontières et réponse tardive comptabilisée mais neutralisée. Voir `docs/deliveries/M12_P2_PROFILE_INSTANCE_LIMITS.md`. Les huit témoins initiaux ont passé le shard offline-profiles sur main 47979672109. Pas de promotion universelle.


P2.1f.4b.2 : réception des résultats plan/revise, delta strictement référentiel, garde d'estimation du contexte réellement présenté au BrokerPort. Voir `docs/deliveries/M12_P2_PROFILE_PLAN_RESULTS_CONTEXT.md`. P2.1f.4b.1 validé sur main (48133409623, 12/12).

P2.1f.4b.3a : plafond monétaire du spécialiste sur un sous-scope individuel du ledger existant ; conservation des plafonds parents ; coût excédentaire conservé et réponse neutralisée. Voir docs/deliveries/M12_P2_PROFILE_SPECIALIST_BUDGET.md. Qualification CI requise. Effets déjà engagés, combinaisons facultatives et variantes métier restent ouverts avant le verrou.

P2.1f.4b.3b : témoins commande engagée dépassant échéance (non préemptive), effet indéterminé même avec delta, contexte facultatif réellement transmis et dégradation explicite, variantes de révision hybride/legacy avec références de preuve strictes ; collecte obligatoire des preuves monétaires #68. Voir docs/deliveries/M12_P2_PROFILE_RESIDUAL_QUALIFICATION.md. Pas de promotion universelle ; le verrou doit lier des preuves et des limites, pas un certificat de confinement.

P2.1f.5 : vérification indépendante des preuves hors ligne et verrou de compatibilité embarqué opt-in au build (forme exacte observée, SDK/arbre/compilateur/config/campagne/artefacts liés). Mode candidat conservé sans revendication d’homologation ; mode strict refuse les compositions non éprouvées, sans fallback. Voir docs/deliveries/M12_P2_PROFILE_COMPATIBILITY_LOCK.md. P2.1f.6 : migration, revue indépendante, retour arrière et stratégie de distribution/activation.
