# Journal des versions

## 2.1.0 — 2026-12-16

Première diffusion publique de TP85 Tool pour les deux systèmes. Cette version succède à la version Mac 2.0.

### Windows x64

- Nouvelle application portable pour Windows 10 et 11. Extraire l’archive et lancer `TP85Tool.exe`. Le moteur .NET est inclus. L’interface utilise [Microsoft Edge WebView2 Runtime](https://developer.microsoft.com/microsoft-edge/webview2/).
- Détection des imprimantes USB par le pilote d’impression de Windows, sélection en présence de plusieurs périphériques et contrôle de la session en cas de débranchement.
- Configuration Wi-Fi, recherche des réseaux 2,4 GHz, point d’accès, DHCP ou IP fixe, bascule Ethernet par USB, diagnostic et impression de tickets de test.
- Connexion TCP par adresse IPv4 ou découverte Bonjour. Le contrôle réseau compare le numéro de série à celui de l’imprimante sélectionnée.

### macOS

- Application universelle pour Apple Silicon et Intel à partir de macOS 13. L’ancienne compilation locale exigeait macOS 27 et un Mac Apple Silicon.
- Bibliothèque libusb 1.0.30 recompilée pour les deux architectures. Ses sources et sa licence sont incluses. L’application fonctionne sans Homebrew ni Python.
- Extraire l’archive puis déplacer `TP85 Tool.app` dans Applications.

### Interface et distribution

- Les deux versions partagent la même interface en français. Les messages de connexion et de dépannage s’appliquent aux deux systèmes.
- Deux relectures concordantes sont nécessaires après l’enregistrement. La vérification ne renvoie pas le mot de passe et les journaux omettent les valeurs échangées.
- Les lanceurs Python facultatifs prennent aussi en charge l’exécutable Windows. Les deux archives sont compilées depuis le Mac et accompagnées de `SHA256SUMS.txt`.

### Vérifications et limites

- 32 scénarios du moteur Swift et 24 du moteur Windows. Chaque moteur passe aussi 7 tests réseau sur boucle locale et 12 parcours d’interface avec une imprimante simulée.
- Contrôles de la fenêtre WebKit sur Mac et de l’exécutable Windows dans WebView2. Sur Windows, l’accès USB à une imprimante physique reste à confirmer. Les écritures et les redémarrages ont été simulés.
- Signature locale ad hoc sur macOS, sans notarisation Apple. Exécutable Windows sans signature Authenticode. Les systèmes peuvent afficher un avertissement au lancement.
