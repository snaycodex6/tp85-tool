# Journal des versions

## 2.5.0 — 2026-12-28

### Réseau et signal sonore sur macOS et Windows

- **Réseau** accepte l’IPv4 et le port saisis séparément ou collés ensemble. La connexion ouvre les outils de l’imprimante. Le mode **Port d’impression seul** permet d’utiliser le bip et le ticket de test quand le port TCP est ouvert sans réponse aux lectures d’état. Le contrôle seul n’envoie aucune donnée. La fenêtre indique lorsque l’identité de l’imprimante est inconnue.
- **Outils** permet d’activer ou de désactiver le bip interne après la coupe et de régler le nombre de bips, la durée, l’intervalle et le volume. Chaque envoi exige une confirmation de la destination. Si un numéro de série a été lu sur le réseau, il est contrôlé à nouveau avant l’envoi.
- Les commandes du buzzer sont envoyées sans imprimer et sans accusé de réception. Leur effet dépend du micrologiciel et reste à vérifier à la prochaine coupe sur une TP85H réelle.

### Ethernet et version sur macOS et Windows

- Lorsque l’imprimante est en mode Ethernet (RJ45), la fenêtre affiche son IP, le mode DHCP ou IP fixe, le masque de sous-réseau, la passerelle et l’adresse MAC. L’IP se copie en un clic. **Actualiser** relit ces valeurs sans modifier les réglages.
- Les informations manquantes sont indiquées par un tiret. Si seule l’adresse utilisée pour la connexion réseau est connue, son libellé le précise. Le retour au Wi-Fi efface les anciennes valeurs Ethernet.
- La version de TP85 Tool apparaît en bas à droite, même sans imprimante. La version 2.3.1 peut installer cette mise à jour automatiquement. Avec une version antérieure, téléchargez et extrayez le ZIP manuellement.

### Windows

- Les erreurs inattendues pendant la détection USB indiquent désormais l’étape et un code Windows même si aucune imprimante n’a encore été sélectionnée. Cette version conserve les échanges directs avec le pilote introduits en 2.3.1.
- La connexion TCP signale la fin de l’envoi avant de fermer la socket, y compris pour un port sans réponse.
- La compilation recopie les licences à chaque publication pour les inclure dans l’archive Windows.

### Vérifications et limites

Contrôles des moteurs Swift et C#, de la ligne de commande, du réseau en boucle locale, des fenêtres natives, des interfaces et des archives signées. Les essais couvrent les commandes sonores sur un port personnalisé, la confirmation et l’annulation, les valeurs RJ45 absentes ou invalides, le refus du module Wi-Fi, le changement de mode et l’affichage de la version. Les profils Wi-Fi et les imprimantes sont simulés. Aucune écriture sur une imprimante physique. Les valeurs disponibles dépendent du micrologiciel. Une TP85H physique sous Windows reste à vérifier.

## 2.3.1 — 2026-12-28

### Mises à jour automatiques sur Windows et macOS

- Installez cette version manuellement une dernière fois. Aux prochains lancements, puis toutes les heures, TP85 Tool recherche sur GitHub la dernière version stable de votre plateforme.
- L’application vérifie la signature de l’empreinte et le contenu du ZIP avant installation. Utilisez un dossier accessible en écriture. Si la vérification ou le téléchargement échoue, l’application reste utilisable et réessaie une heure plus tard.
- Le redémarrage automatique attend que l’écran Wi-Fi USB soit au repos. Après une saisie, la nouvelle version prend effet à la prochaine ouverture. L’application fermée ne lance aucun service.
- Windows remplace l’exécutable et conserve le précédent. macOS échange les deux applications en une seule opération.

### Connexion USB sur Windows

- La communication avec le pilote d’impression passe directement par les fonctions USB de Windows. Une lecture qui expire est terminée avant l’opération suivante. Une écriture incomplète est signalée sans renvoi automatique.
- En cas d’erreur inattendue, le message précise si elle concerne la détection ou la communication et affiche un code de diagnostic. La communication USB sur macOS reste inchangée.

### Vérifications et limites

Les tests couvrent les moteurs Swift et C#, la ligne de commande, le réseau en boucle locale, les fenêtres, les profils Wi-Fi simulés et les archives. Ils vérifient également le choix de version, le refus d’une signature incohérente, le remplacement de fichiers de test et la protection des saisies. Le contrôle Windows utilise un canal local asynchrone pour simuler les échanges avec le pilote, indépendamment du démarrage de WebView2.

Aucune écriture sur une imprimante réelle. Le branchement physique d’une TP85H sous Windows et le passage automatique à une future version publique restent à confirmer.

## 2.2.1 — 2026-12-22

### Corrections sur macOS et Windows

- **Portée Wi-Fi** — Changer de réseau pendant une mesure lance la nouvelle lecture et efface les résultats précédents. Une réponse tardive ne peut plus interrompre la mesure en cours.
- **Bonjour** — Les imprimantes qui partagent une adresse IP sur des ports différents restent accessibles séparément. Chaque ligne affiche le port sélectionnable. Sur macOS, les adresses IPv4 incompatibles avec la connexion sont écartées dès la découverte.
- **Module Wi-Fi** — Les deux moteurs rejettent les adresses MAC mal formées. Les formats compacts et les six paires hexadécimales séparées uniformément par des tirets ou des deux-points restent acceptés.
- **Ligne de commande** — Un identifiant USB vide passé explicitement ne sélectionne plus automatiquement la seule imprimante présente.

### Vérifications et limites

Les contrôles couvrent les moteurs Swift et C#, la ligne de commande, le réseau en boucle locale, les interfaces simulées et la préparation des archives. Les profils Wi-Fi et les annonces Bonjour sont simulés. Aucune écriture sur une imprimante physique.

## 2.2.0 — 2026-12-19

### Mesurer la portée et le signal Wi-Fi

- Sur **macOS et Windows**, un nouveau bouton **Portée du Wi-Fi** (dans le panneau de gauche lorsqu’un réseau client est configuré sur l’imprimante) et un bouton **Portée** (à côté de **Rechercher** dans le formulaire Wi-Fi) permettent de mesurer le signal du réseau depuis la position actuelle de l’ordinateur.
- La fenêtre affiche un indicateur à 4 barres, la note (excellent, bon, moyen, faible, très faible, hors de portée), le pourcentage, la puissance en dBm, la bande, le canal, le nombre de bornes détectées, l’état de connexion de l’ordinateur et le rapport signal/bruit sur Mac lorsqu’il est disponible.
- **Priorité au 2,4 GHz** : si le réseau est présent sur plusieurs bandes, la meilleure borne 2,4 GHz est affichée en priorité (avec la puissance de l’autre bande à titre informatif). S’il n’est capté qu’en 5 GHz ou 6 GHz, un avertissement explicite rappelle que l’imprimante nécessite du 2,4 GHz.
- Un mode **Suivre en direct** actualise la mesure toutes les 3 secondes pour tester plusieurs emplacements, puis s’arrête automatiquement à la fermeture du dialogue ou lorsque la fenêtre passe en arrière-plan. Il est aussi possible de basculer entre le réseau configuré sur l’imprimante et celui saisi dans le formulaire.
- Sur **macOS**, la mesure utilise CoreWLAN (`scanForNetworks` ciblé sur le SSID, avec repli sur le cache et la connexion active). Sur **Windows**, elle utilise `WlanGetNetworkBssList` (structure `WLAN_BSS_ENTRY` de 360 octets) avec repli sur `WlanGetAvailableNetworkList` et la qualité de la connexion active. Aucune clé n’est lue, aucun BSSID/MAC de borne n’est transmis à la page et l’action reste réservée à la fenêtre locale.

### Corrections de bugs et de sécurité

- **macOS (`Protocol.swift`)** : `Printer.send` assemble désormais les trames directement en octets UTF-8 sans créer de chaîne intermédiaire combinant la commande et le mot de passe, et efface le tampon avec `memset_s` pour toute écriture avec valeur. La limite de réponse (`131072` octets) dans `collect` est vérifiée avant l’ajout du paquet.
- **macOS et Windows (`scanRow` / `ScanRow`)** : correction du décalage d’index lorsqu’un SSID entre guillemets contient une virgule et est suivi d’une adresse MAC ou d’un RSSI. Nettoyage des espaces autour des marqueurs `WEP` et `SSID` pour éviter une dégradation de sécurité (`OPEN` au lieu de `SHARED`) ou la présence d’une ligne d’en-tête.
- **macOS et Windows (`raw_get`)** : ajout de `token` à la liste des paramètres sensibles bloqués en lecture brute.
- **macOS (`USB.swift`, `Network.swift`, `WiFi.swift`)** : bornage `UInt32(clamping:)` du délai d’envoi USB, validation de la plage de port `(1...65535)` dans la découverte Bonjour et suppression des espaces autour de `ip_ap`.
- **Windows (`Program.cs`, `ComputerWifi.cs`, `TcpTransport.cs`, `Settings.cs`)** : protection `SafeInvoke` lors de la fermeture de fenêtre pendant une opération Wi-Fi en arrière-plan, garde contre les pointeurs nuls et les tailles invalides dans `Entries<T>`, protection contre le dépassement d’entier dans `TcpTransport.Read` et suppression des espaces autour de `ip_ap`.
- **Interface (`app.js`)** : chaînage optionnel sur `state.status`, effacement garanti du mot de passe en mémoire dans un bloc `finally` englobant la validation et la confirmation, gestion des copies vides et arrêt immédiat du suivi de signal au clic sur fermeture.

### Vérifications et limites

- 80 scénarios unitaires macOS (`Tests/main.swift` et `Tests/ComputerWiFiTests.swift`), 56 scénarios unitaires Windows (`Tests/Windows/Program.cs`, incluant la taille et les offsets exacts de `WLAN_BSS_ENTRY`), 8 tests CLI, 22 tests de reprise de publication, 14 tests réseau en boucle locale par plateforme, 39 parcours d’interface Playwright simulés sur macOS et 40 sur Windows.
- Fenêtre WebKit vérifiée hors ligne sur Mac (990×670), compilation universelle macOS (`arm64` et `x86_64`, macOS 13.0+) signée localement et compilation croisée Windows x64 (`win-x64`) sans avertissement ni erreur.
- Les appels réels à `WlanGetNetworkBssList` sous Windows physique, la TP90 physique et les écritures sur imprimante réelle restent non vérifiés conformément aux règles du projet. L’application macOS porte une signature locale sans notarisation Apple et l’exécutable Windows x64 est sans signature Authenticode.

## 2.1.1 — 2026-12-16

### Utiliser le Wi-Fi de cet ordinateur

- Sur **macOS et Windows**, si l’imprimante est déjà joignable sur le réseau choisi, l’application le vérifie et propose de conserver la configuration. Aucune clé n’est demandée et aucun réglage n’est renvoyé. **Reconfigurer le Wi-Fi…** permet de remplacer les paramètres volontairement.
- Sur **macOS**, le bouton ne refuse plus systématiquement un réseau décrit simplement comme « personnel ». TP85 Tool vérifie les modes annoncés par la borne active. Si le Mac ne précise toujours pas la version, la fenêtre demande de confirmer la compatibilité WPA2 avant la transmission.
- Sur **macOS**, après confirmation, le trousseau système est consulté si la clé manque dans le trousseau utilisateur. Un refus ou une annulation arrête la recherche. Si le système ne fournit pas la clé, la saisie manuelle conserve le réseau sélectionné.
- Les réseaux mixtes **WPA2/WPA3** peuvent être partagés en WPA2 même si l’ordinateur est connecté en WPA3. Sur Mac, la vérification porte sur le nom exact et l’identifiant de la borne active. Sur **Windows**, le profil personnel doit indiquer explicitement le mode de transition. La demande de clé en clair reste réservée à l’étape qui suit la confirmation.
- Si WPA3 est indiqué sans compatibilité WPA2 confirmée, la fenêtre reprend le nom du réseau et explique les options disponibles. Elle ne lit pas la clé en clair et ne bascule pas l’imprimante sur le Wi-Fi. Le formulaire reste disponible pour un réseau compatible après vérification de sa sécurité.

### Rechercher et rouvrir les réseaux

- Sur les deux plateformes, la flèche rouvre la liste, même vide. Elle ne déclenche plus de nouvelle recherche. **Relancer la recherche** et **Autre réseau…** permettent de choisir la suite.
- Les moteurs attendent les lignes de résultats après un accusé de réception, un en-tête ou un premier fragment tardif. Ils reconnaissent plusieurs séparateurs et les libellés qui regroupent sécurité et chiffrement, comme `WPA2-PSK/AES`. Les doublons sont filtrés et les espaces du nom sont conservés.
- En USB, la recherche commence sur l’ordinateur dès le clic. Le passage à une autre fenêtre pendant le scan ne fait plus perdre les résultats autorisés. Sur Mac, cette liste est limitée au 2,4 GHz. Sur Windows, vérifier que le réseau existe en 2,4 GHz. La recherche ne consulte aucune clé.
- La recherche depuis l’imprimante reste accessible dans la liste et démarre automatiquement si l’ordinateur ne fournit aucun réseau utilisable. Une recherche infructueuse conserve la dernière liste de cette session. Si aucun résultat n’est disponible, le réseau mémorisé par l’imprimante apparaît avec la mention **Enregistré**.

### État de la connexion et relecture

- À gauche, les deux applications indiquent séparément la liaison USB, l’état Wi-Fi, le nom du réseau, la sécurité, l’IP et les informations Bluetooth disponibles. **Actualiser** relit ces informations. **Tester la connexion Wi-Fi** est accessible sans reconfigurer l’imprimante.
- Le contrôle compare les numéros de série complets obtenus avec la même commande ESC/POS en USB et sur le port TCP 9100. Il fonctionne sur la TP85H même si la lecture réseau du numéro HPRT reste muette. Le seul fait que le port réponde ne confirme pas l’identité de l’imprimante.
- La TP85H peut renvoyer une valeur explicitement vide pour **Chiffrement** en WPA2. L’application signale cette limite après deux lectures concordantes des autres réglages. Une absence de réponse ou une valeur différente continue d’empêcher la confirmation.
- Le compte à rebours limite la relecture à 45 secondes, y compris si une réponse tarde. **Arrêter la vérification** interrompt l’attente après l’envoi. **Vérifier à nouveau** relance uniquement les lectures. Le résultat distingue les réglages relus et la connexion au réseau, même si le DHCP n’a pas encore attribué d’IP.

### Vérifications et limites

- Les tests couvrent les moteurs Swift et C#, la CLI, les réponses TCP fragmentées en boucle locale, les deux interfaces simulées et la reprise de publication. Les parcours de partage vérifient la confirmation, le changement de réseau ou de session USB, l’envoi unique et les deux relectures. La fenêtre WebKit a été contrôlée hors ligne et en lecture seule sur Mac avec une imprimante.
- Contrôle en lecture seule sur une TP85H connectée au Mac. Le numéro ESC/POS concorde entre l’USB et le Wi-Fi. Ce modèle communique son nom Bluetooth sans préciser si un appareil est connecté. Dans ce cas, l’application affiche **État inconnu**.
- Les essais de partage, de recherche Wi-Fi et d’écriture utilisent des profils et des imprimantes simulés. Les autorisations de l’ordinateur et la portée radio peuvent limiter ces fonctions. La TP90 physique et l’USB physique sous Windows restent à vérifier. Le WPA3 seul et les réseaux d’entreprise restent incompatibles avec le partage.
- L’application macOS universelle porte une signature locale sans notarisation Apple. L’exécutable Windows x64 est sans signature Authenticode.

## 2.1.0 — 2026-12-16

Première diffusion publique de TP85 Tool pour macOS et Windows. Cette version succède à la version Mac 2.0.

### Connecter l’imprimante au Wi-Fi de l’ordinateur

- Branchez l’imprimante en USB et cliquez sur **Utiliser le Wi-Fi de cet ordinateur**. Vérifiez le réseau et l’imprimante dans la fenêtre de confirmation. Si le système l’autorise, le nom du réseau et la clé sont transmis sans ressaisie. L’imprimante obtient sa propre adresse IP par DHCP.
- Le réseau doit être disponible en 2,4 GHz et utiliser WPA ou WPA2 personnel, ou être ouvert. Si Ethernet est actif, l’application demande une confirmation distincte avant de basculer l’imprimante sur le Wi-Fi. Elle renouvelle ensuite l’aperçu sur la même imprimante et interrompt le partage si le nom ou la sécurité du réseau a changé.
- Le partage est réservé à la fenêtre locale et exige un branchement USB identifiable. La confirmation expire après 45 secondes. Le moteur vérifie à nouveau le réseau actif et l’imprimante avant l’écriture. La clé récupérée auprès du système ne passe ni par la page Web embarquée, ni par les journaux, ni par la CLI. Si elle reste inaccessible, l’application préremplit le nom du réseau et sa sécurité pour permettre une saisie manuelle.
- Après le redémarrage, deux lectures vérifient les réglages sans renvoyer le mot de passe. **Tester la connexion** compare le numéro de série lu sur le réseau à celui de l’imprimante sélectionnée.

### Windows x64

- Nouvelle application portable pour Windows 10 et 11. Extraire l’archive et lancer `TP85Tool.exe`. Le moteur .NET est inclus. L’interface utilise [Microsoft Edge WebView2 Runtime](https://developer.microsoft.com/microsoft-edge/webview2/).
- Ajout de la fenêtre WinForms, du pont WebView2, de la détection et du transport USB bidirectionnel, de la recherche Bonjour et de la connexion TCP. La sélection tient compte des débranchements et des imprimantes multiples. La fenêtre s’adapte à la zone disponible sur les écrans agrandis et signale une interruption de WebView2 même pendant la confirmation de fermeture.
- Le partage reconnaît aussi les profils personnels utilisés par Windows lors d’une reconnexion automatique. Les clés chiffrées ou ambiguës renvoyées par le système sont refusées avant toute transmission.
- Prise en charge du mode client et du point d’accès, de la bascule Ethernet par USB, du diagnostic et des tickets de test. L’archive inclut les licences et mentions des composants embarqués.

### macOS universel

- L’application fonctionne sur Apple Silicon et Intel à partir de macOS 13, sans Homebrew ni Python. L’archive contient libusb 1.0.30 compilée pour les deux architectures, ses sources et sa licence.
- La sélection USB distingue les imprimantes de même adresse sur des bus différents. Les transferts partiels reprennent au premier octet manquant. Les connexions TCP tolèrent les interruptions et les indisponibilités temporaires dans le délai imparti.
- Le mode `--request` limite la lecture à 32 768 octets et détecte les dépassements dès l’octet suivant. La fenêtre détache son gestionnaire WebKit à la fermeture.

### Corrections communes

- L’alerte de fermeture intervient après validation et confirmation de l’envoi. Les réponses incomplètes de l’application et les résultats Bonjour arrivés après la fermeture d’un dialogue sont gérés. Les champs sensibles sont remasqués après l’envoi et le dépannage permet d’afficher temporairement une valeur.
- Le mode IP fixe exige l’adresse, le masque et la passerelle. Le retour au DHCP efface les anciennes valeurs. Les diagnostics vides affichent une explication et `escpos_responsive` distingue la réponse ESC/POS de l’état général `alive`.
- Les moteurs filtrent les marqueurs d’erreur et préservent les espaces des noms de réseau. La réinitialisation Wi-Fi et l’impression de la page de configuration distinguent un refus, un accusé de réception et une absence de confirmation.
- La CLI Python reconnaît une interface déjà active, attend que le module Wi-Fi soit prêt après une bascule et affiche le journal demandé avec `-v` même en cas d’erreur.

### Construction et vérifications

- Les deux versions sont compilées sur Mac. Chaque plateforme dispose de sa propre release et de son fichier `SHA256SUMS.txt`. Les scripts nettoient les répertoires temporaires et contrôlent les deux formats d’icônes.
- Les tests couvrent les moteurs Swift et C#, les deux interfaces simulées, la CLI, les communications en boucle locale et la reprise de publication. Les fenêtres sont contrôlées dans WebKit sur Mac et WebView2 sur Windows avec l’exécutable compilé sur Mac.
- Les essais de partage, d’écriture et de redémarrage utilisent des profils fictifs et une imprimante simulée. L’accès aux autorisations système et le transfert sur imprimante physique restent à confirmer en conditions réelles.
- Signature locale ad hoc sur macOS, sans notarisation Apple. Exécutable Windows sans signature Authenticode. Les systèmes peuvent afficher un avertissement au lancement.
