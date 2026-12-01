# Décision — Frontières de reprise (M7 lot 2)

Date : 2026-12-01

## Contexte

Trois couches peuvent « reprendre » un travail interrompu. Sans frontière explicite, une même action risque un double rejeu (double dépense, double effet).

## Choix (frontière confirmée)

| Couche | Portée de reprise | Ce qu'elle rejoue | Ce qu'elle ne rejoue pas |
| :--- | :--- | :--- | :--- |
| **NimAgent** | Intra-session | Messages / outils de la session agent durable (hooks session SDK) | Étapes de mission factory ; activations DAG déjà commités |
| **nimgraph** | Inter-activations | Activations non validées d'un graphe via checkpoint/`resumeFrom` + escrime d'époque C2 | Étapes projet `project step` ; réservations budget déjà settled |
| **nimfactory** | Inter-étapes | Étapes de plan (`ssReady`/`ssRunning` → reprise bail + `command_id` idempotent) | Boucle outil interne d'un agent déjà settled ; activations DAG d'un autre run_id |

## Règle anti-double-rejeu

1. Toute commande mutante factory porte un `command_id` ; le `RunStore` renvoie le reçu d'origine.
2. Une activation DAG ne publie que si l'époque du bail nimgraph est fraîche.
3. Un envoi modèle factory passe par `BudgetLedger.reserve` → send → `settle`/`markUnknown` ; un rejeu de `command_id` ne rappelle pas `reserve`.
4. Aucun adaptateur ne branche la reprise NimAgent sur `resumeGraph` ni l'inverse.

## Impact mesuré

- Documentation seule + assertions de non-recopie (pas de second journal de reprise dans `src/`).
- Aucune suppression de code de reprise existant ; périmètres déjà séparés dans `runtime/executor` (graphe) vs `project/pipeline` (étapes).
