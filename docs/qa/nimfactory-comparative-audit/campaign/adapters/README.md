# Adaptateurs et frontières du banc

Les programmes du banc résident à la racine de campaign pour pouvoir être lancés séparément sans installation Python.

- [core.py](../core.py) lance les processus et observe les arbres, les fichiers et les contrôles de NimFactory 2. [offline.py](../offline.py) prépare le rejeu injecté. [live.py](../live.py) pilote aussi le courtier natif.
- [gateway.py](../gateway.py) appelle la commande projet de main, distingue le serveur simulé du relais réel et maintient le registre indépendant des deux branches. [providers.py](../providers.py) limite les routes et charge l'identifiant du seul compte requis.
- [faults.py](../faults.py) et [publish.py](../publish.py) produisent deux copies instrumentées de NF2. Aucune des deux ne sert à la comparaison payante.
- [versions.py](../versions.py), [versions_main.py](../versions_main.py) et [versions_git.py](../versions_git.py) couvrent les destinations de livraison. [studio.sh](../studio.sh) isole les interactions. Les contrôles du logiciel produit restent hors des arbres des candidats.

Les révisions et variantes sont identifiées dans [le manifeste](../../manifest.json). Les commandes complètes figurent dans [le protocole](../../REPRODUCTION.md).
