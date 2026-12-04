# CI M12 — Qualification parallèle, sans suppression de couverture

Référence : PR #47, run 47367388436. Temps total 41 min 30 s, job offline-suites 41 min 09 s. Wave B M1 729 s, E2E 639 s, F0 99 s, Wave A 158 s, build CLI/Studio/E2E 111 s. Attente du runner principal 21 s.

Quatre jobs indépendants (foundation, wave-b, recent, e2e), fail-fast false ; check agrégé offline-suites inchangé de nom et obligatoire sur tous les shards. Aucun test distinct retiré. Suppression des invocations explicitement dupliquées par scripts/test_wave_b_m1.sh :
- M7 truncation / identical-noop vectors: tests/project/test_truncation_noop_recovery.nim
- M8 Lot B supervisor vectors: tests/project/test_supervisor.nim
- M8 Lot C step sizing vectors: tests/project/test_step_sizing.nim
- M9 Lot 1 closure + Studio vectors: tests/project/test_m9_lot1_closure.nim, tests/studio/test_m9_lot1_studio.nim
- M10 Lot A delivery + Studio vectors: tests/project/test_m10_lota_delivery.nim, tests/studio/test_m10_lota_studio.nim
- M9 Lot 2 tooled coder vectors: tests/project/test_m9_lot2_tooled_coder.nim, tests/service/test_agent_builder_safety.nim
- M10 Lot B tooled coder (B1+B2+B3): tests/project/test_m10_lotb_tooled_coder.nim
- M10 Lot C typed workflow public path: tests/project/test_m10_lotc_typed_workflow.nim, tests/studio/test_m10_lotc_studio.nim
- collectControls nil attempt (SIGSEGV regression): tests/project/test_collect_controls_nil_attempt.nim
- M11 étape 1 checks / prep proofs: tests/project/test_m11_etape1_checks.nim
- M10 Lot D product catalog (D1+D2): tests/project/test_m10_lotd_product_catalog.nim, tests/studio/test_m10_lotd_studio.nim
- M9 Lot 3 typed recipe vectors: tests/project/test_m9_lot3_typed_recipe.nim
- M9 Lot 4 race receipt + Qual A/B/C: tests/project/test_m9_lot4_race_improve.nim

Le script Wave B reste inchangé et conserve ses 25 fichiers de tests et trois scripts de régression. Le job E2E conserve compilation, autotest, verify-coverage, strict-binaries et 4 niveaux. Aucun accès modèle réel. Le job contracts-purity reste indépendant.

Le temps mural théorique devient le maximum des shards et non leur somme ; cible indicative 13–17 minutes, à mesurer sur le premier run. Coût runner cumulé pas nécessairement réduit dans la même proportion. Pas de cache binaire à clé faible, ni de suppression de couverture pour gagner du temps. Si la capacité runners limite la concurrence, le bénéfice sera inférieur. 
