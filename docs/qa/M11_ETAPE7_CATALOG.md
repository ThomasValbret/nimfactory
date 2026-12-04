# M11 Étape 7 — Catalogue produit & spécialiste

Date : 2026-12-04  
Base main : `83b9618871510e64898736846bea4d854923d966` (merge #45)  
Branche : `cursor/m11-etape7-catalog-specialist-4028`  
Pins : NimAgent `2c8972af…` / nimgraph `ea802b77…` · Nim 2.4.2  
Offline uniquement (0 €).

## Périmètre réalisé

### 7.1 Comparaison A/B/C honnête
- `compare_tracks` vérifie les plafonds (`budget_ceiling_microusd`) — plus de `sameCeiling=true` aveugle.
- Résolution store via `run_id` / `command_id` (`catalog_compare.enrichTrackFromStore`).
- Statuts discriminants : `ok` | `missing_id` | `no_final_proof` | `non_comparable_budget`.
- Coûts / envois : `send_ids` durables (pas de fusion par seul tuple tokens/coût/modèle).
- `strategy_gain_claimed` refusé sans spécialiste + fournisseur réel (`strategy_gain_refused` dans notes).
- Verdict `compared_non_comparable` lorsque les plafonds divergent ; pistes défavorables conservées.

### 7.2 Promotion serveur + briefing
- Promotion depuis copie **immuable** enregistrée dans `qualifiedExecution.evaluated_improvements`.
- Refus si holdout absent, autorisation manquante, ou empreinte altérée.
- Empreinte client optionnelle uniquement ; l’intégrité vient du serveur (`server_immutable`).
- Conventions actives = `active` **et** `proof` non vide ; invalidation les retire du briefing.
- `buildImplementContext` injecte `renderCatalogBriefing` ; invalidées absentes du prompt.

## Tableau tests

| ID | Scénario | Résultat |
| :--- | :--- | :--- |
| E7-1 | plafonds divergents / send_ids / missing id / strategy refuse | VERT |
| E7-2 | holdout/auth/tamper refuse ; promote server_immutable | VERT |
| E7-3 | invalidate → absent du briefing / userPrompt | VERT |
| D2 (régression) | compare + promote Lot D | VERT |

## Commandes

```bash
export PATH=/root/.nimble/nimbinaries/nim-2.4.2/bin:$PATH
nim c -r --path:src --path:vendor/NimAgentLibrary/src --path:vendor/nimgraph/src \
  tests/project/test_m11_etape7_catalog.nim
nim c -r --path:src --path:vendor/NimAgentLibrary/src --path:vendor/nimgraph/src \
  tests/project/test_m10_lotd_product_catalog.nim
```

## Limites restantes
- Campagne A/B/C fournisseur réel + holdout croisé : non qualifiée ici (offline).
- Mesure de gain de stratégie appariée (cas gardés + provider autorisé) : hors budget de ce run.
- Chromium / HTTP trace du prompt spécialiste : non exercé ; preuve via `userPrompt` moteur.
