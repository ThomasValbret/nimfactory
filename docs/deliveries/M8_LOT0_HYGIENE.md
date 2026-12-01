# Livraison M8 Lot 0 — Hygiène dépôt public

Date : 2026-12-01  
Branche : `cursor/m8-lot0-hygiene`  
Base : `main` `251955d`

## Périmètre

- Réécriture de `README.md` : intention produit, pins `SOURCE_REVISION`
  (`NimAgentLibrary` `v0.3.0` / `2c8972af…`, `nimgraph` `v0.2.2` / `ea802b77…`),
  build/test via `nimble` sans chemins `/opt` privés, état M7 + lien
  `docs/deliveries/M7_TRANSFER.md`.
- Ajout de `LICENSE` (texte MIT proposé). **Décision propriétaire requise**
  avant merge : MIT recommandé vs Apache-2.0 (champ actuel de
  `nimfactory.nimble`). Dépendances vendor inchangées ; NimAgent source privée
  provisoire notée dans le README / la PR.
- Pas de tag.

## Hors périmètre

- Aucune modification sous `vendor/`.
- Aucun changement de pin, de code moteur, ni de CI.

## Vérification

Lot documentaire. La CI hors ligne du dépôt reste la preuve de non-régression
sur la branche ; aucun secret ajouté.
