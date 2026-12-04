# M12 P0 — Livraison locale : delta et rollback

Base : 48f41b43a11adcdf3a20b98a17dfc5c4dcf3b698. Mandat : audit M11 du 4 décembre 2026. Lot 1.

- Diff autorisé uniquement, contrôles de préimages et de chemins, refus des liens symboliques.
- Git : index initial vide, branche existante divergente refusée, add avec chemins littéraux et commit --only ; aucun reset forcé de branche.
- Préimages du delta sous le répertoire Git, hors arbre servi ; rollback inverse du delta, refus si HEAD/branche/chemin a changé, refus des anciens reçus sans préimage versionnée. Révision restaurée à vérifier, pas de nouveau sceau accepté.
- Récupération compensatoire best effort si erreur avant commit, préimage conservée.

## Qualification

Contre-épreuves ajoutées à tests/project/test_m11_etape2_delivery.nim, déjà exécuté par CI : modification hors delta, fichier utilisateur non suivi, rollback première livraison et fichier créé après livraison, suppression concurrente, index utilisateur pré-stagé, conflit au rollback, branche divergente et échec de commit par hook. Aucune assertion précédente retirée.

Compilation locale indisponible (Nim absent et accès réseau bloqué). CI GitHub requise ; pas de claim PASS avant résultat. Aucun appel fournisseur. Empreinte du binaire à relever lors de la qualification.

Limites : pas de transaction distribuée FS/Git/SQLite après kill -9 ; compensation best effort, pas de garantie contre un processus externe concurrent malveillant. Branche créée peut subsister après échec. La base du diff est encore l'inspection de cwd, pas nécessairement la base immuable du codeur ; lot candidat suivant. Vérification finale sur destination et état delivery_pending à traiter dans lot suivant. Les anciennes livraisons ne sont pas automatiquement migrées : rollback refusé plutôt que destructeur.
