# M12 P0.2 — Correction des régressions E2E et CI plus courte

Run 47376741160 : 12 min 17 (contre 41 min 30), 91 PASS, 7 FAIL, 2 SKIP_REAL_API_DISABLED. Wave B, contrats, foundation, recent verts. Les sept FAIL résultent de l'ancien chemin trees/<step_id> après passage à trees/tree-<hash>.

Studio résout la référence du reçu uniquement sous la racine autorisée et vérifie l'empreinte complète avant de servir un arbre de production. Pas d'alias mutable. Tests E2E utilisent les reçus et conservent les assertions d'existence, d'identité et de corruption. Test unitaire : modification d'un fichier différent de la source demandée.

CI : Wave B divisée en trois groupes disjoints (13+12+3 = 28 tests/scripts), invocation locale sans argument inchangée. Quatre tiers E2E indépendants, strict-binaries et vérification de couverture globale maintenus ; autotest une fois. Check agrégé obligatoire. Compilation CLI/Studio répétée dans chaque tier, coût cumulé runner potentiellement supérieur. Aucun résultat vert annoncé avant CI.
