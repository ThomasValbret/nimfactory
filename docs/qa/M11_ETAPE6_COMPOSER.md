# M11 Étape 6 — Composeur de workflows & édition candidat

Date : 2026-12-03  
Base main : `c0a6f16c834006a6fba16ac6b232b644808fba1b` (merge #44)  
Branche : `cursor/m11-etape6-composer-ide-4028`  
Pins : NimAgent `2c8972af…` / nimgraph `ea802b77…` · Nim 2.4.2  
Offline uniquement (0 €).

## Périmètre réalisé

### 6.1 Auteur de workflows
- Commandes `save_workflow_draft` / `publish_workflow_draft` (CLI + envelope + Studio).
- Validation : kinds typés, dépendances, cycles, arêtes illégales (decision→upstream, verify→prep), join sans amont, **writers non séquencés bloqués**.
- Brouillon durable `workflow_draft` (révision + invalid_edges) ; refuse `stale_draft` / `stale_plan_version`.
- Publication → `typed_recipe` moteur ; suite via `publish_revision` existant.
- Studio : panneau composeur (JSON + valider/publier).

### 6.2 IDE de projet
- Commande `edit_candidate_file` : écriture versionnée sur l’arbre candidat.
- Contrôle `base_tree_hash` + `expected_plan_version` ; sceau `user_edited` ; invalidation preuve / re-inspect.
- Studio Code : formulaire chemin + contenu → effet moteur.

## Tableau tests

| ID | Scénario | Résultat |
| :--- | :--- | :--- |
| E6-EDGE | arête illégale / writers parallèles refusés | VERT |
| E6-JOIN | branche parallèle lecture + join → save/publish | VERT |
| E6-STALE | brouillon concurrent stale_draft | VERT |
| E6-EDIT | édition candidat + hash mismatch / invalidation | VERT |

## Commandes

```bash
export PATH=/root/.nimble/nimbinaries/nim-2.4.2/bin:$PATH
nim e scripts/build_studio.nims
nim c -r --path:src --path:vendor/NimAgentLibrary/src --path:vendor/nimgraph/src \
  tests/project/test_m11_etape6_composer.nim
```

## Limites restantes
- Composeur UI graphique (drag nodes) non livré — JSON draft + validation moteur.
- Concurrence d’écriture réelle (candidats isolés + merge) hors périmètre ; séquencement obligatoire.
- Preview service / journal build / LSP / GitHub connector reportés.
- Chromium composeur : non exercé (offline engine + Studio source).
- Étape 7 catalogue A/B/C hors périmètre.
