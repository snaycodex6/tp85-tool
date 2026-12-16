# Règle de publication de TP85 Tool

Chaque modification livrée du projet doit donner lieu à une **nouvelle release GitHub publique pour macOS et Windows**, sauf consigne explicite contraire de l’utilisateur. Regrouper les changements d’une même intervention dans une seule version.

1. Consulter la dernière release, les tags et l’état local. Incrémenter la version `MAJEURE.MINEURE.CORRECTIF` dans `Sources/Info.plist` ainsi que le numéro de build `CFBundleVersion`. Utiliser la même version dans les deux applications, les archives, le tag et les notes. Ne jamais réutiliser une version publiée.
2. Ajouter en tête de `CHANGELOG.md` une section datée en français. Détailler les fonctionnalités, les corrections, leurs effets sur chaque plateforme, les vérifications réalisées et les limites connues. Reporter cette section dans la release.
3. Tester le moteur, le réseau et l’interface. Compiler **les deux applications directement depuis le Mac**, y compris Windows x64 par compilation croisée. Ne pas déléguer les builds à un runner Windows. Ne jamais écrire sur une imprimante réelle pendant les tests sans accord explicite.
4. Contrôler les fichiers publics. Exclure les sauvegardes, secrets, données de périphériques et sorties de compilation. Valider les changements et publier le commit sur `main`.
5. Utiliser `./scripts/release.sh` sur ce commit propre. La release `vX.Y.Z` doit contenir les deux archives vérifiées et `SHA256SUMS.txt`. En cas d’échec, conserver le brouillon pour reprise. Ne pas publier une seule plateforme.
6. Vérifier le tag, les notes et les téléchargements publics. Fournir les liens vers la release et les deux fichiers. Signaler toute vérification impossible.
