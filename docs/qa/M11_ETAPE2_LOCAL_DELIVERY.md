# M11 Étape 2 — Aperçu, acceptation et livraison locale

Date : 2026-12-03  
Base main : `bc598684a131728f6c824448badb7fa506a562d1` (merge #40)  
Branche : `cursor/m11-etape2-local-delivery-4028` @ `c1862fd7bc54ec02b83baa5e224ba923ae47e3da`  
Pins : NimAgent `2c8972af…` / nimgraph `ea802b77…` · Nim 2.4.2  
Offline uniquement (0 €).

## Périmètre réalisé

### 2.1 Aperçu = preuve d’exécution
- Prévisualisation **vide** (ni `preview_command` ni `oracle_path`) → `ok=false`, sceau reste `inspected`.
- Identité re-vérifiée avant aperçu, acceptation et livraison (hash mismatch → refus).
- Message CLI explicite : « empty preview remains inspection ».

### 2.2 Delta exact et protection propriétaire
- `detectDeliveryConflicts` refuse avant effet si un fichier recouvert a été modifié par le propriétaire (≠ base et ≠ candidat).
- Suppressions gérées uniquement si liées à une obligation / step (pas les fichiers owner-only).
- Fichier propriétaire et candidat conservés en cas de conflit.

### 2.3 Politique lisible
- `delivery_policy` : `build_and_verify` (défaut) | `deliver_local_on_success`.
- Persisté sur `ProjectDoc`, exposé CLI/Studio (`delivery_policy`, `candidate_only`, `materialized_local`).
- Après clôture `done` + politique `deliver_local_on_success` : chaîne inspect → preview → accept → `deliverLocalTree` vers `cwd`.
- Succès distincts : `done` (candidat+preuve) vs `delivered_local` (matérialisé).
- Mission bloquée / oracle absent → pas d’effet de livraison.

## Tableau tests

| ID | Scénario | Résultat |
| :--- | :--- | :--- |
| E2-EMPTY | preview sans commande/oracle | sceau `inspected` |
| E2-DIV | candidat altéré avant preview | refus |
| E2-CONF | owner edit avant deliver | conflit, fichiers conservés |
| E2-BV | `build_and_verify` après done | pas de matérialisation cwd |
| E2-DL | `deliver_local_on_success` | `hello.txt` dans cwd + oracle PASS |
| E2-BLK | mission blocked | pas d’effet |
| E2-M10D | régression Lot D | VERT |

## Commandes

```bash
export PATH=/root/.nimble/nimbinaries/nim-2.4.2/bin:$PATH
nim c -r --path:src --path:vendor/NimAgentLibrary/src --path:vendor/nimgraph/src \
  tests/project/test_m11_etape2_delivery.nim
nim c -r … tests/project/test_m10_lotd_product_catalog.nim
```

## Limites restantes (→ étape 3+)
- Base immuable distincte de `cwd` pour delta long-terme (snapshot mission) à durcir.
- Studio Chromium clics production pour inspect/preview (composant OK ; preuve UI = étape 5).
- Agents / prompts / budget = étapes 3–4.
