import AppKit
import WebKit

/// Read-only check of the actual AppKit → WebKit → USB bridge. Never capture the
/// desktop. Redact device values before snapshotting the view for layout review.
func checkWindow(_ view: WKWebView) {
    let deadline = Date().addingTimeInterval(32)
    let offline = CommandLine.arguments.contains("--offline")
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    let query = """
    (() => {
      const byId = id => document.getElementById(id);
      if (byId('app-version')?.textContent !== 'v\(version)' || !byId('link-text') || !window.webkit?.messageHandlers?.printer) return 'loading';
      const usb = document.body.classList.contains('connected');
      if (\(offline) && !usb && byId('link-text').textContent.includes('attente') &&
          document.querySelector('.product img')?.naturalWidth && document.querySelector('nav svg') &&
          getComputedStyle(document.body).display === 'grid' &&
          byId('computer-wifi')?.hidden === true &&
          byId('save').disabled && byId('scan').disabled && byId('ticket').disabled && !byId('device-hint').hidden) {
        return 'OK Sans périphérique / commandes inactives';
      }
      if (!usb || \(offline)) return byId('link-text').textContent + ' ' + byId('device-hint').textContent;
      const title = byId('model').textContent;
      const link = byId('link-text').textContent;
      const active = byId('active-interface').textContent;
      const image = document.querySelector('.product img');
      if (!image?.naturalWidth || !document.querySelector('nav svg')) return 'assets';
      if (byId('save').disabled || byId('scan').disabled || !title.includes('TP')) return 'controls';
      // A hidden WebKit view can suspend its animation clock indefinitely.
      document.getAnimations().filter(a => a instanceof CSSTransition).forEach(a => a.finish());
      if (Number(getComputedStyle(byId('save')).opacity) < 0.99 || Number(getComputedStyle(image).opacity) < 0.99) return 'transition';
      byId('serial').textContent = 'TP85HV••••••••';
      byId('ssid').value = '';
      byId('wifi-name').textContent = 'Réseau masqué';
      byId('bt-name').textContent = 'Nom masqué';
      byId('device-picker').hidden = true;
      for (const field of ['static-ip', 'gateway', 'netmask']) byId(field).value = '';
      for (const id of ['copy-ip','eth-mask','eth-mac','eth-gateway']) byId(id).textContent = '—';
      return 'OK ' + link + ' / ' + active + ' / Wi-Fi ' + byId('wifi-state').textContent +
        ' / Bluetooth ' + byId('bt-state').textContent;
    })()
    """
    func inspect() {
        view.evaluateJavaScript(query) { result, error in
            let status = result as? String ?? error?.localizedDescription ?? "rendu indisponible"
            if status.hasPrefix("OK ") {
                print(status)
                view.takeSnapshot(with: nil) { image, error in
                    guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                          let png = rep.representation(using: .png, properties: [:]) else {
                        print(error?.localizedDescription ?? "Aperçu impossible")
                        exit(2)
                    }
                    do {
                        try png.write(to: URL(fileURLWithPath: offline ? ".build/absent.png" : ".build/native.png"))
                        print("Rendu WebKit vérifié", Int(image.size.width), Int(image.size.height))
                        exit(0)
                    } catch { print(error); exit(2) }
                }
            } else if Date() > deadline {
                print("Échec du chargement ou de la détection", status)
                exit(1)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { inspect() }
            }
        }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { inspect() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 38) { print("Délai du contrôle dépassé"); exit(3) }
}
