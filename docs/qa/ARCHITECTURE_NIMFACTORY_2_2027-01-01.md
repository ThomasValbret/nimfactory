# Reçu de conception · NimFactory 2

**Périmètre du 1er janvier 2027.** [Dossier de conception](../architecture/README.md) de la branche locale `architecture/builder-universel` à partir du commit racine vide `33c792c6d0a58d1ae8460c35f6bef9a46f62bcfb`. Référence historique `10a1b48c9404950ad531e198e226d9785a709b24`. Le SHA racine identifie la base de travail et n’inclut pas les ajouts locaux.

## Résultats

- Contrôle initial de présence en échec avant rédaction du dossier.
- 23 chapitres et 42 missions sur 14 phases. Markdown, exemples Nim, SQL et JSON, données historiques de contrôle et script de vérification hors ligne.
- Vérification sur Linux x86-64, Nim 2.4.2. Les contrats et les deux variantes N01 ont compilé. Cinq entrées correctes acceptées et cinq sorties avec LF indésirable refusées. Test de concurrence du modèle SQL réduit réussi avec deux connexions et une seule réservation.
- Navigation HTML vérifiée dans Chromium hors ligne, y compris les liens internes, la recherche, la lecture continue, les trois diagrammes et l’affichage étroit.
- Les [commandes et résultats attendus](../architecture/annexes/verification.md) permettent de rejouer les contrôles des exemples. Aucun envoi à un fournisseur, aucun changement de pin, de code du moteur ou de test historique.

## Empreintes du premier contrôle de compilation

Les trois empreintes SHA-256 ci-dessous concernent exclusivement des binaires d’exemple, compilés avec `nim c -d:release`. La variante fautive ajoute `-d:mutationLf`.

| Exemple | Empreinte |
|---|---|
| Contrats | `dd68a3d83a532f8c1111bbcfac35fcb768d7ebcb9e7bcb7bc12015f60d776b35` |
| N01 | `dca273ea0f3430dc23c8d105af28b97e3205cc3fb352b8d69aa44b27c0aea5fa` |
| N01 avec LF | `dd722d99daf980fe57e214d95a2d2be8809b6e2efe4074abb93256459b840106` |

La [suite historique et ses limites](AUDIT_ARCHITECTURE_NIMFACTORY_2027-01-01.md) relèvent de la révision auditée. Cette branche documentaire ne contient pas les binaires ni les suites de construction de cette révision. La qualification du futur produit, des adaptateurs GTK, des contrôles de confinement, des scénarios de panne et des coûts complets reste à réaliser. Ce reçu ne constitue pas une revue indépendante de l’implémentation.
