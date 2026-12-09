# M12-R0a — Capture privée des échanges et journaux natifs

Base moteur b2235d581dfefaf0e025c7ee340ddc71674bb936, après #70. Restitution experimental 08208df (20 SQLite, faux done L17-B1). SDK inchangé : 7c8ce9233034fec7aa9743d30cd2a341a764c23a. Aucun appel payant, pas de fusion.

## Activer pour les prochains essais (CLI / Studio)

```bash
umask 077
export NIMFACTORY_PRIVATE_TRACE_DIR="$(mktemp -d /tmp/nf-private-traces-XXXXXXXX)"
chmod 700 "$NIMFACTORY_PRIVATE_TRACE_DIR"
# Lancer la CLI ou le serveur Studio depuis ce même environnement,
# avec un répertoire dédié à cette campagne.
```

Désactiver avec unset NIMFACTORY_PRIVATE_TRACE_DIR. Racine absolue existante, non-symlink, 0700 sur POSIX ; fichiers 0600. Choisir une racine hors des arbres candidats et worktrees, sous contrôle de l'opérateur, non partagée avec les agents. Ne pas mettre cette racine dans un dépôt ni la publier automatiquement. Le mode privé contient potentiellement du code, des données et des secrets dans les prompts/résultats d'outils. Seul le secret fournisseur actif est remplacé s'il est retrouvé dans les corps du broker ; aucun header, URL ou clé de configuration n'est enregistré par la capture. Ce n'est pas une garantie d'expurgation exhaustive. Les journaux natifs demFull restent sensibles. L'export est une copie explicitement contrôlée par l'opérateur, pas un push automatique. Le mode normal ne crée aucun fichier.

## Sources et corrélations

- broker-*/intent.json : intention **logique** avant appel SDK, messages structurés, prompts, schémas outils, paramètres demandés, provider/model, Factory attemptId, budgetScope, directComposition, traceAgentId. Absence de completion = tentative non réconciliée, pas preuve de POST.
- broker-*/exchanges.jsonl : ExchangeCaptureStore existant du SDK, hook setProviderExchangeCapture ; corps HTTP réellement transmis et réponse brute disponible, code HTTP, ID transport (peut être vide si le SDK n'en a pas produit), sent/unknown ; runId = Factory attemptId, sessionId = traceAgentId. Les corps restent exacts sauf remplacement du secret actif.
- broker-*/completion.json : état du broker et compte de captures, erreur de capture, coût et tokens déjà remontés par le broker. Ne remplace pas le ledger. capture_status=captured ne garantit pas exhaustivité ; une absence de capture ne prouve pas une absence d'envoi.
- agent-*/agent.json, journal.jsonl, context.json, capabilities.json, completion.json : journal SDK demFull via newJsonlSink, manifeste final, reçu d'admission, résultat et correlation trace_agent_id avec chaque invocation native. Les décisions du plan et reçus du RunStore restent les sources métier. Aucun contenu de diagnostic dans le prompt.
- Les refus avant admission sont dans les reçus habituels ; ils ne sont pas présentés comme des échanges transport.

## Tests

Banc HTTP existant tests/service/test_broker_gemini_pricing.nim : capture désactivée, vraie requête locale profilée identique octet à octet à celle du serveur, réponse brute/code/identité, coût inchangé, permissions, refus profil sans POST/capture, 429 capturé sans retry supplémentaire, réponse 401 contenant clé synthétique expurgée, scopes différents, racine invalide refuse avant POST. Banc natif tests/qualification/test_native_profiles_v1.nim : journal SDK demFull réellement produit pendant codeur edit, événements outils, manifeste final, correlation de tous les BrokerRequest, nombre d'appels inchangé. Les deux tests sont déjà inclus dans offline-profiles ; ni profils, ni oracles, ni assertions précédentes modifiés.

## Limites / suite R0b

Pas de nouveau runtime de journal ni de second BudgetLedger. Le hook du SDK intervient après réponse ou exception, donc un SIGKILL peut laisser seulement l'intention logique, non le corps physique. Les réponses partielles peuvent manquer. Le hook est thread-local ; cette tranche interdit la réentrance du broker sur le même thread pendant capture, ne qualifie pas des agents concurrents asynchrones. Le sink natif est best effort et son exhaustivité n'est pas garantie. Les dossiers séparés par appel bornent la corrélation sans garantir une réconciliation complète projet/command_id/step_id pour toutes routes historiques. Pas de fsync/transaction crash-proof des fichiers de diagnostic, de quotas/rotation/chiffrement intégrés, ni de capture universelle de tous les backends : à qualifier et durcir en R0b (SDK pre-send/identités transport, erreurs d'écriture et timeout/crash, export corrélé, multi-fournisseurs). Aucun accès aux pensées cachées : seulement ce que le fournisseur renvoie. Les sources sont écrites mais compilation Nim et CI non encore vérifiées ; ne pas relancer de campagne live avant CI et revue. R1 contrat objectif ensuite.

## Correctif CI — synchronisation du sink natif

Run 48286063579, job 148241098258 : 10/12 jobs verts ; seuls offline-profiles et son agrégateur échouent. Le témoin NF_PRIVATE_HTTP_TRACE_OK et les témoins directs/planification passent. Le banc natif échoue sur journal.len > 0. Cause identifiée dans NimAgentLibrary épinglé (core/private/execution_entrypoints.nim:57, core/runtime.nim:487–511) : executeResult appelle syncTracerConfig, qui remplace le chemin de tout JsonlJournalSink par config.diagnosticJsonlPath et le désactive si vide. Le builder configure désormais ce chemin immédiatement après attachement du sink demFull existant, sans réactiver le console sink. Le test maintient toutes ses assertions et exige en plus des événements jekRunStarted et jekToolCompleted. Pas de changement SDK, pas de réexport a posteriori masquant un sink inactif. Nouvelle CI nécessaire.
