# Décision — Propriétaire des baux et époques (M7 lot 2)

Date : 2026-12-01

## Contexte

Deux mécanismes coexistent :

1. **nimfactory `nf_leases`** (M2 / F-07) : baux SQLite TTL + époque pour les étapes de mission (`ActivationKey` = mission/plan/step/branch), avec `heartbeat`, `owner`, `AttemptOutcome`, et vérification d'époque dans la même transaction que `commitProjectState`.
2. **nimgraph C2 `LeaseStore`** : baux d'activation DAG (`ActivationId` = run/node/branch/attempt), API `acquire` / `release` / `read`, TTL fixé à l'acquisition, **sans heartbeat**, sans `owner` ni outcome métier.

Le défaut de la PR #5 (deux `project step` concurrents atteignant le fournisseur) a été corrigé par `nf_leases` + escrime d'époque transactionnelle.

## Options

| Option | Description |
| :--- | :--- |
| A | Supprimer `nf_leases` et consommer uniquement `LeaseStore` nimgraph via adaptateur |
| B | Conserver `nf_leases` pour les étapes projet ; consommer `LeaseStore` nimgraph pour les activations DAG |

## Choix

**Option B.**

## Justification (devant le défaut PR #5)

1. **Heartbeat obligatoire** : le pipeline projet appelle `store.heartbeat` pendant les envois modèle / outils (TTL 120 s). `LeaseStore` nimgraph n'expose pas de renouvellement ; une bascule pure rouvrirait l'expiration sous charge et la double attribution après TTL.
2. **Transaction unique** : `commitProjectState` vérifie l'époque du bail dans le même `BEGIN IMMEDIATE` que l'écriture d'état. Un `LeaseStore` fichier/CAS séparé introduit une fenêtre TOCTOU entre lecture du bail et commit — exactement la classe de course que M2 a fermée.
3. **Champs d'audit** : `owner` et `AttemptOutcome` (succeeded/failed/unknown/released) alimentent les événements `lease.*` ; absents du `Lease` nimgraph.
4. **Périmètre distinct** : les baux nimgraph restent le propriétaire pour les activations DAG. L'adaptateur exécuteur installe désormais explicitement un `LeaseStore` (mémoire par défaut) via `lease_bridge`, au lieu de s'en remettre au seul défaut interne du runtime.

## Impact mesuré

- Code **conservé** : schéma `nf_leases`, `SqliteRunStore`/`MemoryRunStore` acquire/heartbeat/release (~350 LOC métier).
- Code **ajouté** : `adapters/nimgraph/lease_bridge.nim` + câblage `NimgraphExecutorAdapter.leaseStore` (~40 LOC).
- Code **non recopié** : aucune réimplémentation locale de `LeaseStore` pour les DAG.
