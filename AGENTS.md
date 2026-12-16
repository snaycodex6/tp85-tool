# Règle de publication de TP85 Tool

Pour chaque intervention livrée, publier **deux nouvelles releases GitHub publiques, une pour macOS et une pour Windows**, sauf consigne explicite contraire de l’utilisateur. Regrouper les changements de l’intervention dans une même version, sur un même commit.

1. Consulter les releases, les tags et l’état local. Incrémenter `CFBundleShortVersionString` au format `X.Y.Z` et le numéro de build `CFBundleVersion` dans `Sources/Info.plist`. Ne jamais remplacer de version publiée. Les deux applications, les archives et les notes partagent la même version.
2. Ajouter en tête de `CHANGELOG.md` une section datée en français. Détailler les fonctionnalités, les corrections, leurs effets sur chaque plateforme, les vérifications réalisées et les limites connues. Reporter cette section sur les deux pages et mettre à jour les liens du `README.md`.
3. Tester les moteurs, le réseau, la CLI et les interfaces. Pour le partage Wi-Fi, utiliser exclusivement des profils simulés. Ne jamais écrire sur une imprimante réelle pendant les tests sans accord explicite.
4. Contrôler les fichiers publics. Exclure les sauvegardes, secrets, données de périphériques et sorties de compilation. Valider les changements et publier le commit sur `main`.
5. Après la revue finale, lancer `./scripts/release.sh` depuis ce commit propre pour **recompiler les deux applications sur le Mac**, y compris Windows x64 par compilation croisée. Le contrôle GitHub sur Windows exécute uniquement le binaire déjà produit sur Mac.
6. Préparer les deux brouillons avant toute publication. Utiliser les tags `vX.Y.Z-macos` et `vX.Y.Z-windows`. Chaque page contient son archive, son `SHA256SUMS.txt` et un lien vers l’autre plateforme. Exécuter une seule publication à la fois. Si elle est interrompue, préserver les fichiers de `dist/vX.Y.Z/` et reprendre le même commit sans toucher aux fichiers déjà publics.
7. Vérifier les deux tags, les notes et les téléchargements publics. Fournir les deux liens de release et les liens directs vers les archives. Signaler toute vérification impossible.
