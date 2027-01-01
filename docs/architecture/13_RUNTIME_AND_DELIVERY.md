# 13 · Exécution et livraison

[Sommaire](README.md) · Aperçu distant, paquet Linux et export

## Quatre destinations distinctes

| Objet | Emplacement | Durée | Autorité |
|---|---|---|---|
| Candidat | Répertoire privé serveur | Tentative et rétention de diagnostic | Exécuteur mandaté |
| Aperçu | Processus Linux isolé et données fictives | Session d’essai | Gestionnaire d’aperçu |
| Livraison qualifiée | Répertoire de destination immuable du serveur | Version conservée | RunStore après Q8 |
| Export | Répertoire choisi sur le poste | Propriété de l’utilisateur | Client avec accord local |

L’application finale fonctionne localement. Un projet conservé sur le serveur ne requiert pas une synchronisation permanente du logiciel exporté. Les réservations réelles de l’utilisateur ne remontent pas automatiquement au serveur.

## Exécuter un programme non fiable

Niveau initial d’hébergement : serveur mono-opérateur, projets isolés, aucun hébergement public. Définir une identité de travail distincte, un espace de montage limité, un répertoire personnel éphémère, une vue en lecture seule de l'outillage fixé, des ressources bornées et un réseau absent par défaut. Les répertoires de clés, le socket de contrôle, le dépôt de référence et les bases d’autres projets sont inaccessibles. Les oracles restent hors de l’espace accessible au développeur.

Le courtier des dépendances prépare en amont les ressources autorisées selon leurs empreintes. Les scripts d’installation ne détiennent pas ses identifiants. Le moteur vérifie l’effet réel des restrictions avant de qualifier le profil. Si un mécanisme est indisponible, signaler la capacité manquante. Pour accueillir des clients mutuellement non fiables, prévoir une qualification d'isolation distincte avant mise en service.

[Bubblewrap](https://github.com/containers/bubblewrap) fournit des mécanismes dont la politique doit être définie par l’hôte. Associer les bornes CPU, mémoire et processus à [cgroup v2](https://docs.kernel.org/admin-guide/cgroup-v2.html) lorsqu’il est disponible et délégué. Les délais et la collecte des processus enfants restent obligatoires.

## Aperçu distant natif

1. Créer sur le serveur une session d’affichage Xvfb par aperçu, un bus de session privé, un répertoire de données d’essai et un identifiant lié au candidat. Aucun accès à l’affichage personnel du serveur.
2. Pour l’automatisation, un pilote de test séparé interagit par les éléments accessibles et capture l’image. Pour l'utilisateur, un adaptateur de visualisation VNC sur la boucle locale du serveur est relayé par le canal SSH. Utiliser un secret éphémère de session et limiter les droits au projet. Ne pas exposer de port public.
3. Le Studio ouvre une vue native ou, au premier palier, un visualiseur local explicitement installé. Désactiver transfert de fichiers et presse-papiers par défaut. Afficher la version et le caractère temporaire. Si le visualiseur manque, fournir captures, traces et action de diagnostic. Signaler l’absence d’interaction.
4. Un amendement crée un nouvel aperçu. Relier les commentaires et zones pointées à l'ancienne image. Une session inactive expire après dix minutes par défaut. La fermeture de l'aperçu n'annule pas le projet.

Pour une CLI, exposer les entrées et sorties avec indication des octets et du code de sortie. Pour un service web demandé, utiliser un port privé et un aperçu via tunnel dédié. La publication sur Internet reste hors de la livraison.

## Paquet de référence

Produire `tar.gz` avec `bin/app`, `assets/`, `src/`, le manifeste de construction, les fichiers de projet nécessaires à la reconstruction, `README.md`, les licences et une procédure de migration si nécessaire. Déclarer explicitement l’architecture, l’ABI, les versions minimales et les bibliothèques dynamiques. Un paquet GTK avec prérequis système n’est pas un exécutable autonome universel.

1. Compiler en environnement identifié. Énumérer les chemins relatifs triés, leurs types, les permissions pertinentes, les tailles et les empreintes des contenus. Refuser chemin absolu, traversée, doublon normalisé, fichier spécial ou lien non déclaré. En V1, refuser tous les liens dans le paquet exporté.
2. Produire le manifeste des contenus hors de sa propre entrée, puis l’archive. Stocker l’empreinte de l’archive dans le reçu externe pour éviter une référence circulaire. Épingler les métadonnées de conditionnement reproductibles.
3. Extraire en destination propre sur la cible supportée. Vérifier l’ensemble, lancer avec un répertoire courant différent, couper la connexion au builder, réaliser les parcours requis, fermer puis rouvrir avec le même répertoire de données d’essai. Réobserver le manifeste après les tests.
4. Publier la référence de destination par comparaison de version. Un changement depuis les preuves empêche la clôture. Si la destination et le journal ont divergé pendant une panne, comparer leurs empreintes avant toute nouvelle écriture.
5. Le Studio télécharge vers un fichier temporaire, reprend par position et empreinte, vérifie le reçu authentifié et extrait sans écraser un dossier existant. Un échec conserve la précédente version. L’exécution d’un binaire sur le poste exige une action locale.

### Statuts communiqués

`preview_ready` désigne un aperçu. `done` désigne une livraison validée dans la destination du serveur pour la cible annoncée. `downloaded` indique une copie vérifiée par le poste. `local_verified` exige un lancement et un contrôle observés sur ce poste. Si la mission exige explicitement la preuve sur un poste particulier, son reçu local est une obligation bloquante avant `done`. Produire alors un paquet provisoire transférable, sans conclure avant réception du résultat.

**Régression.** Couper le téléchargement à 60 %, reprendre avec un paquet de même nom mais d’empreinte différente, vérifier le refus. Tester aussi bibliothèque manquante, ressource relative au mauvais dossier, base existante, échec de migration et fichier utilisateur modifié.

---

[← Revue et réparation](12_REVIEW_AND_REPAIR.md) · [Sommaire](README.md) · [Heuristiques calculables →](14_HEURISTICS.md)
