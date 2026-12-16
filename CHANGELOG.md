# Journal des versions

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
