# TP85 Tool

Configurer le Wi-Fi d’une imprimante ticket OXHOO TP85 / TP90 par USB, retrouver son adresse IP et vérifier sa connexion sur le réseau local. L’interface est en français.

## Télécharger et installer

**[Dernière version pour macOS et Windows](https://github.com/snaycodex6/tp85-tool/releases/latest)** · [Journal des changements](CHANGELOG.md)

| Système | Archive à choisir | Installation |
| --- | --- | --- |
| macOS 13 ou ultérieur, Apple Silicon et Intel | `macOS-universal.zip` | Décompresser, déplacer `TP85 Tool.app` dans Applications puis ouvrir l’application. |
| Windows 10 ou 11, x64 | `Windows-x64.zip` | Extraire tout le dossier puis lancer `TP85Tool.exe`. Le moteur .NET est inclus. Installer [WebView2 Runtime Evergreen](https://developer.microsoft.com/microsoft-edge/webview2/) si l’application le demande. |

Les archives de la release contiennent les applications prêtes à l’emploi. Les liens **Source code** contiennent uniquement les sources. Python et les outils de compilation sont facultatifs pour les utilisateurs.

La signature macOS est locale, sans notarisation Apple. Le binaire Windows est sans signature Authenticode. Le système peut avertir au premier lancement. Vérifier l’archive avec `shasum -a 256` sur macOS ou `Get-FileHash -Algorithm SHA256` dans PowerShell et comparer la valeur à `SHA256SUMS.txt` sur la page de la release.

## Connecter la TP85H au Wi-Fi

1. Allumer l’imprimante et la brancher en USB à l’ordinateur. Autoriser l’accessoire si macOS le demande. Attendre **Connectée en USB**. Avec plusieurs imprimantes, choisir celle à configurer.
2. Cliquer sur **Rechercher**. Si Ethernet est actif, accepter la bascule vers le Wi-Fi. L’imprimante redémarre et la recherche reprend sur cette même imprimante. La connexion Ethernet est alors désactivée.
3. Choisir le réseau 2,4 GHz ou saisir son nom exact. Entrer le mot de passe dans la fenêtre. Garder **WPA2 personnel** et **Automatique (DHCP)** si le réseau les utilise. Pour une IP fixe, choisir **Manuelle** et vérifier le masque et la passerelle.
4. Cliquer sur **Enregistrer sur l’imprimante** puis confirmer. Garder le câble USB branché jusqu’au résultat. Le bouton **Vérifier à nouveau** relit la configuration sans la réécrire.
5. Pour confirmer la connexion, connecter l’ordinateur au même réseau, puis cliquer sur **Tester la connexion** si une adresse est affichée. Autoriser le réseau local si macOS le demande. L’application compare le numéro de série obtenu sur le port TCP 9100 à celui lu sur le câble. Cliquer sur l’adresse pour la copier.

On peut aussi saisir le réseau et le mot de passe dès l’écran initial. Si nécessaire, **Activer et enregistrer** enchaîne la bascule et l’écriture après confirmation.

![Aperçu de la connexion USB sur Mac, numéro de série masqué](Apercu.png)

## Comprendre le résultat

- **Connectée en USB** confirme la communication avec l’imprimante. L’interface indiquée à gauche peut encore être Ethernet.
- **Réglages enregistrés** signifie que l’imprimante a accepté la mise à jour et que deux lectures concordent avec les paramètres demandés. Le mot de passe est transmis à l’imprimante sans être relu ni conservé par l’application. Un réseau peut refuser une clé pourtant enregistrée.
- **Imprimante joignable** confirme que l’ordinateur a retrouvé la même imprimante sur le réseau. Pour contrôler la persistance après une coupure, redémarrer l’imprimante, la laisser reliée en USB et utiliser **Actualiser**. Le nom du réseau doit réapparaître. Le champ du mot de passe reste vide.
- **Enregistrement à vérifier** ou **Confirmation partielle** invite à relire les réglages. Si aucune adresse n’apparaît après le démarrage, vérifier le mot de passe, le réseau 2,4 GHz et le DHCP. Une IP fixe affichée ne suffit pas à prouver la connexion.

Dans **Outils**, le menu **Interface et réinitialisation** permet de réactiver Ethernet. La commande **Réinitialiser le Wi-Fi** efface les paramètres sans fil. Les commandes de dépannage sont réservées aux paramètres connus de l’imprimante. Le journal de session omet les valeurs échangées.

## Compatibilité

Le [fabricant OXHOO](https://oxhoo.com/imprimantes-tickets-caisse/tp85h/) distingue la TP85H et la TP85H V avec Wi-Fi. L’application lit la présence du module et le sélecteur d’interface sur le matériel. La [procédure de configuration de la TP85V](https://wiki2.popina.com/technical/hardware/printers/) décrit la bascule Ethernet / Wi-Fi et l’utilisation du 2,4 GHz. Les réponses peuvent différer selon le micrologiciel.

Le protocole de cet utilitaire accepte des noms de réseau de 1 à 32 caractères ASCII imprimables, sans guillemet double. Pour WPA et WPA2, utiliser 8 à 63 caractères de ce même jeu ou 64 chiffres hexadécimaux. Les réseaux WPA3 seuls et les réseaux d’entreprise ne figurent pas dans les modes proposés. Privilégier l’USB pour les secrets, car le protocole d’impression TCP ne chiffre pas les réglages.

La lecture par USB de la TP85H `20d1:7009` a été contrôlée sur Mac lors du développement initial. La TP90 physique et l’USB avec une imprimante physique sous Windows restent à vérifier. Les tests d’écriture et de redémarrage utilisent un simulateur.

Sous Windows, le mode USB nécessite une interface d’impression bidirectionnelle exposée par [le pilote d’impression USB de Microsoft](https://learn.microsoft.com/windows-hardware/drivers/print/usb-printing). Si la connexion échoue, vérifier le branchement, terminer les impressions et fermer les autres utilitaires. Si l’imprimante est déjà sur le réseau, choisir **Réseau** et saisir son IPv4 et son port (9100 par défaut).

## Compiler sur Mac

Les deux versions sont compilées directement sur macOS. Pour une release, installer Xcode et ses outils en ligne de commande, le SDK .NET 10, Node.js 20 ou ultérieur, Google Chrome ou Chromium et GitHub CLI. Le premier lancement télécharge les sources vérifiées de libusb et les dépendances NuGet et npm.

| Commande | Résultat |
| --- | --- |
| `./build.sh --universal` | Compile `TP85 Tool.app` pour Intel et Apple Silicon avec libusb embarquée et vérifie la signature locale. |
| `./build-windows.sh` | Publie `.build/windows/TP85Tool.exe` et les licences avec `dotnet publish` pour `win-x64`, depuis le Mac. |
| `./scripts/release.sh --local` | Reconstruit les deux applications, exécute les tests et génère les archives et leurs empreintes dans `dist/vX.Y.Z/` sans publier. |

Pour une compilation rapide sur l’architecture du Mac, `./build.sh` accepte aussi libusb 1.0.27 ou ultérieure fournie par Homebrew ou indiquée par `USB_ROOT`. La version minimum de macOS s’adapte à cette bibliothèque.

### Code et tests

- `Sources/` regroupe le protocole HPRT, les transports et la fenêtre Swift AppKit/WebKit. `Windows/Core/` reprend le protocole en C# et `Windows/` contient le pilote de communication et la fenêtre WinForms/WebView2. Les deux fenêtres chargent `tp85ui.html` et `assets/` sans serveur local.
- Après la compilation universelle, `./scripts/test-all.sh` vérifie les deux moteurs, le réseau en boucle locale, WebKit en mode hors ligne et les deux interfaces simulées. La variable `CHROMIUM` peut indiquer l’exécutable du navigateur de test. Aucune écriture sur une imprimante physique.
- Les lanceurs Python 3 facultatifs s’utilisent à côté de `TP85 Tool.app` ou de `TP85Tool.exe`. Exemples de lecture avec `python3 tp85tool.py --list-usb`, `python3 tp85tool.py --usb status` ou `python3 tp85tool.py --usb info`. Sous Windows, remplacer `python3` par `py -3`. Les commandes explicites s’exécutent directement. Pour écrire, omettre `--password` afin de bénéficier de la saisie masquée.

### Publier une version

Suivre la [règle du projet](AGENTS.md). Incrémenter `CFBundleShortVersionString` et `CFBundleVersion` dans `Sources/Info.plist`. Décrire les changements dans la première section de `CHANGELOG.md` avec un titre de la forme `## X.Y.Z — AAAA-MM-JJ`. Valider les fichiers et pousser le commit sur `main`.

Avec `gh` connecté au dépôt, lancer `./scripts/release.sh` sur le Mac. Le script prépare un brouillon avec les deux archives et leurs empreintes. Le contrôle manuel GitHub Actions exécute le fichier déjà compilé sur Windows, vérifie le démarrage de WebView2 et effectue les tests réseau locaux. Il ne compile rien. Le script publie ensuite la release et revérifie les téléchargements publics. En cas d’interruption avant publication, corriger la cause puis relancer la commande pour reprendre le brouillon.
