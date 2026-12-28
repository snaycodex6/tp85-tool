'use strict';

const $ = id => document.getElementById(id);
const show = (id, yes) => { $(id).hidden = !yes; };
const text = (id, value) => { $(id).textContent = value; };
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
function bridgeError(code = 'disconnected') {
  return Object.assign(new Error('Réponse indisponible. Relisez les réglages avant tout nouvel envoi.'), { code });
}
function validReply(reply, allowEmpty = false) {
  return typeof reply?.ok === 'boolean' &&
    ((allowEmpty && reply.ok && reply.data === undefined) ||
     (reply.data !== null && typeof reply.data === 'object' && !Array.isArray(reply.data)));
}
// WKWebView returns a promise directly. WebView2 answers on a message event.
function windowsBridge(webview) {
  if (!webview) return null;
  const pending = new Map();
  let sequence = 0;
  webview.addEventListener('message', ({ data }) => {
    const request = pending.get(data?.id);
    if (!request) return;
    pending.delete(data.id);
    clearTimeout(request.timer);
    request.resolve(data.reply);
  });
  return {
    postMessage(body) {
      return new Promise((resolve, reject) => {
        const id = ++sequence;
        const timer = setTimeout(() => {
          pending.delete(id);
          reject(bridgeError('timeout'));
        }, body.action === 'computer_wifi_apply' ? 150000 : 90000);
        pending.set(id, { resolve, timer });
        try { webview.postMessage({ id, body }); }
        catch (error) { clearTimeout(timer); pending.delete(id); reject(error); }
      });
    }
  };
}
const bridge = window.webkit?.messageHandlers?.printer || windowsBridge(window.chrome?.webview);
const state = {
  mode: 'usb', device: null, ip: '', port: 9100, netSerial: '', status: null, devices: [],
  busy: false, polling: false, nextRetry: 0, tab: 'wifi', screen: 'wifi',
  networks: [], scanMessage: '', computerResults: false, pending: null, manualChoice: false, logs: []
};
const labels = {
  network_port: 'Ouverture du port TCP', receipt_settings: 'Signal sonore',
  status: 'Lecture de l’état', scan: 'Recherche des réseaux', switch: 'Changement d’interface',
  test: 'Ticket de test', config_page: 'Page de configuration', info: 'Diagnostic',
  wifi: 'Configuration Wi-Fi', ap: 'Point d’accès', wifi_default: 'Réinitialisation Wi-Fi',
  verify: 'Vérification des réglages', identify: 'Contrôle réseau', discover: 'Recherche Bonjour',
  computer_wifi_signal: 'Mesure du signal Wi-Fi',
  raw_get: 'Lecture manuelle', raw_set: 'Écriture manuelle', raw_do: 'Commande manuelle'
};
const names = {
  model: 'Modèle', serial_no: 'Nº de série', version: 'Micrologiciel', switch_wifi_eth: 'Interface',
  bt_name: 'Nom Bluetooth', bt_status: 'État Bluetooth', bt_connected: 'Connexion Bluetooth',
  wifi_version: 'Version Wi-Fi', wifi_mac: 'MAC Wi-Fi', wifi_mode: 'Mode Wi-Fi', wifi_sta_name: 'Réseau Wi-Fi',
  wifi_sta_auth: 'Sécurité', wifi_sta_encry: 'Chiffrement', wifi_dhcp: 'DHCP Wi-Fi', wifi_sta_ip: 'IP Wi-Fi',
  wifi_wep_keyid: 'Numéro de clé', wifi_gatew: 'Passerelle', wifi_netmask: 'Masque', wifi_ap_name: 'Point d’accès', wifi_ap_ip: 'IP du point d’accès',
  wifi_ap_auth: 'Sécurité du point d’accès', wifi_ap_channel: 'Canal', eth_dhcp: 'DHCP Ethernet',
  eth_mask: 'Masque Ethernet', eth_ip: 'IP Ethernet', eth_gateway: 'Passerelle Ethernet', eth_mac: 'MAC Ethernet'
};
const security = { WPA2PSK: 'WPA2', WPAPSK: 'WPA', OPEN: 'Ouvert', SHARED: 'WEP' };
const connection = () => state.mode === 'usb'
  ? { mode: 'usb', usb_id: state.device?.id || '', session: state.device?.session || '' }
  : { mode: 'net', ip: state.ip, port: state.port, serial: state.netSerial };

function log(message) {
  const hour = new Date().toLocaleTimeString('fr-FR');
  state.logs.push(hour + '  ' + message);
  if (state.logs.length > 200) state.logs.shift();
  text('log', state.logs.join('\n'));
  $('log').scrollTop = $('log').scrollHeight;
}
async function request(action, params = {}) {
  if (!bridge) throw new Error('Ouvrez TP85 Tool pour accéder à l’imprimante.');
  const result = await bridge.postMessage({ action, ...params, verbose: $('verbose').checked });
  if (!validReply(result, action === 'writing' || action === 'copy')) throw bridgeError();
  if (labels[action]) {
    const report = result.ok ? (result.data?.pending ? ' · envoyé' : ' · terminé') : ' · échec';
    log(labels[action] + report + (result.log ? '\n' + result.log : ''));
  }
  if (!result.ok) {
    const error = new Error(result.data?.error || 'Impossible de communiquer avec l’imprimante.');
    error.code = result.data?.code;
    throw error;
  }
  return result.data;
}
function printer(action, params = {}) {
  if (state.mode === 'usb' && !state.device) throw new Error('Choisissez une imprimante USB.');
  return request(action, { ...connection(), ...params });
}

let toastTimer;
function toast(message) {
  text('toast', message);
  show('toast', true);
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => show('toast', false), 3300);
}
function notice(message = '', kind = 'error') {
  show('notice', !!message);
  $('notice').className = kind;
  text('notice-text', message);
  if (message) $('scroll').scrollTop = 0;
}
function screen(name) {
  state.screen = name;
  for (const id of ['wifi', 'tools', 'progress', 'done']) show(id + '-view', id === name);
  if (['wifi', 'tools'].includes(name)) state.tab = name;
  for (const tab of ['wifi', 'tools']) {
    const button = $('show-' + tab);
    if (state.tab === tab) button.setAttribute('aria-current', 'page');
    else button.removeAttribute('aria-current');
  }
  $('scroll').scrollTop = 0;
}
function lock() {
  const enabled = !!state.status && !state.busy;
  document.querySelectorAll('[data-lock]').forEach(node => { node.disabled = state.busy; });
  document.querySelectorAll('[data-connected]').forEach(node => { node.disabled = !enabled; });
  if (state.status?.port_only) {
    for (const id of ['raw-get','raw-set','raw-do','reset','config-page','info']) $(id).disabled = true;
  }
  const blocked = state.mode === 'net' && state.status?.interface === 'eth';
  if (blocked || !hasModule()) for (const id of ['scan', 'save', 'show-list', 'save-ap']) $(id).disabled = true;
  $('check-network').disabled = !enabled;
  show('computer-wifi', canShareWiFi());
  $('check-signal-form').disabled = state.busy || !bridge || !validSSID(signalCandidate(true));
  $('check-signal').disabled = state.busy || !bridge;
  $('switch-interface').disabled = !enabled || state.mode !== 'usb' || !state.status?.interface;
  $('verify').disabled = state.busy;
  $('back').disabled = state.busy;
  $('show-wifi').disabled = state.busy;
  $('show-tools').disabled = state.busy;
}
function hasModule() {
  const s = state.status;
  return !!s && ((s.wifi_module && s.readOK) || s.interface === 'eth');
}
function canShareWiFi() {
  return state.mode === 'usb' && !!state.device?.id && !!state.device.session && hasModule();
}
function canCheckNetwork(s) {
  return state.mode === 'usb' && s?.mode === 'client' && s.readOK && s.ip && (s.raw?.serial_no || s.escpos_serial);
}
function renderLinks(s) {
  function indicator(id, message, kind = '', detail = '') {
    text(id, message);
    $(id).parentElement.className = 'connection-state ' + kind;
    $(id).parentElement.title = detail;
  }
  const client = s?.mode === 'client', ap = s?.mode === 'ap';
  const direct = state.mode === 'net' && client && s.ip && s.ip === state.ip;
  if (s?.interface === 'eth') indicator('wifi-state', 'Désactivé');
  else if (ap) indicator('wifi-state', 'Point d’accès');
  else if (!client || !s.readOK) indicator('wifi-state', 'État inconnu');
  else if (!s.ssid) indicator('wifi-state', 'Sans réseau');
  else if (!s.ip) indicator('wifi-state', 'Sans adresse IP', 'warning');
  else if (direct || s.wifi_link === 'connected') indicator('wifi-state', 'Connectée', 'ready', 'Imprimante joignable sur le réseau au dernier contrôle.');
  else if (s.wifi_link === 'reachable') indicator('wifi-state', 'Port joignable', '', 'Le port d’impression répond, sans identification du périphérique.');
  else if (s.wifi_link === 'different') indicator('wifi-state', 'IP à vérifier', 'warning', 'L’identité du périphérique à cette adresse est différente.');
  else if (s.wifi_link === 'unreachable') indicator('wifi-state', 'Non joignable', 'warning', 'Le port d’impression ne répond pas depuis cet ordinateur.');
  else indicator('wifi-state', 'À vérifier', '', 'Une adresse IP a été lue. La connexion reste à confirmer.');
  show('ssid-line', !!((client || ap) && s.ssid));
  text('ssid-label', ap ? 'Réseau créé' : 'Réseau');
  text('wifi-name', (client || ap) ? s.ssid : '');
  const raw = s?.raw || {};
  const bt = (raw.bt_status || '').toLowerCase();
  const connected = (raw.bt_connected || '').toLowerCase();
  if (bt === 'connected' || ['1', 'true', 'connected'].includes(connected)) indicator('bt-state', 'Connectée', 'ready');
  else if (bt === 'disconnected' || ['0', 'false', 'disconnected'].includes(connected)) indicator('bt-state', 'Déconnectée');
  else if (['off', 'disabled', 'disable'].includes(bt)) indicator('bt-state', 'Désactivé');
  else indicator('bt-state', 'État inconnu', '', 'L’imprimante ne précise pas si un appareil Bluetooth est connecté.');
  const btName = (raw.bt_name || '').trim();
  const hasName = btName && !/^(?:OK|ERROR|FAIL|NG|-|\?)$/i.test(btName);
  text('bt-name', hasName ? btName : '');
  show('bt-line', !!hasName);
  show('test-link', !!canCheckNetwork(s));
  show('check-signal', !!(s?.mode === 'client' && s.readOK && validSSID(s.ssid)));
}
function render(hint = '', phase = '') {
  const s = state.status, usb = state.mode === 'usb';
  document.body.classList.toggle('connected', !!s);
  $('usb').setAttribute('aria-pressed', String(usb));
  $('net').setAttribute('aria-pressed', String(!usb));
  const model = state.device?.name || s?.model || 'TP85 / TP90';
  text('model', /^OXHOO/i.test(model) ? model : 'OXHOO ' + model);
  show('endpoint-line', !usb);
  text('endpoint', usb ? '' : String(state.port));
  text('link-text', phase || (s ? (usb ? 'Connectée en USB' : s.port_only ? 'Port joignable · identité inconnue' : 'Connectée au réseau') :
    usb ? (state.devices.length > 1 ? 'Sélection requise' : 'En attente de connexion') : 'Hors ligne'));
  $('link').className = phase || s?.port_only ? '' : s ? 'ready' : hint ? 'error' : '';
  show('device-picker', usb && state.devices.length > 1);
  show('facts', !!s);
  show('device-hint', !s);
  text('device-hint', hint || (usb ? (state.devices.length > 1 ? 'Sélectionnez l’imprimante à configurer.' :
    'Branchez l’imprimante en USB et allumez-la. La détection est automatique.') : 'Vérifiez l’adresse de l’imprimante et votre réseau.'));
  text('serial', s?.serial || '—');
  renderLinks(s);
  const ethernet = s?.interface === 'eth';
  const ap = s?.mode === 'ap';
  const auth = s?.mode === 'client' && Object.hasOwn(security, s.auth) ? security[s.auth] : '';
  text('interface-label', auth ? 'Sécurité' : 'Interface');
  text('active-interface', auth || (ethernet ? 'Ethernet' : ap ? 'Point d’accès' : s?.interface === 'wifi' ? 'Wi-Fi' : 'Non précisée'));
  document.body.classList.toggle('ethernet', ethernet);
  const ip = (ethernet ? s.eth_ip : s?.ip) || (!usb && s ? state.ip : '');
  text('ip-label', !usb && !ethernet && !s?.ip ? 'IP de connexion' : ethernet ? (s.eth_ip || usb ? 'IP Ethernet' : 'IP de connexion') : ap ? 'IP du point d’accès' : 'IP Wi-Fi');
  text('copy-ip', ip || '—');
  const dhcp = ethernet ? (s.eth_dhcp || '').toLowerCase() : '';
  text('eth-dhcp', ['enable','enabled','1','on','true'].includes(dhcp) ? 'DHCP' :
    ['disable','disabled','0','off','false'].includes(dhcp) ? 'IP fixe' : '—');
  const mask = ethernet ? s.eth_mask || '' : '';
  const parts = mask.split('.');
  const validMask = parts.length === 4 && parts.every(v => /^(0|[1-9][0-9]{0,2})$/.test(v) && +v < 256)
    && /^1+0*$/.test(parts.map(v => (+v).toString(2).padStart(8, '0')).join(''));
  text('eth-mask', validMask ? mask : '—');
  text('eth-gateway', ethernet && s.eth_gateway || '—');
  text('eth-mac', ethernet && s.eth_mac || '—');
  $('copy-ip').title = ip ? 'Copier l’adresse IP' : '';
  $('copy-ip').disabled = !ip;
  show('ethernet', ethernet);
  show('module-warning', !!s && !s.port_only && !hasModule());
  show('activate', usb);
  text('ethernet-help', usb ? 'Le Wi-Fi remplacera la connexion Ethernet.' : 'Branchez l’imprimante en USB pour activer le Wi-Fi.');
  text('switch-interface', ethernet ? 'Activer le Wi-Fi' : 'Activer Ethernet');
  lock();
}
function resetSecrets() {
  for (const id of ['password', 'ap-password', 'raw-value']) $(id).value = '';
  for (const button of document.querySelectorAll('.reveal')) reveal(button, false);
}
function clearNetworks() {
  state.networks = [];
  state.scanMessage = '';
  state.computerResults = false;
  $('networks').replaceChildren();
  show('scan-note', false);
}
function resetForm() {
  $('sta').reset();
  $('ap').reset();
  resetSecrets();
  state.pending = null;
  clearNetworks();
  state.manualChoice = false;
  show('validation', false);
  show('ap-error', false);
  show('result', false);
  text('result', '');
  $('raw-name').value = '';
  $('diagnostic').replaceChildren();
  fields();
  screen('wifi');
  notice();
}
function selectDevice(device) {
  if (state.mode !== 'usb' || (state.device && state.device.id !== device?.id)) resetForm();
  if (state.device?.session !== device?.session) clearNetworks();
  state.device = device;
  state.mode = 'usb';
  state.status = null;
  state.nextRetry = 0;
  $('device').value = device?.id || '';
  render();
}
function listDevices(devices) {
  const changed = devices.map(d => d.id).join('|') !== state.devices.map(d => d.id).join('|');
  state.devices = devices;
  if (changed) {
    const options = devices.map(d => new Option([d.name, d.serial || d.pair].join(' · '), d.id));
    $('device').replaceChildren(new Option('Choisir une imprimante…', ''), ...options);
    $('device').value = state.device?.id || '';
  }
  show('device-picker', state.mode === 'usb' && devices.length > 1);
}
function setStatus(status) {
  state.status = status;
  if (!hasModule()) state.nextRetry = Date.now() + 15000;
  if (state.mode === 'net' && !state.netSerial) state.netSerial = status.raw?.serial_no || '';
  if (!state.manualChoice && status.mode === 'client' && status.ssid) {
    $('ssid').value = status.ssid;
    if (Object.hasOwn(security, status.auth)) $('auth').value = status.auth;
    const raw = status.raw || {};
    if (raw.wifi_wep_keyid) $('wep').value = raw.wifi_wep_keyid;
    if (['TKIP', 'AES'].includes(raw.wifi_sta_encry)) $('cipher').value = raw.wifi_sta_encry;
    $('ipmode').value = raw.wifi_dhcp === 'disable' ? 'static' : 'dhcp';
    if ($('ipmode').value === 'static') {
      $('static-ip').value = status.ip || '';
      $('gateway').value = raw.wifi_gatew || '';
      $('netmask').value = raw.wifi_netmask || '';
    }
    fields();
  }
  render();
}

async function withWriting(fn) {
  try {
    await request('writing', { active: true });
    return await fn();
  } finally {
    // Le pont traite les messages dans l’ordre. Une réponse perdue ne doit
    // pas immobiliser la fenêtre pendant un deuxième délai de 90 secondes.
    request('writing', { active: false }).catch(() => {});
  }
}

async function task(fn, { silent = false } = {}) {
  if (state.busy) return;
  state.busy = true;
  lock();
  if (!silent) notice();
  try {
    await fn();
  } catch (error) {
    if (!state.status || ['absent', 'access', 'busy', 'timeout', 'usb', 'network', 'changed', 'disconnected'].includes(error.code)) {
      state.status = null;
      state.nextRetry = Date.now() + 4500;
      render(error.message);
    }
    if (state.screen === 'progress') screen(state.tab);
    notice(error.message);
  } finally {
    state.busy = false;
    lock();
  }
}

async function refresh(silent = false) {
  if (state.mode === 'usb' && !state.device) return poll(true);
  if (!silent && state.screen === 'done' && state.pending) return task(() => verifyPending(true));
  await task(async () => {
    $('refresh').classList.add('spinning');
    render('', 'Lecture en cours…');
    try {
      setStatus(await printer('status', { links: true }));
      if (silent && $('notice').classList.contains('error')) notice();
      if (!silent) toast('État actualisé.');
    } finally { $('refresh').classList.remove('spinning'); }
  }, { silent });
}
async function poll(force = false) {
  const pending = () => state.screen === 'done' && state.pending && !state.status;
  if (state.busy || state.polling || pending() || state.mode !== 'usb' || $('dialog').open || !bridge) return;
  state.polling = true;
  try {
    const { devices } = await request('detect_usb');
    if (state.busy || pending() || state.mode !== 'usb' || $('dialog').open) return;
    listDevices(devices);
    const previous = state.device;
    const current = devices.find(d => d.id === previous?.id);
    if (!current && previous) {
      selectDevice(null);
      log('Imprimante USB débranchée');
    }
    if (!state.device && devices.length === 1) selectDevice(devices[0]);
    if (current && previous.session !== current.session) {
      resetSecrets();
      selectDevice(current);
    }
    if (!state.device) {
      render();
      if (force && !devices.length) toast('Aucune TP85 ou TP90 détectée.');
      return;
    }
    if ((!state.status || !hasModule()) && (force || Date.now() >= state.nextRetry)) await refresh(true);
  } catch (error) {
    state.status = null;
    render(error.message);
  } finally { state.polling = false; }
}

const dialog = $('dialog');
function panel(id, title, body = '') {
  for (const name of ['confirm', 'networks', 'network', 'log-view', 'diagnostic', 'signal-view']) show(name, name === id);
  text('dialog-title', title);
  text('dialog-body', body);
  dialog.returnValue = '';
  dialog.showModal();
}
function confirmAction(title, body, accept = 'Confirmer', destructive = false) {
  text('accept', accept);
  $('accept').className = destructive ? 'danger' : 'primary';
  panel('confirm', title, body);
  $('cancel').focus();
  return new Promise(resolve => dialog.addEventListener('close', () => resolve(dialog.returnValue === 'accept'), { once: true }));
}
$('close').onclick = $('cancel').onclick = () => {
  stopSignalLive();
  dialog.close();
};
$('accept').onclick = () => dialog.close('accept');
$('dismiss').onclick = () => notice();
$('usb').onclick = () => {
  if (state.mode !== 'usb') selectDevice(null);
  poll(true);
};
$('device').onchange = () => {
  selectDevice(state.devices.find(d => d.id === $('device').value) || null);
  if (state.device) refresh(true);
};
$('refresh').onclick = () => refresh(false);
for (const tab of ['wifi', 'tools']) $('show-' + tab).onclick = () => { notice(); screen(tab); };
$('journal').onclick = () => {
  if (!state.logs.length) text('log', 'Aucune opération enregistrée.');
  panel('log-view', 'Journal de la session');
  $('log').scrollTop = $('log').scrollHeight;
};
$('clear-log').onclick = () => {
  state.logs = [];
  text('log', 'Journal effacé.');
};
async function copy(value, button) {
  if (!value) return toast('Rien à copier.');
  try {
    await request('copy', { text: value });
    if (button) {
      const old = Array.from(button.childNodes);
      button.textContent = 'Copié';
      button.disabled = true;
      setTimeout(() => { button.replaceChildren(...old); button.disabled = false; }, 1400);
    } else toast('Adresse IP copiée.');
  } catch { toast('Copie indisponible.'); }
}
$('copy-log').onclick = () => copy(state.logs.join('\n'), $('copy-log'));
$('copy-ip').onclick = () => copy($('copy-ip').textContent);

function row(title, detail, action, glyph = 'wifi') {
  const button = document.createElement('button');
  const label = document.createElement('span');
  label.textContent = title;
  const meta = document.createElement('small');
  meta.textContent = detail;
  button.append(icon(glyph), label, meta);
  button.onclick = action;
  return button;
}
function errorAt(id, message, field) {
  text(id, message);
  show(id, !!message);
  if (message) {
    if (field) $(field).focus();
    $(id).scrollIntoView({ block: 'nearest' });
  }
}
function ipv4(value) {
  const chunks = value.split('.');
  return chunks.length === 4 && chunks.every(v => /^(0|[1-9][0-9]{0,2})$/.test(v) && +v < 256)
    && +chunks[0] > 0 && +chunks[0] < 224 && +chunks[0] !== 127;
}
let discovery = 0;
$('net').onclick = () => {
  discovery++;
  $('discover').disabled = false;
  $('hosts').replaceChildren();
  show('net-error', false);
  panel('network', 'Connexion réseau', 'Entrez l’adresse de l’imprimante déjà en Wi-Fi ou en Ethernet et son port d’impression TCP (9100 par défaut).');
  $('ip').focus();
};
$('discover').onclick = async () => {
  const generation = ++discovery;
  const current = () => generation === discovery && dialog.open && !$('network').hidden;
  const button = $('discover');
  button.disabled = true;
  show('net-error', false);
  text('hosts', 'Recherche des imprimantes…');
  try {
    const { devices } = await request('discover');
    if (!current()) return;
    const hosts = devices.filter(d => typeof d?.ip === 'string' && ipv4(d.ip))
      .map(d => ({...d, port: d.port ?? 9100}))
      .filter(d => Number.isInteger(d.port) && d.port > 0 && d.port <= 65535);
    if (!hosts.length) text('hosts', 'Aucune imprimante annoncée. Entrez son adresse IP ci-dessus.');
    else $('hosts').replaceChildren(...hosts.map(d => row(d.name, d.ip + ':' + d.port, () => {
      $('ip').value = d.ip;
      $('port').value = d.port;
    }, 'network')));
  } catch (error) { if (current()) text('hosts', error.message); }
  finally { if (current()) button.disabled = false; }
};
$('connect').onsubmit = event => {
  event.preventDefault();
  const typed = $('ip').value.trim();
  const endpoint = typed.match(/^([0-9.]+)\s*:\s*([0-9]{1,5})$/);
  const ip = endpoint ? endpoint[1] : typed;
  const port = Number(endpoint ? endpoint[2] : $('port').value);
  if (!ipv4(ip)) return errorAt('net-error', 'Adresse IPv4 invalide.', 'ip');
  if (!Number.isInteger(port) || port < 1 || port > 65535) return errorAt('net-error', 'Port invalide.', 'port');
  $('ip').value = ip;
  $('port').value = port;
  const direct = $('direct-port').checked;
  dialog.close();
  task(async () => {
    resetForm();
    state.mode = 'net';
    state.ip = ip;
    state.netSerial = '';
    state.port = port;
    state.device = null;
    state.status = null;
    render('', 'Connexion en cours…');
    let result;
    try {
      result = direct ? await printer('network_port') : await printer('status', { links: true });
    } catch (error) {
      // Only a new, manually entered endpoint can fall back to a bare TCP check.
      if (direct || !['disconnected','timeout'].includes(error.code)) throw error;
      result = await printer('network_port');
    }
    setStatus(result);
    screen('tools');
    if (result.port_only) notice('Port ouvert sans identification. Vérifiez l’adresse de l’imprimante avant tout envoi. Actualiser relance la lecture complète.', 'warning');
  });
};
function reveal(button, visible) {
  const field = $(button.getAttribute('aria-controls'));
  field.type = visible ? 'text' : 'password';
  button.replaceChildren(icon(visible ? 'hidden' : 'eye'));
  button.setAttribute('aria-pressed', String(visible));
  const label = field.id === 'raw-value' ? 'la valeur à écrire' : 'le mot de passe';
  button.setAttribute('aria-label', (visible ? 'Masquer ' : 'Afficher ') + label);
}
for (const button of document.querySelectorAll('.reveal')) {
  button.onclick = () => reveal(button, button.getAttribute('aria-pressed') !== 'true');
}
function fields() {
  const auth = $('auth').value;
  show('wep-field', auth === 'SHARED');
  show('encryption', auth.startsWith('WPA'));
  const isStatic = $('ipmode').value === 'static';
  show('static-fields', isStatic);
  if (!isStatic) for (const id of ['static-ip', 'gateway', 'netmask']) $(id).value = '';
  show('password-field', auth !== 'OPEN');
  if (auth === 'OPEN') $('password').value = '';
}
for (let i = 1; i <= 11; i++) $('channel').add(new Option(String(i), String(i), i === 6, i === 6));
$('auth').onchange = $('ipmode').onchange = fields;
$('sta').oninput = () => {
  state.manualChoice = true;
  show('validation', false);
};
$('ssid').addEventListener('input', () => {
  show('scan-note', false);
  $('check-signal-form').disabled = state.busy || !bridge || !validSSID(signalCandidate(true));
});
$('ap').oninput = () => show('ap-error', false);

function progress(title, message) {
  notice();
  screen('progress');
  text('progress-title', title);
  text('progress-help', message);
  text('progress-elapsed', '');
}
function done(title, message, good = false, retry = false) {
  screen('done');
  $('done-icon').className = 'big-icon ' + (good ? 'good' : 'warning');
  $('done-icon').replaceChildren(icon(good ? 'check' : 'info'));
  text('done-title', title);
  text('done-text', message);
  show('check-network', false);
  show('replace-wifi', false);
  show('verify', retry);
  $('back').className = retry ? '' : 'primary';
}
function sameDevice() {
  return state.mode === 'usb' ? state.device?.id : state.ip + ':' + state.port;
}

// Never resend a write after losing USB. Only read until the original device
// reappears. A re-enumerated device has a fresh session even on the same port.
async function waitForDevice({ target, expected, quick = false }) {
  const initial = sameDevice(), duration = quick ? 14000 : 45000;
  const start = performance.now();
  let last = null, lastError = '', matchingReads = 0, stage = 'Redémarrage';
  const timeout = new Error('Délai de vérification atteint.');
  const stopped = new Error('Vérification arrêtée. Les réglages déjà envoyés restent sur l’imprimante.');
  let interrupt;
  const interruption = new Promise((_, reject) => { interrupt = reject; });
  // Bound each read, including the native bridge. Never race an actual write
  // or leave a polling coroutine running when a late answer arrives.
  const read = async operation => {
    const value = await Promise.race([operation, interruption]);
    if (performance.now() - start >= duration) throw timeout;
    return value;
  };
  const display = () => {
    const left = Math.max(0, Math.ceil((duration - (performance.now() - start)) / 1000));
    text('progress-elapsed', stage + ' · ' + left + ' s restantes au maximum');
  };
  const update = value => { stage = value; display(); };
  const timer = setTimeout(() => interrupt(timeout), duration);
  const ticker = setInterval(display, 500);
  $('stop-verification').onclick = () => interrupt(stopped);
  show('stop-verification', !!expected);
  state.status = null;
  render(state.mode === 'usb' ? 'Laissez le câble branché pendant la vérification.' : 'Vérification de la connexion réseau.', 'Reconnexion…');
  try {
    update(quick ? 'Nouvelle lecture' : 'Redémarrage');
    while (true) {
      await read(wait(last || lastError ? 2500 : quick ? 400 : 4000));
      try {
        if (state.mode === 'usb') {
          update('Recherche de l’imprimante USB');
          const { devices } = await read(request('detect_usb'));
          listDevices(devices);
          const device = devices.find(d => d.id === initial);
          if (!device) {
            matchingReads = 0;
            lastError = 'L’imprimante ne s’est pas reconnectée en USB.';
            continue;
          }
          if (state.device?.session !== device.session) {
            clearNetworks();
            matchingReads = 0;
          }
          state.device = device;
        }
        update(expected ? 'Lecture ' + (matchingReads + 1) + ' sur 2' : 'Lecture de l’interface');
        const result = await read(expected ? printer('verify', { expected, links: matchingReads === 1 }) :
          printer('status', { links: true }));
        last = result;
        lastError = '';
        if (target && result.interface === target && (target !== 'wifi' || (result.readOK && result.wifi_module))) {
          setStatus(result);
          return result;
        }
        if (expected) {
          matchingReads = result.verified === true ? matchingReads + 1 : 0;
          if (matchingReads === 2) {
            setStatus(result);
            return result;
          }
          update(matchingReads ? 'Première lecture confirmée' : 'Attente des nouveaux réglages');
        }
      } catch (error) {
        if (error === timeout || error === stopped) throw error;
        matchingReads = 0;
        lastError = error.message;
        if (error.code === 'changed' && state.mode === 'net') break;
        update('Attente de l’imprimante');
      }
    }
  } catch (error) {
    if (error !== timeout) {
      render(error.message);
      throw error;
    }
  } finally {
    clearInterval(ticker);
    clearTimeout(timer);
    $('stop-verification').onclick = null;
    show('stop-verification', false);
  }
  if (last && !lastError) setStatus(last);
  else render(lastError || timeout.message);
  const missing = (last?.missing || []).map(key => names[key] || key);
  const changed = (last?.mismatched || []).map(key => names[key] || key);
  const detail = [missing.length && 'Lecture incomplète pour « ' + missing.join(' », « ') + ' ».',
    changed.length && 'Valeur différente pour « ' + changed.join(' », « ') + ' ».'].filter(Boolean).join(' ');
  throw new Error(lastError || detail || (target ? 'La nouvelle interface n’a pas été confirmée.' :
    matchingReads ? 'Une seule lecture a pu être confirmée.' : timeout.message));
}
async function switchInterface(target) {
  progress(target === 'wifi' ? 'Activation du Wi-Fi' : 'Activation d’Ethernet',
    'L’imprimante va redémarrer. Laissez le câble USB branché.');
  await printer('switch', { confirmed: true, target });
  progress('Reconnexion en USB', 'L’application attend le retour de la même imprimante.');
  await waitForDevice({ target });
  clearNetworks();
  screen(state.tab);
}
function askSwitch(target, purpose = '') {
  const wifi = target === 'wifi';
  return confirmAction(wifi ? 'Activer le Wi-Fi ?' : 'Réactiver Ethernet ?',
    (wifi ? 'La connexion Ethernet sera désactivée.' : 'La connexion Wi-Fi sera désactivée.') +
    ' L’imprimante redémarrera. Laissez le câble USB branché.' + purpose,
    wifi ? 'Activer le Wi-Fi' : 'Activer Ethernet');
}
function switchButton(target) {
  task(async () => {
    if (!await askSwitch(target)) return;
    await withWriting(() => switchInterface(target));
    notice(target === 'wifi' ? 'Interface Wi-Fi active. Choisissez un réseau.' : 'Interface Ethernet active.', 'good');
  });
}
$('activate').onclick = () => searchWiFi();
$('switch-interface').onclick = () => switchButton(state.status?.interface === 'eth' ? 'wifi' : 'eth');

function usableNetwork(net) {
  return validSSID(net.ssid) && Object.hasOwn(security, net.security);
}
function chooseNetwork() {
  const rows = [...state.networks];
  const saved = state.status;
  const hasResults = rows.some(usableNetwork);
  if (!hasResults && saved?.mode === 'client' && validSSID(saved.ssid) && Object.hasOwn(security, saved.auth)) {
    rows.unshift({ ssid: saved.ssid, security: saved.auth, extra: saved.raw?.wifi_sta_encry, saved: true });
  }
  const list = rows.map(net => {
    const known = usableNetwork(net);
    const detail = !validSSID(net.ssid) ? 'Nom incompatible' : !known ? 'Non pris en charge' :
      net.saved ? 'Enregistré' : net.confirmWPA2 ? 'WPA2 à confirmer' : security[net.security];
    const button = row(net.ssid, detail, () => {
      if (!known) return;
      if ($('ssid').value !== net.ssid || $('auth').value !== net.security) {
        $('password').value = '';
        reveal(document.querySelector('[aria-controls="password"]'), false);
      }
      $('ssid').value = net.ssid;
      $('auth').value = net.security;
      const encryption = [net.auth, net.extra].join(' ');
      $('cipher').value = /TKIP/i.test(encryption) && !/AES|CCMP/i.test(encryption) ? 'TKIP' : 'AES';
      state.manualChoice = true;
      show('validation', false);
      if (net.confirmWPA2) text('scan-note', 'Vérifiez que ce réseau personnel accepte WPA2 en 2,4 GHz avant de l’enregistrer.');
      show('scan-note', !!net.confirmWPA2);
      fields();
      dialog.close();
      $(net.security === 'OPEN' ? 'save' : 'password').focus();
    });
    button.disabled = !known;
    return button;
  });
  const manual = row('Autre réseau…', 'Saisie manuelle', () => {
    dialog.close();
    $('ssid').focus();
    $('ssid').select();
  }, 'code');
  if (state.computerResults || !hasResults) {
    const title = state.computerResults ? 'Rechercher depuis l’imprimante' :
      state.scanMessage ? 'Relancer la recherche' : 'Rechercher des réseaux';
    const retry = row(title, '', () => {
      dialog.addEventListener('close', () => searchWiFi(state.computerResults), { once: true });
      dialog.close();
    }, 'scan');
    retry.id = 'scan-again';
    list.push(retry);
  }
  $('networks').replaceChildren(...list, manual);
  panel('networks', 'Réseaux Wi-Fi', state.scanMessage || 'Recherchez les réseaux à proximité ou saisissez le nom du réseau 2,4 GHz.');
  $('networks').scrollTop = 0;
}
function networkRows(data) {
  if (!Array.isArray(data.networks) || !data.networks.every(net =>
    typeof net?.ssid === 'string' && typeof net.security === 'string')) {
    throw Object.assign(new Error('La liste de réseaux est illisible.'), {code:'scan'});
  }
  return data.networks;
}
async function searchWiFi(printerOnly = false) {
  const needsSwitch = state.status?.interface === 'eth';
  let scanned = false;
  await task(async () => {
    if (needsSwitch) {
      if (!await askSwitch('wifi', ' La recherche démarrera ensuite.')) return;
      await withWriting(() => switchInterface('wifi'));
    }
    let rows = [], message = '', computer = false;
    // Ask while the window still has focus, before a long printer scan.
    // A successful host search avoids interrupting an active printer radio.
    if (!printerOnly && canShareWiFi()) {
      progress('Recherche des réseaux', 'Recherche des réseaux Wi-Fi visibles par cet ordinateur…');
      try {
        const nearby = networkRows(await printer('computer_wifi_networks')).filter(usableNetwork);
        if (nearby.length) {
          rows = nearby;
          computer = true;
          message = 'Réseaux détectés par cet ordinateur. Vérifiez que le réseau choisi est disponible en 2,4 GHz près de l’imprimante.';
        } else message = 'Cet ordinateur n’a détecté aucun réseau compatible.';
      } catch (error) {
        if (!['computer_wifi', 'scan', 'cancelled'].includes(error.code)) throw error;
        message = error.code === 'cancelled' ? 'Relancez la recherche avec la fenêtre au premier plan.' : error.message;
      }
    }
    if (!computer) {
      progress('Recherche des réseaux', 'L’imprimante recherche les réseaux à proximité. Cette étape peut prendre 16 secondes.');
      let detail = '';
      try {
        rows = networkRows(await printer('scan'));
        if (rows.some(usableNetwork)) message = 'Réseaux détectés par l’imprimante.';
        else detail = rows.length ? 'Aucun réseau compatible détecté par l’imprimante.' : 'L’imprimante n’a renvoyé aucun réseau.';
      } catch (error) {
        if (!['scan', 'module'].includes(error.code)) throw error;
        detail = error.message;
      }
      if (detail) {
        message = [detail, message].filter(Boolean).join(' ');
        if (state.networks.some(usableNetwork)) {
          rows = state.networks;
          computer = state.computerResults;
          message += ' Dernière liste conservée.';
        }
      }
    }
    if (!rows.some(usableNetwork)) message += ' Vous pouvez saisir le nom du réseau 2,4 GHz manuellement.';
    screen('wifi');
    state.networks = rows;
    state.computerResults = computer;
    state.scanMessage = message;
    scanned = true;
    text('scan-note', message);
    show('scan-note', !rows.some(usableNetwork));
  });
  if (scanned && !dialog.open && !state.busy && state.screen === 'wifi') chooseNetwork();
}
$('scan').onclick = () => searchWiFi();
$('show-list').onclick = chooseNetwork;

function plan(ap) {
  const name = $(ap ? 'ap-name' : 'ssid').value;
  const password = $(ap ? 'ap-password' : 'password').value;
  if (ap) return {
    ssid: name, password, auth: password ? 'WPA2PSK' : 'OPEN',
    ip_ap: $('ap-ip').value.trim(), channel: $('channel').value
  };
  const auth = $('auth').value;
  const isStatic = $('ipmode').value === 'static';
  return {
    ssid: name, password: auth === 'OPEN' ? '' : password, auth,
    encry: $('cipher').value, wep_keyid: $('wep').value,
    static_ip: isStatic ? $('static-ip').value.trim() : '',
    gateway: isStatic ? $('gateway').value.trim() : '',
    netmask: isStatic ? $('netmask').value.trim() : ''
  };
}
async function verifyPending(quick = false) {
  const { expected, acknowledged, device } = state.pending;
  if (device !== sameDevice()) throw new Error('Choisissez l’imprimante utilisée pour cet enregistrement.');
  progress('Vérification des réglages', 'Laissez l’imprimante allumée pendant les deux lectures. Aucun réglage ne sera renvoyé.');
  try {
    const s = await waitForDevice({ expected, quick });
    const details = s.ip ? 'L’imprimante indique l’adresse ' + s.ip + '.' : 'Aucune adresse IP attribuée pour le moment.';
    const saved = 'Réseau « ' + s.ssid + ' » relu deux fois sur l’imprimante.' +
      (s.cipher_unreported && ['WPAPSK', 'WPA2PSK'].includes(expected.wifi_sta_auth)
        ? ' Le module ne précise pas le chiffrement.' : '');
    const ap = expected.wifi_mode === '2';
    if (!acknowledged) {
      done('Confirmation partielle', saved + ' La commande finale n’a pas été confirmée.\n' + details +
        (s.wifi_link === 'connected' ? ' L’imprimante est joignable en Wi-Fi.' : ''), false, true);
    } else {
      done('Réglages enregistrés', saved + '\n' + details +
        (ap ? '' : s.wifi_link === 'connected' ? '\nL’imprimante est joignable en Wi-Fi.' :
        s.ip ? '\nLa connexion au réseau reste à vérifier.' :
        '\nAttendez quelques secondes puis cliquez sur « Vérifier à nouveau » sans renvoyer le mot de passe.'), true, true);
    }
    if (!ap && canCheckNetwork(s)) {
      show('check-network', true);
      $('check-network').disabled = false;
    }
  } catch (error) {
    done('Enregistrement à vérifier',
      error.message + ' « Vérifier à nouveau » relance uniquement la lecture. Aucun réglage ne sera renvoyé.', false, true);
  }
}
function verifyReceipt({ expected, acknowledged }) {
  state.pending = { expected, acknowledged, device: sameDevice() };
  state.manualChoice = false;
  return verifyPending();
}
async function computerWiFiPreview() {
  progress('Wi-Fi de cet ordinateur', 'Vérification du réseau actif et de sa sécurité…');
  const { ssid, auth, encry, manual, confirmWPA2 = false } = await printer('computer_wifi_preview');
  screen('wifi');
  if (!validSSID(ssid)) throw new Error('Nom de réseau incompatible avec l’imprimante.');
  if (typeof manual === 'string' && manual && auth === undefined && encry === undefined) return { ssid, manual };
  if (manual !== undefined || typeof confirmWPA2 !== 'boolean' || (confirmWPA2 && auth !== 'WPA2PSK') ||
      !['OPEN', 'WPAPSK', 'WPA2PSK'].includes(auth) ||
      !(auth === 'OPEN' ? encry === 'NONE' : ['AES', 'TKIP'].includes(encry))) {
    throw new Error('Réseau Wi-Fi incompatible. Choisissez un autre réseau.');
  }
  return { ssid, auth, encry, confirmWPA2 };
}
function validSSID(ssid) {
  return typeof ssid === 'string' && /^[\x20-\x7e]{1,32}$/.test(ssid) && !!ssid.trim() && !ssid.includes('"');
}
function prepareManualWiFi(ssid, message, auth = 'WPA2PSK', encry = 'AES') {
  resetSecrets();
  state.manualChoice = true;
  $('ssid').value = ssid;
  $('auth').value = auth;
  $('cipher').value = encry;
  $('ipmode').value = 'dhcp';
  fields();
  show('validation', false);
  show('scan-note', false);
  screen('wifi');
  notice(message, 'warning');
}
async function useComputerWiFi(replace = false) {
  if (!canShareWiFi() || state.busy) return;
  let manual = false;
  await task(async () => {
    const network = await computerWiFiPreview();
    const { ssid, auth, encry } = network;
    if (!replace && state.status?.mode === 'client' && state.status.ssid === ssid) {
      progress('Vérification de la connexion', 'Ce réseau est déjà enregistré. Contrôle de l’imprimante en Wi-Fi…');
      const current = await printer('status', { links: true });
      setStatus(current);
      if (current.mode === 'client' && current.ssid === ssid && current.wifi_link === 'connected' && current.ip &&
          (!auth || auth === current.auth)) {
        state.pending = null;
        done('Déjà connectée au Wi-Fi', 'L’imprimante est joignable sur « ' + ssid + ' » à l’adresse ' + current.ip +
          '. Aucun mot de passe demandé et aucun réglage modifié.', true);
        show('replace-wifi', true);
        return;
      }
      screen('wifi');
    }
    if (network.manual) {
      prepareManualWiFi(ssid, network.manual);
      manual = true;
      return;
    }
    const preview = '« ' + ssid + ' » · ' + (network.confirmWPA2 ? 'WPA2 à confirmer' : security[auth]) + ' · DHCP';
    if (state.status?.interface === 'eth') {
      if (!await askSwitch('wifi', '\n\nRéseau ' + preview +
        (network.confirmWPA2 ? '. Vérifiez que le réseau accepte WPA2 en 2,4 GHz avant de continuer' : '') +
        '. Le Wi-Fi restera actif même si vous annulez ensuite le partage.')) return;
      await withWriting(() => switchInterface('wifi'));
      // The restarted printer has a new USB session. Bind consent to that session.
      const current = await computerWiFiPreview();
      if (current.ssid !== ssid || current.auth !== auth || current.encry !== encry || current.confirmWPA2 !== network.confirmWPA2) {
        throw new Error('Le réseau Wi-Fi ou sa sécurité a changé pendant le redémarrage. Relancez le partage.');
      }
    }
    resetSecrets();
    show('validation', false);
    show('scan-note', false);
    progress('Wi-Fi de cet ordinateur', preview + '\nLe réseau doit être disponible en 2,4 GHz. Confirmez le partage dans la fenêtre de l’application.');
    // Le dialogue natif contrôle l’autorisation, la clé et la garde pendant l’envoi.
    let receipt;
    try {
      receipt = await printer('computer_wifi_apply', { ssid, auth, encry });
    } catch (error) {
      if (error.code === 'cancelled') {
        screen('wifi');
        notice(error.message, 'warning');
        return;
      }
      if (error.code !== 'wifi_key') throw error;
      prepareManualWiFi(ssid, error.message, auth, encry);
      manual = true;
      return;
    }
    await withWriting(() => verifyReceipt(receipt));
  });
  if (manual) $('password').focus();
}
$('computer-wifi').onclick = () => useComputerWiFi();
$('replace-wifi').onclick = () => useComputerWiFi(true);
function submit(ap) {
  const errorId = ap ? 'ap-error' : 'validation';
  const data = plan(ap);
  if (!state.status || state.busy || !hasModule() || (state.mode === 'net' && state.status.interface === 'eth')) return;
  if (!ap && $('ipmode').value === 'static' && !data.static_ip) {
    return errorAt(errorId, 'Saisissez une adresse IP fixe.', 'static-ip');
  }
  task(async () => {
    try {
      try { await request(ap ? 'validate_ap' : 'validate_wifi', data); }
      catch (error) { return errorAt(errorId, error.message); }
      show(errorId, false);
      const needsSwitch = state.status?.interface === 'eth';
      const target = ap ? 'Créer le point d’accès « ' + data.ssid + ' »' : 'Rejoindre « ' + data.ssid + ' »';
      const warning = [];
      if (needsSwitch) warning.push('La connexion Ethernet sera désactivée et l’imprimante redémarrera.');
      if (data.auth === 'OPEN') warning.push('Ce réseau ouvert ne demande aucun mot de passe.');
      if (state.mode === 'net') warning.push('Sur le réseau local, ces réglages sont envoyés en clair. Préférez l’USB pour le mot de passe.');
      warning.push('Ces réglages remplaceront la configuration Wi-Fi actuelle.' + (state.mode === 'usb' ? ' Laissez le câble USB branché.' : ' La connexion réseau peut être interrompue.'));
      if (!await confirmAction(target + ' ?', warning.join('\n\n'), needsSwitch ? 'Activer et enregistrer' : 'Enregistrer')) return;
      resetSecrets();
      await withWriting(async () => {
        if (needsSwitch) await switchInterface('wifi');
        progress('Enregistrement en cours', 'Les paramètres sont envoyés à l’imprimante.');
        const receipt = await printer(ap ? 'ap' : 'wifi', { ...data, confirmed: true });
        data.password = '';
        await verifyReceipt(receipt);
      });
    } finally {
      data.password = '';
    }
  });
}
$('sta').onsubmit = event => { event.preventDefault(); submit(false); };
$('ap').onsubmit = event => { event.preventDefault(); submit(true); };
$('verify').onclick = () => task(() => verifyPending(true));
$('back').onclick = () => { state.pending = null; screen(state.tab); };
$('test-link').onclick = $('check-network').onclick = event => task(async () => {
  const s = state.status;
  if (!canCheckNetwork(s)) return;
  const summary = state.screen === 'done';
  const button = event.currentTarget;
  const label = button.textContent;
  button.textContent = 'Test en cours…';
  try {
    const result = await request('identify', { mode: 'net', ip: s.ip, port: 9100,
      serial: s.raw?.serial_no || '', escpos_serial: s.escpos_serial || '' });
    if (result.matched !== true) throw new Error('Identité de l’imprimante non confirmée.');
    s.wifi_link = 'connected';
    const message = 'L’imprimante répond sur ' + s.ip + ' au port 9100. Numéro de série confirmé.';
    if (!summary) return notice(message, 'good');
    $('done-icon').className = 'big-icon good';
    $('done-icon').replaceChildren(icon('check'));
    text('done-title', 'Imprimante joignable');
    text('done-text', message + ' Vous pouvez débrancher le câble USB.');
    show('check-network', false);
  } catch (error) {
    s.wifi_link = error.code === 'changed' ? 'different' : error.code === 'network' ? 'unreachable' :
      error.code === 'unverified' ? 'reachable' : 'unknown';
    notice(error.message + ' Aucun réglage modifié.', 'warning');
  } finally {
    button.textContent = label;
    renderLinks(s);
  }
});

const signalState = { ssid: '', timer: null, live: false, pending: false, run: 0 };
const signalMeta = {
  excellent: { label: 'Signal excellent', bars: 4, tone: 'good', hint: 'Emplacement idéal pour l’imprimante.' },
  good: { label: 'Bon signal', bars: 3, tone: 'good', hint: 'Portée fiable pour une imprimante ticket.' },
  fair: { label: 'Signal moyen', bars: 2, tone: 'warn', hint: 'Utilisable, mais des coupures restent possibles en cas d’obstacle ou d’interférences.' },
  weak: { label: 'Signal faible', bars: 1, tone: 'bad', hint: 'Portée limite. Rapprochez l’imprimante du routeur ou ajoutez un répéteur 2,4 GHz.' },
  very_weak: { label: 'Signal très faible', bars: 1, tone: 'bad', hint: 'Signal insuffisant pour une liaison stable. Rapprochez l’imprimante de la borne.' },
  absent: { label: 'Hors de portée', bars: 0, tone: 'bad', hint: 'Ce réseau n’est pas détecté depuis la position actuelle de l’ordinateur. Vérifiez qu’il est actif en 2,4 GHz.' }
};
function printerConfiguredSSID() {
  return state.status?.mode === 'client' && state.status.readOK && validSSID(state.status.ssid) ? state.status.ssid : '';
}
function signalCandidate(preferForm = false) {
  const formSSID = $('ssid').value;
  const printerSSID = printerConfiguredSSID();
  if (preferForm) return validSSID(formSSID) ? formSSID : printerSSID;
  return printerSSID || (validSSID(formSSID) ? formSSID : '');
}
function stopSignalLive() {
  signalState.live = false;
  signalState.run++;
  signalState.pending = false;
  $('signal-refresh').disabled = false;
  $('signal-refresh').classList.remove('spinning');
  if (signalState.timer) {
    clearTimeout(signalState.timer);
    signalState.timer = null;
  }
  $('signal-live').setAttribute('aria-pressed', 'false');
  text('signal-live', 'Suivre en direct');
}
function updateSignalHeader() {
  const printerSSID = printerConfiguredSSID();
  const formSSID = validSSID($('ssid').value) ? $('ssid').value : '';
  text('signal-ssid', signalState.ssid);
  text('signal-origin', printerSSID && signalState.ssid === printerSSID
    ? 'Configuré sur l’imprimante' : 'Réseau saisi dans le formulaire');
  const alt = printerSSID && formSSID && printerSSID !== formSSID
    ? (signalState.ssid === printerSSID ? formSSID : printerSSID) : '';
  show('signal-switch', !!alt);
  if (alt) {
    text('signal-switch', alt === printerSSID ? 'Tester l’imprimante' : 'Tester le champ');
    $('signal-switch').onclick = () => {
      startSignalMeasurement(alt);
    };
  }
}
function renderSignal(data) {
  const meta = signalMeta[data.rating] || signalMeta.absent;
  const found = !!data.found;
  const onlyOtherBand = found && data.found_2ghz === false && data.band && data.band !== '2.4';
  const heroTone = onlyOtherBand ? 'warn' : meta.tone;
  $('signal-hero').className = 'signal-hero ' + heroTone;
  const bars = $('signal-bars').querySelectorAll('span');
  bars.forEach((bar, index) => bar.classList.toggle('on', index < meta.bars));
  text('signal-rating', meta.label);
  const parts = [];
  if (found && Number.isFinite(data.quality)) parts.push(data.quality + ' %');
  if (found && Number.isFinite(data.rssi)) parts.push(data.rssi + ' dBm');
  if (!found) parts.push('Aucune borne détectée');
  text('signal-metrics', parts.join(' · '));

  const compat = $('signal-compat');
  if (!found) {
    compat.className = 'signal-compat bad';
    text('signal-compat', 'Réseau non capté à cette position.');
  } else if (data.found_2ghz === true) {
    compat.className = 'signal-compat good';
    text('signal-compat', 'Disponible en 2,4 GHz (compatible avec l’imprimante).');
  } else if (onlyOtherBand) {
    compat.className = 'signal-compat warn';
    text('signal-compat', 'Détecté uniquement en ' + data.band + ' GHz. L’imprimante nécessite du 2,4 GHz.');
  } else {
    compat.className = 'signal-compat warn';
    text('signal-compat', 'Bande non précisée. Vérifiez que le réseau est actif en 2,4 GHz.');
  }
  show('signal-compat', true);

  const details = [];
  const addDetail = (label, value) => {
    const rowEl = document.createElement('div');
    const term = document.createElement('dt');
    const desc = document.createElement('dd');
    term.textContent = label;
    desc.textContent = value;
    rowEl.append(term, desc);
    details.push(rowEl);
  };
  if (found && data.band) addDetail('Bande', data.band.replace('.', ',') + ' GHz');
  if (found && Number.isFinite(data.channel)) addDetail('Canal', String(data.channel));
  if (found && Number.isFinite(data.rssi)) addDetail('Puissance', data.rssi + ' dBm');
  if (found && Number.isFinite(data.snr)) addDetail('Signal / bruit', data.snr + ' dB');
  if (found && Number.isFinite(data.ap_count)) {
    const count2 = Number.isFinite(data.ap_count_2ghz) ? data.ap_count_2ghz : 0;
    addDetail('Bornes détectées', data.ap_count + (data.band && count2 > 0 ? ' (dont ' + count2 + ' en 2,4 GHz)' : ''));
  }
  addDetail('Cet ordinateur', data.connected ? 'Connecté à ce réseau' : 'Non connecté à ce réseau');
  if (data.best_other_band && Number.isFinite(data.best_other_rssi)) {
    addDetail('Autre bande détectée', data.best_other_band.replace('.', ',') + ' GHz (' + data.best_other_rssi + ' dBm)');
  }
  if (data.measured_at) addDetail('Dernière mesure', data.measured_at);
  $('signal-details').replaceChildren(...details);
  text('signal-hint', onlyOtherBand
    ? 'L’ordinateur capte ce réseau uniquement sur une bande incompatible. Activez la bande 2,4 GHz sur le routeur ou choisissez un réseau 2,4 GHz.'
    : meta.hint);
}
async function measureSignal() {
  if (!bridge || signalState.pending || !validSSID(signalState.ssid)) return;
  const runId = signalState.run;
  const target = signalState.ssid;
  signalState.pending = true;
  $('signal-refresh').disabled = true;
  $('signal-refresh').classList.add('spinning');
  show('signal-error', false);
  try {
    const data = await request('computer_wifi_signal', { ssid: target });
    if (runId !== signalState.run || !dialog.open || $('signal-view').hidden || signalState.ssid !== target) return;
    renderSignal(data);
  } catch (error) {
    if (runId !== signalState.run || !dialog.open || $('signal-view').hidden || signalState.ssid !== target) return;
    text('signal-error', error.message);
    show('signal-error', true);
    stopSignalLive();
  } finally {
    if (runId === signalState.run) {
      signalState.pending = false;
      $('signal-refresh').disabled = false;
      $('signal-refresh').classList.remove('spinning');
    }
    if (signalState.live && runId === signalState.run && dialog.open && !$('signal-view').hidden && !document.hidden) {
      signalState.timer = setTimeout(() => {
        signalState.timer = null;
        if (signalState.live && dialog.open && !$('signal-view').hidden && !document.hidden) measureSignal();
      }, 3000);
    }
  }
}
function openSignalDialog(preferForm = false) {
  const ssid = signalCandidate(preferForm);
  if (!validSSID(ssid)) return;
  startSignalMeasurement(ssid);
}
function startSignalMeasurement(ssid) {
  stopSignalLive();
  signalState.ssid = ssid;
  updateSignalHeader();
  $('signal-hero').className = 'signal-hero';
  $('signal-bars').querySelectorAll('span').forEach(bar => bar.classList.remove('on'));
  text('signal-rating', 'Mesure en cours…');
  text('signal-metrics', '');
  show('signal-compat', false);
  show('signal-error', false);
  $('signal-details').replaceChildren();
  text('signal-hint', 'Placez cet ordinateur près de l’imprimante pour estimer la réception Wi-Fi à cet endroit.');
  panel('signal-view', 'Portée et signal Wi-Fi', 'Mesure réalisée depuis la carte Wi-Fi de cet ordinateur.');
  measureSignal();
}
$('check-signal').onclick = () => openSignalDialog(false);
$('check-signal-form').onclick = () => openSignalDialog(true);
$('signal-refresh').onclick = () => {
  if (signalState.timer) {
    clearTimeout(signalState.timer);
    signalState.timer = null;
  }
  measureSignal();
};
$('signal-live').onclick = () => {
  if (signalState.live) return stopSignalLive();
  signalState.live = true;
  $('signal-live').setAttribute('aria-pressed', 'true');
  text('signal-live', 'Arrêter le suivi');
  if (!signalState.pending) measureSignal();
};
dialog.addEventListener('close', () => { if (!dialog.open) stopSignalLive(); });
document.addEventListener('visibilitychange', () => {
  if (document.hidden && signalState.live) stopSignalLive();
});
function simple(action) {
  task(async () => {
    const result = await printer(action);
    toast(result.message);
  });
}
function destination() {
  return state.mode === 'usb' ? $('model').textContent + ' en USB' : state.ip + ':' + state.port;
}
function receiptSetting(setting) {
  task(async () => {
    const params = { setting, confirmed: true };
    let title = 'Désactiver le bip après la coupe ?';
    if (setting === 'beep') {
      for (const name of ['count', 'duration', 'interval']) {
        const value = $('beep-' + name).value;
        if (!/^[1-9][0-9]{0,2}$/.test(value) || +value > 255) throw new Error('Choisissez des nombres entiers de 1 à 255.');
        params[name] = +value;
      }
      title = 'Activer ' + params.count + (params.count > 1 ? ' bips' : ' bip') + ' après chaque coupe ?';
    } else if (setting === 'volume') {
      params.level = +$('beep-level').value;
      title = 'Régler le volume sur « ' + $('beep-level').selectedOptions[0].textContent + ' » ?';
    }
    const warning = state.status?.port_only ? 'Imprimante non identifiée. ' : '';
    if (!await confirmAction(title, warning + 'Destination ' + destination() + '. Aucun ticket ne sera imprimé par cette commande.', 'Envoyer')) return;
    const result = await withWriting(() => printer('receipt_settings', params));
    notice(result.message, 'warning');
  });
}
$('enable-beep').onclick = () => receiptSetting('beep');
$('disable-beep').onclick = () => receiptSetting('silent');
$('set-volume').onclick = () => receiptSetting('volume');
$('ticket').onclick = () => {
  if (!state.status?.port_only) return simple('test');
  task(async () => {
    if (await confirmAction('Imprimer un ticket de test ?', 'Imprimante non identifiée à ' + destination() + '.', 'Imprimer'))
      toast((await printer('test')).message);
  });
};
$('config-page').onclick = () => simple('config_page');
$('info').onclick = () => task(async () => {
  progress('Diagnostic', 'Lecture des informations Wi-Fi et Ethernet disponibles.');
  const data = await printer('info');
  setStatus(data);
  screen('tools');
  const list = [];
  for (const [key, label] of Object.entries(names)) {
    const value = data.raw?.[key];
    if (!value) continue;
    const div = document.createElement('div'), term = document.createElement('dt'), description = document.createElement('dd');
    term.textContent = label;
    description.textContent = value;
    div.append(term, description);
    list.push(div);
  }
  $('diagnostic').replaceChildren(...list);
  panel('diagnostic', 'Informations de l’imprimante', list.length
    ? 'Valeurs renvoyées par le micrologiciel.' : 'Aucune information renvoyée par le micrologiciel.');
});
$('reset').onclick = () => task(async () => {
  if (!await confirmAction('Réinitialiser le Wi-Fi ?', 'Les réglages Wi-Fi de cette imprimante seront effacés.', 'Réinitialiser', true)) return;
  const result = await withWriting(() => printer('wifi_default', { confirmed: true }));
  resetForm();
  state.status = null;
  state.nextRetry = Date.now() + 5000;
  render('Patientez pendant le redémarrage du module Wi-Fi.');
  notice(result.message, 'warning');
});
for (const verb of ['get', 'set', 'do']) {
  $('raw-' + verb).onclick = () => task(async () => {
    reveal($('raw-reveal'), false);
    const name = $('raw-name').value.trim();
    if (!/^[a-zA-Z0-9_]{1,64}$/.test(name)) throw new Error('Indiquez le nom du paramètre ou de la commande.');
    if (verb !== 'get' && !await confirmAction('Envoyer « ' + name + ' » ?', 'Cette commande peut modifier les réglages ou redémarrer l’imprimante.', 'Envoyer', true)) return;
    show('result', false);
    const value = verb === 'set' ? $('raw-value').value : '';
    $('raw-value').value = '';
    const send = () => printer('raw_' + verb, { name, value, confirmed: true });
    const data = verb === 'get' ? await send() : await withWriting(send);
    text('result', data.result || 'Réponse vide.');
    show('result', true);
    $('result').scrollIntoView({ block: 'nearest' });
  });
}

fields();
render('', 'Détection en cours…');
if (bridge) {
  poll();
  setInterval(() => poll(), 1600);
  window.addEventListener('focus', () => poll());
} else {
  render('Ouvrez TP85 Tool pour accéder aux périphériques USB.');
  notice('Cette interface fonctionne dans l’application TP85 Tool sur macOS et Windows.', 'warning');
}

// A downloaded update may restart the window only before the first edit.
// Otherwise the new binary takes over on the next launch.
let editedForUpdate = false;
document.addEventListener('input', () => { editedForUpdate = true; }, true);
function prepareUpdateRestart() {
  if (editedForUpdate || state.busy || state.polling || state.pending || dialog.open ||
      signalState.pending || state.screen !== 'wifi' || state.mode !== 'usb') return false;
  state.busy = true;
  document.body.inert = true;
  return true;
}
