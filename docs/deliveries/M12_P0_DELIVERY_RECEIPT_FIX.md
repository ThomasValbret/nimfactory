# M12 P0.3 — Correctif reçu public

Run 47388845338 rouge uniquement sur E2E-T1-FA1-002 : 38 PASS, 1 FAIL au tier 1 ; tous les autres shards verts. Messages : destination proof absent; destination mismatch. Le verdict delivered_local, la présence de synth.py dans cwd et son oracle indépendant passent. Cause : buildGenericReceipt filtre les nouveaux champs du rapport moteur.

Correction : propager les champs de livraison, plafonds, comptage et candidats via le reçu générique ; projection identique pour les commandes produit. Rejeu historique : ne pas confondre destination et preuve du candidat, conserver le reçu historique et distinguer current_destination_verified. Contre-épreuve unitaire de transmission et de dérive, assertions CLI renforcées sans en retirer. CI inchangée, pas de qualification locale Nim ni d'appel fournisseur réel. Nouveau run à vérifier.
