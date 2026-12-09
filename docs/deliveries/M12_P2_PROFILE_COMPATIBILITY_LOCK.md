# M12 P2.1f.5 — Verrou de compatibilité des profils

Base 1942f7c4fc0ff8ee73caf737d9782842ccd19d68 (#69 fusionnée). CI PR #69 48210052439 réussie ; offline-profiles post-fusion 48213488619 réussi, autres jobs en cours au contrôle.

## Contrat et séparation des autorités

Le catalogue décrit les enveloppes ; l'admission contrôle les capacités et limites ; le rapport qualification décrit ce qui a été exécuté. Aucun booléen dans un reçu ne confère une homologation. Nouveau vérificateur indépendant du script producteur, en Python stdlib (outillage CI existant). Il relit les quatre binaires, les logs de compilation et d'exécution, les huit témoins natifs/HTTP et les témoins supplémentaires. Il vérifie leurs SHA-256, les identités exactes, le catalogue canonique, les compositions, limites et observations, les 23 entrées du rapport, le checkout git propre, les deux pins réellement présents et propres, le compilateur, les options et les sources de campagne. Il produit compatibility-lock.json seulement après vérification ; aucune signature ni preuve de revue P8 indépendante n'est alléguée.

Mode normal : candidat non homologué, comportement actuel préservé. Mode strict opt-in au build via -d:nimfactoryProfileEvidence=build/agent-profile-qualification : vérification avant compilation avec le vérificateur, puis reçu embarqué, pas besoin de Git ou Python à l'exécution. Les dérogations nimagentSrc/nimgraphSrc sont interdites dans ce mode. Contrôle avant admission native et directe, donc avant effets de ces routes ; forme exacte du témoin (capacités, effets, limites, sémantique), identifiants instance/mandat/scope variables sous les contrôles existants. Un profil non testé, une forme plus large ou même simplement différente est refusée, sans fallback. Les options qualifiées par contre-épreuve mais absentes du témoin principal ne sont pas assimilées à une composition universellement éprouvée.

## Reproduction

CI offline-profiles : python3 scripts/qualify_agent_profiles.py, puis python3 scripts/verify_profile_lock.py --self-test, puis compile/exécute tests/qualification/test_profile_lock_v1.nim avec le define strict. Les neuf mutations (promotion, SHA, pin, log, binaire, profil supprimé/dupliqué, preuve budget absente, enveloppe altérée) doivent être refusées. Tests Nim : huit formes, mauvais catalogue/profil/version/limite, route directe réelle d'admission. Artéfact JSON conservé avec rapport et logs ; les binaires restent locaux au job. Compilation locale Nim non effectuée.

## Réserves

Ce verrou est une preuve de compatibilité offline, pas une signature de release, pas un certificat d'intégrité contre un acteur qui contrôle le checkout et fabrique tous les artefacts, pas une garantie du compilateur réellement choisi hors commande CI, pas une couverture des anciens appels BrokerPort non profilés. Les builds ordinaires demeurent candidats ; activation par défaut, qualification des compositions de production réelles et distribution/rollback relèvent de P2.1f.6 et revue P8. Le contrôle strict peut refuser des configurations légitimes mais non observées, y compris les limites de production actuelles. Aucun appel fournisseur réel, aucune migration SDK ou fusion.

Relecture du contrat : agent-composition/1.0 ne porte pas de champ contract ; la version contractuelle est vérifiée sur le profil et les champs de composition sont contrôlés exactement. Les sources non suivies dans les répertoires de compilation sont refusées. Test strict des points d’admission directe et native ajouté (résolution de capacités synthétique pour le test natif, pas un deuxième appel modèle).

## Correctif CI du 9 décembre 2026

Run 48214223616, job 147997993496 : PROFILE_CAMPAIGN_OK witnesses=8 catalogue_entries=23, PROFILE_LOCK_NEGATIVE_OK cases=9, PROFILE_LOCK_OK profiles=8. Échec uniquement à la compilation stricte : gorgeEx résout le chemin relatif depuis src/nimfactory/agents et le rapport n’y existe pas. Le vérificateur interprète désormais tout chemin relatif par rapport à ROOT (les chemins absolus restent acceptés). Contre-épreuve CI : exécuter le vérificateur depuis le répertoire du module avec le même chemin relatif, comparer byte à byte le verrou au verrou produit depuis la racine, puis exécuter le test Nim strict existant. Aucun assouplissement de contrôle. Qualification du correctif à obtenir.
