# TP85 Tool

Connectez une imprimante ticket OXHOO TP85 / TP90 au Wi-Fi de votre ordinateur par USB. Si le système autorise le partage, vous n’avez à saisir ni le nom du réseau ni le mot de passe. L’application permet aussi de choisir un autre réseau, de retrouver l’adresse IP de l’imprimante et de vérifier sa connexion.

## Télécharger et installer

**[Télécharger pour macOS](https://github.com/snaycodex6/tp85-tool/releases/download/v2.5.0-macos/TP85-Tool-2.5.0-macOS-universal.zip)** · **[Télécharger pour Windows](https://github.com/snaycodex6/tp85-tool/releases/download/v2.5.0-windows/TP85-Tool-2.5.0-Windows-x64.zip)** · [Journal des changements](CHANGELOG.md)

| Système | Version et empreinte SHA-256 | Installation |
| --- | --- | --- |
| macOS 13 ou ultérieur, Apple Silicon et Intel | [2.5.0 pour Mac](https://github.com/snaycodex6/tp85-tool/releases/tag/v2.5.0-macos) | Décompresser, déplacer `TP85 Tool.app` dans Applications puis ouvrir l’application. |
| Windows 10 ou 11, x64 | [2.5.0 pour Windows](https://github.com/snaycodex6/tp85-tool/releases/tag/v2.5.0-windows) | Extraire tout le dossier puis lancer `TP85Tool.exe`. Le moteur .NET est inclus. Installer [WebView2 Runtime Evergreen](https://developer.microsoft.com/microsoft-edge/webview2/) si l’application le demande. |

Sur chaque page de téléchargement, choisir l’archive ZIP dont le nom commence par `TP85-Tool-`. Les liens **Source code** contiennent uniquement les sources. L’application fonctionne sans Python ni outils de compilation.

Depuis la version 2.3.1, l’application recherche une version stable de sa plateforme sur GitHub au lancement puis toutes les heures. Les versions antérieures à la 2.3.1 nécessitent une installation manuelle. Placez l’application dans un dossier accessible en écriture. L’application vérifie la signature de l’empreinte SHA-256 et le contenu du ZIP avant installation. Aucun réglage d’imprimante ni identifiant Wi-Fi ne fait partie de la demande.

La fenêtre redémarre automatiquement au repos sur l’écran Wi-Fi USB. Après une saisie, l’application conserve le formulaire et la mise à jour prend effet à la prochaine ouverture. Sous Windows, seul l’exécutable est remplacé et la version précédente reste à côté avec le suffixe `.tp85-previous`. En cas d’échec, vérifiez l’accès à Internet et les droits du dossier. Un nouvel essai a lieu dans une heure. Aucun service ne tourne quand l’application est fermée.

La signature macOS est locale, sans notarisation Apple. Le binaire Windows est sans signature Authenticode. Le système peut avertir au premier lancement. Vérifier l’archive avec `shasum -a 256` sur macOS ou `Get-FileHash -Algorithm SHA256` dans PowerShell et comparer la valeur à `SHA256SUMS.txt` sur la page de la release.

## Utiliser le Wi-Fi de cet ordinateur

1. Connecter le Mac ou le PC au Wi-Fi que l’imprimante doit rejoindre. Le réseau doit être disponible en **2,4 GHz**. Un ordinateur connecté en 5 GHz peut utiliser ce parcours si le même réseau existe aussi en 2,4 GHz.
2. Brancher l’imprimante allumée en USB et attendre **Connectée en USB**. Si plusieurs imprimantes sont présentes, choisir celle à configurer.
3. Cliquer sur **Utiliser le Wi-Fi de cet ordinateur**. Le système peut demander une autorisation de localisation pour identifier le réseau actif. L’application ne relève aucune coordonnée. Si Ethernet est actif, confirmer le passage au Wi-Fi. Cette bascule redémarre l’imprimante et reste en vigueur même si le partage est ensuite annulé. Après le redémarrage, l’application vérifie à nouveau le réseau avant de proposer le partage.
4. Si l’imprimante est déjà joignable sur ce réseau, la fenêtre le signale sans demander le mot de passe. Sinon, vérifier le réseau et l’imprimante dans la fenêtre de confirmation. Confirmer le partage dans les 45 secondes et, sur Mac, autoriser si nécessaire la lecture dans le trousseau. L’imprimante demande sa propre adresse IP au routeur par DHCP.
5. Garder le câble branché pendant les deux relectures. Si l’application a pu lire l’adresse IP et le numéro de série, cliquer sur **Tester la connexion** pour vérifier qu’il s’agit de la même imprimante.

**Si l’ordinateur utilise WPA3**, le partage en WPA2 est possible sur un réseau mixte WPA2/WPA3. TP85 Tool vérifie les modes annoncés par la borne active sur Mac ou le [mode de transition du profil Windows](https://learn.microsoft.com/windows/win32/nativewifi/wpa3-personal-transition-profile-sample) sur PC. Si le Mac indique uniquement « personnel », confirmer **Transmettre en WPA2** seulement si le réseau accepte WPA2 en 2,4 GHz.

Si l’application ne peut pas confirmer la compatibilité avec WPA2, elle peut reprendre le nom du réseau et laisser le champ du mot de passe vide. Vérifier la sécurité avant de le saisir. **Un réseau exclusivement WPA3 ne convient pas à l’imprimante.** Choisir dans ce cas un autre réseau 2,4 GHz compatible.

Le bouton est réservé à la connexion USB dans l’application. Si le système ne permet pas d’identifier le branchement USB en cours, le bouton reste masqué et la saisie manuelle reste disponible. Le partage utilise uniquement le réseau actif au moment de la confirmation. Sa clé reste dans le moteur natif pendant le transfert vers l’imprimante. Elle ne passe ni dans la page Web embarquée, ni dans les journaux, ni par la ligne de commande. Si le réseau ou la sélection USB change avant l’écriture, recommencer la procédure.

Sur Mac, la fonction utilise [Core WLAN](https://developer.apple.com/documentation/corewlan). Après confirmation, elle consulte le trousseau utilisateur, puis le trousseau système si la clé y manque. Un refus ou une annulation arrête la recherche. [macOS peut exiger l’autorisation de localisation](https://developer.apple.com/forums/thread/732431). Sur PC, [Windows peut limiter l’accès au réseau actif](https://learn.microsoft.com/windows/win32/nativewifi/wi-fi-access-location-changes) et [réserver l’accès à la clé à certains comptes](https://learn.microsoft.com/windows/win32/api/wlanapi/nf-wlanapi-wlangetprofile). Si seule la clé est indisponible, l’application préremplit le nom du réseau et sa sécurité. Vous pouvez alors coller le mot de passe dans le champ prévu et confirmer l’enregistrement.

![Connexion USB et partage du Wi-Fi avec une imprimante simulée](Apercu.png)

## Choisir un autre réseau ou une IP fixe

1. Allumer l’imprimante et la brancher en USB à l’ordinateur. Autoriser l’accessoire si macOS le demande. Attendre **Connectée en USB**. Avec plusieurs imprimantes, choisir celle à configurer.
2. Cliquer sur **Rechercher**. Si Ethernet est actif, accepter la bascule vers le Wi-Fi. L’imprimante redémarre et la recherche reprend sur cette même imprimante. La connexion Ethernet est alors désactivée.
3. Choisir le réseau 2,4 GHz ou saisir son nom exact. Entrer le mot de passe dans la fenêtre. Garder **WPA2 personnel** et **Automatique (DHCP)** si le réseau les utilise. Pour une IP fixe, choisir **Manuelle** et renseigner l’adresse, le masque et la passerelle. Les trois champs sont obligatoires.
4. Cliquer sur **Enregistrer sur l’imprimante** puis confirmer. Garder le câble USB branché jusqu’au résultat. Le bouton **Vérifier à nouveau** relit la configuration sans la réécrire.
5. Connecter l’ordinateur au même réseau et laisser l’imprimante branchée en USB. Si l’adresse IP et le numéro de série ont été relus, cliquer sur **Tester la connexion**. Autoriser le réseau local si macOS le demande. L’application compare le numéro de série obtenu sur le port TCP 9100 à celui lu sur le câble. Cliquer sur l’adresse pour la copier.

On peut aussi saisir le réseau et le mot de passe dès l’écran initial. Si nécessaire, **Activer et enregistrer** enchaîne la bascule et l’écriture après confirmation.

### Si la liste des réseaux est vide

La flèche du champ **Réseau Wi-Fi** ouvre le dernier résultat, même vide. Cliquer sur **Rechercher** ou **Relancer la recherche** pour actualiser cette liste. Une recherche vide conserve le dernier résultat utilisable de la session USB. En l’absence de résultat, **Enregistré** désigne le réseau mémorisé par l’imprimante. Sa présence dans la liste ne garantit pas sa disponibilité.

En USB, la fenêtre consulte d’abord les réseaux visibles par l’ordinateur. Le système peut demander l’autorisation de localisation. Sur Mac, cette liste se limite au 2,4 GHz. Sur Windows, vérifier la bande utilisée. La fenêtre indique la provenance de la liste. Cette recherche ne lit aucun mot de passe.

Si l’ordinateur ne fournit aucun réseau utilisable, la recherche démarre sur l’imprimante. **Rechercher depuis l’imprimante** permet aussi de vérifier les réseaux proches de celle-ci. Le module peut prendre jusqu’à 16 secondes pour envoyer la liste.

Si le réseau reste absent, choisir **Autre réseau…** et saisir son nom exact, y compris les espaces. Pour réutiliser la clé enregistrée du Wi-Fi actif, passer par **Utiliser le Wi-Fi de cet ordinateur**.

## Accéder aux outils par IP et régler le bip

1. Si l’imprimante est déjà sur le réseau Wi-Fi ou Ethernet, cliquez sur **Réseau**, saisissez son IPv4 et le port d’impression TCP (9100 par défaut), puis **Se connecter**. Vous pouvez aussi coller une adresse comme `192.168.10.32:9100`. La fenêtre ouvre **Outils**. Pour rejoindre un réseau Wi-Fi pour la première fois, utilisez la connexion USB.
2. Si les tickets passent mais que la lecture d’état échoue, cochez **Port d’impression seul**. Le contrôle ouvre une connexion TCP sans envoyer de données. Après une lecture initiale sans réponse ou interrompue, l’application peut également proposer cet accès limité automatiquement. **Port joignable** indique uniquement que le port est ouvert. Vérifiez la destination avant de confirmer l’envoi. **Actualiser** tente une lecture complète.
3. Dans **Outils → Bip après la coupe**, choisissez le nombre de bips, la durée et l’intervalle puis **Activer le bip**. **Désactiver** coupe le signal après la coupe. Le volume se règle séparément, de très faible à fort. Les champs affichent des valeurs proposées, sans relecture. Le fonctionnement dépend du micrologiciel.
4. Le réglage ne produit pas de ticket. Pour vérifier le son, attendez la prochaine coupe ou utilisez volontairement **Ticket test**. Une commande envoyée sans retour de l’imprimante ne prouve pas sa prise en compte.

## Comprendre le résultat

Le numéro en bas à droite indique la version de TP85 Tool ouverte, indépendamment du micrologiciel de l’imprimante.

- **Connectée en USB** confirme la communication avec l’imprimante. L’interface indiquée à gauche peut encore être Ethernet.
- **Ethernet actif (RJ45)** affiche l’adresse IP copiable, le mode DHCP ou IP fixe, le masque, la passerelle et l’adresse MAC dans le panneau de gauche. Un tiret indique une valeur non disponible. En mode Réseau, **IP de connexion** indique l’adresse utilisée si l’imprimante ne fournit pas son IP Ethernet. Le mode Ethernet seul ne confirme pas que le câble est branché.
- Le panneau de gauche affiche les informations de l’imprimante au dernier contrôle. Cliquer sur **Actualiser** pour relire le réseau, l’IP et l’état Bluetooth. Le nom Bluetooth seul ne permet pas de confirmer une connexion. **État inconnu** indique que le module ne précise pas cet état.
- En USB, le contrôle Wi-Fi automatique contacte uniquement l’IP privée indiquée par l’imprimante sur le port TCP 9100. **Connectée** confirme que le numéro de série ESC/POS correspond. **Port joignable** indique qu’une réponse réseau a été obtenue sans identification. **Tester la connexion Wi-Fi** relance le contrôle et peut aussi comparer les numéros HPRT. Aucun ticket n’est imprimé.
- **Réglages enregistrés** signifie que l’imprimante a accepté la mise à jour et que deux lectures des paramètres disponibles concordent. Sur certains modules, **Chiffrement** renvoie une valeur vide même en WPA2. La fenêtre précise alors que le chiffrement n’a pas pu être relu. Le mot de passe est transmis sans être relu ni conservé par l’application. Un réseau peut refuser une clé pourtant enregistrée.
- **Imprimante joignable** confirme que l’ordinateur a retrouvé la même imprimante sur le réseau. Pour contrôler la persistance après une coupure, redémarrer l’imprimante, la laisser reliée en USB et utiliser **Actualiser**. Le nom du réseau doit réapparaître. Le champ du mot de passe reste vide.
- **Enregistrement à vérifier** ou **Confirmation partielle** invite à relire les réglages. La relecture initiale dure au maximum 45 secondes et peut être arrêtée. **Vérifier à nouveau** relit les paramètres pendant 14 secondes au plus sans renvoyer la clé. Si aucune adresse n’apparaît après le démarrage, vérifier le réseau 2,4 GHz et le DHCP. Une IP fixe affichée ne suffit pas à prouver la connexion.

Dans **Outils**, le menu **Interface et réinitialisation** permet de réactiver Ethernet. La commande **Réinitialiser le Wi-Fi** efface les paramètres sans fil. Pour cette commande et la page de configuration, un message « sans confirmation » signifie qu’aucun accusé de réception n’est arrivé. Vérifier le résultat avant de recommencer. Les commandes de dépannage sont réservées aux paramètres connus de l’imprimante. Le journal de session omet les valeurs échangées.

## Compatibilité

Le [fabricant OXHOO](https://oxhoo.com/imprimantes-tickets-caisse/tp85h/) distingue la TP85H et la TP85H V avec Wi-Fi. L’application lit la présence du module et le sélecteur d’interface sur le matériel. La [procédure de configuration de la TP85V](https://wiki2.popina.com/technical/hardware/printers/) décrit la bascule Ethernet / Wi-Fi et l’utilisation du 2,4 GHz. Les réponses peuvent différer selon le micrologiciel.

Le partage automatique accepte les réseaux ouverts ou personnels WPA et WPA2. Le protocole de cet utilitaire accepte des noms de réseau de 1 à 32 caractères ASCII imprimables, sans guillemet double. Pour WPA et WPA2, utiliser 8 à 63 caractères de ce même jeu ou 64 chiffres hexadécimaux. Les réseaux WPA3 seuls et les réseaux d’entreprise ne figurent pas dans les modes proposés. Privilégier l’USB pour les secrets, car le protocole d’impression TCP ne chiffre pas les réglages.

Sur Mac, la lecture USB et la comparaison des numéros de série ESC/POS en USB et par Wi-Fi ont été contrôlées sur une TP85H. La TP90 physique et l’USB avec une imprimante physique sous Windows restent à vérifier. Les essais de partage, d’écriture et de redémarrage utilisent un simulateur.

Sous Windows, le mode USB nécessite une interface d’impression bidirectionnelle exposée par [le pilote d’impression USB de Microsoft](https://learn.microsoft.com/windows-hardware/drivers/print/usb-printing). Si la connexion échoue, vérifier le branchement, terminer les impressions et fermer les autres utilitaires. Si l’imprimante est déjà sur le réseau, choisir **Réseau** et saisir son IPv4 et son port (9100 par défaut).

## Compiler sur Mac

Les deux versions sont compilées directement sur macOS. Pour une release, installer Xcode et ses outils en ligne de commande, le SDK .NET 10, Node.js 20 ou ultérieur, Google Chrome ou Chromium et GitHub CLI. Le premier lancement télécharge les sources vérifiées de libusb et les dépendances NuGet et npm.

| Commande | Résultat |
| --- | --- |
| `./build.sh --universal` | Compile `TP85 Tool.app` pour Intel et Apple Silicon avec libusb embarquée et vérifie la signature locale. |
| `./build-windows.sh` | Publie `.build/windows/TP85Tool.exe` et les licences avec `dotnet publish` pour `win-x64`, depuis le Mac. |
| `./scripts/release.sh --local` | Reconstruit les deux applications, exécute les tests et génère les archives et leurs empreintes dans `dist/vX.Y.Z/macos/` et `dist/vX.Y.Z/windows/` sans publier. |

Pour une compilation rapide sur l’architecture du Mac, `./build.sh` accepte aussi libusb 1.0.27 ou ultérieure fournie par Homebrew ou indiquée par `USB_ROOT`. La version minimum de macOS s’adapte à cette bibliothèque.

### Code et tests

- `Sources/` regroupe le protocole HPRT, les transports et la fenêtre Swift AppKit/WebKit. `Windows/Core/` reprend le protocole en C# et `Windows/` contient le pilote de communication et la fenêtre WinForms/WebView2. Les deux fenêtres chargent `tp85ui.html` et `assets/` sans serveur local.
- Après la compilation universelle, `./scripts/test-all.sh` vérifie les deux moteurs, le partage Wi-Fi simulé, la CLI, la reprise des publications, le réseau en boucle locale, WebKit en mode hors ligne et les deux interfaces simulées. La variable `CHROMIUM` peut indiquer l’exécutable du navigateur de test. Aucune écriture sur une imprimante physique.
- Dans le diagnostic JSON, `alive` indique que l’imprimante a répondu à au moins un contrôle. `escpos_responsive` indique spécifiquement si elle a répondu à la demande d’état ESC/POS. `readOK` concerne le module Wi-Fi.
- Les lanceurs Python 3 facultatifs s’utilisent à côté de `TP85 Tool.app` ou de `TP85Tool.exe`. Exemples de lecture avec `python3 tp85tool.py --list-usb`, `python3 tp85tool.py --usb status` ou `python3 tp85tool.py --usb info`. Sous Windows, remplacer `python3` par `py -3`. Les commandes explicites s’exécutent directement. Pour écrire, omettre `--password` afin de bénéficier de la saisie masquée.

### Publier une version

Suivre la [règle du projet](AGENTS.md). Incrémenter `CFBundleShortVersionString` et `CFBundleVersion` dans `Sources/Info.plist`. Décrire les changements dans la première section de `CHANGELOG.md` avec un titre de la forme `## X.Y.Z — AAAA-MM-JJ`. Valider les fichiers et pousser le commit sur `main`.

La publication utilise la clé privée `~/Library/Application Support/TP85 Tool Release/updates.pem` du Mac. Conserver une sauvegarde privée hors du dépôt. Sa partie publique est dans `assets/updates.txt`. La seconde ligne de `SHA256SUMS.txt` porte la signature RSA de la première ligne, nom du ZIP inclus. Le mode `--local` fonctionne sans clé et produit des empreintes sans signature.

Avec `gh` connecté au dépôt, lancer `./scripts/release.sh` sur le Mac. Le script recompile les deux applications, puis prépare deux brouillons, `vX.Y.Z-windows` et `vX.Y.Z-macos`, pour le même commit. Le contrôle manuel GitHub Actions teste sur Windows l’exécutable déjà compilé sur le Mac, le démarrage de WebView2 et les communications en boucle locale. Le script publie les deux pages puis contrôle les téléchargements publics.

Exécuter une seule publication à la fois. En cas d’interruption, conserver les ZIP et les fichiers `SHA256SUMS.txt` de `dist/vX.Y.Z/` et relancer `./scripts/release.sh` sur le même commit. Éviter `--local` pendant la reprise, car il recrée ces archives. Le script vérifie les versions déjà publiques et ne complète un brouillon non vide que si les fichiers locaux correspondent aux empreintes des pièces déjà envoyées.
