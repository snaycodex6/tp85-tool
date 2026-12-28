'use strict';
// Both engines use simulated transports, including simulated network discovery.
const { chromium } = require('playwright-core');
const assert = require('node:assert/strict');
const path = require('node:path');
const readline = require('node:readline');
const cp = require('node:child_process');
const url = require('node:url').pathToFileURL(path.resolve('tp85ui.html')).href;
const password = 'Test-unique-662845';
const windows = process.argv.includes('--windows');
let passed = 0;
async function scenario(browser, name, fn, initial = {}) {
  const page = await browser.newPage({ viewport: {width:990, height:670}, reducedMotion:'reduce' });
  const mock = cp.spawn(windows ? 'Tests/windows-engine.sh' : '.build/tests', ['--simulate'],
    { stdio: ['pipe', 'pipe', 'inherit'] });
  const queue = [];
  let failure, stopping = false, finished = false;
  function fail(reason) {
    if (failure || finished) return;
    failure = new Error(`Simulateur ${windows ? 'Windows' : 'Mac'} : ${reason}`);
    for (const {timer,reject} of queue.splice(0)) {
      clearTimeout(timer);
      reject(failure);
    }
    // Interrupt a page.evaluate waiting for a bridge reply as well.
    page.close().catch(()=>{});
  }
  mock.on('error', () => fail('démarrage impossible'));
  const closed = new Promise(resolve => mock.once('close', (code,signal) => {
    if (!stopping || code !== 0) fail(`arrêt inattendu (${signal || code})`);
    resolve();
  }));
  mock.stdin.on('error', () => fail('écriture impossible'));
  const lines = readline.createInterface({input:mock.stdout});
  lines.on('error', () => fail('lecture impossible'));
  lines.on('line', line => {
    if (!queue.length) return fail('réponse inattendue');
    let reply;
    try { reply = JSON.parse(line); }
    catch { return fail('réponse JSON invalide'); }
    const {timer,resolve} = queue.shift();
    clearTimeout(timer);
    resolve(reply);
  });
  const post = body => new Promise((resolve,reject) => {
    if (failure) return reject(failure);
    if (stopping || finished) return reject(new Error('Simulateur arrêté'));
    const timer = setTimeout(()=>fail('délai de réponse dépassé'),10000);
    queue.push({timer,resolve,reject});
    mock.stdin.write(JSON.stringify(body) + '\n');
  });
  // Only the simulated host knows the synthetic Wi-Fi key. Exercise the
  // regular simulated USB transport and receipt verification on both engines.
  const share = { profile:{ssid:'  Boutique  ',auth:'WPA2PSK',encry:'AES'}, requests:[] };
  const host = async body => {
    if (initial.nativeWifi && body.action.startsWith('computer_wifi_')) {
      const reply = await post(body);
      assert(!JSON.stringify(reply).includes('fake-sharing-key-42'));
      return reply;
    }
    if (body.action === 'computer_wifi_networks') {
      return share.nearbyError ? {ok:false, data:{code:'computer_wifi',error:share.nearbyError}}
        : {ok:true, data:{networks:share.nearby || []}};
    }
    const preview = body.action === 'computer_wifi_preview';
    if (!preview && body.action !== 'computer_wifi_apply') return post(body);
    share.requests.push(body);
    const code = preview ? share.previewError : share.applyError;
    if (code) return {ok:false,data:{code,error:'Simulation ' + code}};
    if (preview) {
      share.preview = body;
      return {ok:true,data:share.profile};
    }
    if (share.preview?.usb_id !== body.usb_id || share.preview.session !== body.session) {
      return {ok:false,data:{code:'changed',error:'Session USB différente de l’aperçu'}};
    }
    return post({...body, action:'wifi', confirmed:true, password:body.auth === 'OPEN' ? '' : password});
  };
  const fixture = async params => (await post({ action:'_fixture', ...params })).data;
  const errors = [];
  const consoleText = [];
  page.on('pageerror', e => errors.push(e.message));
  page.on('console', message => consoleText.push(message.text()));
  page.setDefaultTimeout(4500);
  try {
    await fixture(initial);
    await page.exposeFunction('sendToMock', host);
    await page.addInitScript(useWebView2 => {
      window.actions = [];
      const send = body => {
        if (body.action === 'verify' && ['password','ap-password','raw-value'].some(id=>$(id).value)) {
          throw Error('Secret encore présent pendant la relecture');
        }
        if (body.action !== 'detect_usb') actions.push(body.action === 'writing' ? body.active : body.action);
        return window.sendToMock(body);
      };
      if (useWebView2) {
        const channel = new EventTarget();
        channel.postMessage = async ({ id, body }) => {
          const reply = await send(body);
          channel.dispatchEvent(new MessageEvent('message', { data: { id, reply } }));
        };
        window.chrome.webview = channel;
      } else {
        window.webkit = { messageHandlers: {printer: {postMessage: send}} };
      }
      // Compress only the printer's restart delay, not input or dialog events.
      const now = Date.now.bind(Date), start = now(), timer = window.setTimeout.bind(window);
      Date.now = () => start + (now() - start) * 90;
      window.setTimeout = (fn, ms, ...args) => timer(fn,
        [400,2500,4000].includes(ms) ? 14 : ms === 45000 ? 900 : ms === 14000 ? 500 : ms, ...args);
    }, windows);
    await page.goto(url);
    if (initial.power !== false && !initial.multi) await page.waitForSelector('body.connected #save:enabled');
    await page.evaluate(() => actions.length = 0);
    await fn(page, fixture, share);
    assert.deepEqual(errors, []);
    assert(!consoleText.join(' ').includes(password));
    const leaks = await page.evaluate(value => document.querySelector('#log').textContent.includes(value)
      || (location.protocol !== 'file:' && (JSON.stringify(localStorage) + JSON.stringify(sessionStorage)).includes(value)), password);
    assert.equal(leaks, false);
    // Drain stdout through EOF before reporting success, including late errors.
    stopping = true;
    mock.stdin.end();
    const deadline = setTimeout(()=>mock.kill('SIGKILL'),1500);
    try { await closed; } finally { clearTimeout(deadline); }
    if (failure) throw failure;
    console.log('✓',name);
    passed++;
  } catch (e) {
    if (failure) throw failure;
    await page.screenshot({path:'.build/ui-failure.png'}).catch(()=>{});
    console.error(name,errors);
    throw e;
  } finally {
    finished = true;
    for (const {timer} of queue) clearTimeout(timer);
    lines.close();
    if (!stopping) {
      mock.stdin.end();
      mock.kill('SIGKILL');
    }
    await page.close().catch(()=>{});
  }
}
async function checkActions(page, expected) {
  await page.waitForFunction(() => !state.busy);
  assert.deepEqual(await page.evaluate(() => actions.splice(0)), expected);
}
async function filled(page, name='Boutique') {
  await page.fill('#ssid', name);
  await page.fill('#password', password);
}
async function save(page) {
  await page.click('#save');
  await page.click('#accept');
}
async function run() {
  const browser = await chromium.launch({executablePath:process.env.CHROMIUM || undefined});
  try {
    await scenario(browser, 'RJ45, adresse copiable et effacement des paramètres obsolètes', async p=>{
      assert.equal(await p.textContent('#copy-ip'),'192.168.10.32');
      assert(await p.isEnabled('#copy-ip'));
      assert.equal(await p.textContent('#eth-mask'),'255.255.255.0');
      assert.equal(await p.textContent('#eth-gateway'),'192.168.10.1');
      assert.equal(await p.textContent('#eth-dhcp'),'DHCP');
      assert.equal(await p.textContent('#eth-mac'),'02:00:00:00:00:32');
      await p.evaluate(()=>{
        state.status = {interface:'eth',eth_mask:'255.1.0.0',eth_dhcp:'disable'};
        render();
      });
      assert.equal(await p.textContent('#eth-mask'),'—');
      assert.equal(await p.textContent('#eth-dhcp'),'IP fixe');
      assert(await p.isDisabled('#copy-ip'));
      await p.evaluate(()=>{state.status={interface:'wifi'};render();});
      assert(await p.isHidden('#eth-mask'));
      assert.equal(await p.textContent('#eth-mac'),'—');
    });
    await scenario(browser, 'Redémarrage automatique uniquement au repos', async p=>{
      await p.waitForFunction(()=>!state.polling && !state.busy);
      assert.equal(await p.evaluate(()=>{
        state.busy=true;
        const blocked = !prepareUpdateRestart();
        state.busy=false;
        return blocked && prepareUpdateRestart() && document.body.inert;
      }),true);
    });
    await scenario(browser, 'Aucun redémarrage après saisie', async p=>{
      await p.fill('#ssid','Boutique');
      assert.equal(await p.evaluate(()=>prepareUpdateRestart()),false);
    });
    await scenario(browser, 'Changement de réseau pendant une mesure Wi-Fi', async p=>{
      await p.fill('#ssid', 'AutreReseau');
      await p.evaluate(()=>{
        const original = window.sendToMock;
        window.measures = [];
        window.sendToMock = body => body.action === 'computer_wifi_signal'
          ? new Promise(resolve => measures.push(resolve)) : original(body);
      });
      await p.click('#check-signal');
      await p.waitForFunction(()=>measures.length === 1);
      await p.click('#signal-switch');
      await p.waitForFunction(()=>measures.length === 2, null, {timeout:2000});
      await p.evaluate(()=>measures[0]({ok:false,data:{error:'ancienne mesure'}}));
      await p.waitForFunction(()=>document.querySelector('#signal-refresh').disabled);
      await p.evaluate(()=>measures[1]({ok:true,data:{found:false,rating:'absent'}}));
      await p.waitForFunction(()=>document.querySelector('#signal-rating').textContent === 'Hors de portée');
      assert.equal(await p.textContent('#signal-ssid'), 'AutreReseau');
      assert(await p.isHidden('#signal-error'));
    },{mode:'wifi',client:true,ssid:'Boutique',auth:'WPA2PSK'});
    await scenario(browser, 'Branchement, retrait, nouvelle détection, effacement des secrets', async(p,f) => {
      await p.waitForSelector('#device-hint');
      assert(await p.isHidden('#computer-wifi'));
      assert(await p.isDisabled('#save'));
      await f({power:true});
      await p.evaluate(()=>poll());
      await p.waitForSelector('body.connected');
      await filled(p);
      await f({power:false});
      await p.evaluate(()=>poll());
      await p.waitForSelector('body:not(.connected)');
      assert.equal(await p.inputValue('#password'),'');
      assert(await p.isDisabled('#save'));
      await f({power:true});
      await p.evaluate(()=>poll());
      await p.waitForSelector('body.connected');
    }, {power:false});
    await scenario(browser, 'Choix obligatoire en présence de deux imprimantes', async p=>{
      await p.waitForSelector('#device-picker');
      assert(await p.isHidden('#computer-wifi'));
      assert(await p.isDisabled('#save'));
      await p.selectOption('#device',{index:2});
      await p.waitForSelector('#save:enabled');
      assert((await p.inputValue('#device')).includes('0002'));
    }, {multi:true});
    await scenario(browser, 'Saisie USB, activation, deux redémarrages et vérification réseau', async(p,f)=>{
      await p.click('#journal');
      await p.check('#verbose');
      await p.click('#close');
      await filled(p,'  Boutique  ');
      await save(p);
      await p.waitForSelector('#done-icon.good');
      assert.match(await p.textContent('#done-title'), /enregistrés/);
      assert.equal(await p.inputValue('#password'), '');
      await checkActions(p, ['validate_wifi',true,'switch','status','wifi','verify','verify',false]);
      await p.click('#check-network');
      await p.waitForFunction(()=>document.querySelector('#done-title').textContent.includes('joignable'));
      assert.deepEqual((await f()).commands,['status','validate_wifi','switch','status','wifi','verify','verify','identify']);
    },{ip:'192.168.10.81'});
    await scenario(browser, 'Recherche après bascule, dédoublonnage et sélection WPA2', async(p,f)=>{
      await p.click('#scan');
      await p.click('#accept');
      await p.waitForSelector('#networks button');
      await checkActions(p, [true,'switch','status',false,'computer_wifi_networks','scan']);
      assert.equal(await p.locator('#networks button').count(),3);
      await p.locator('#networks button').first().click();
      assert.equal(await p.inputValue('#ssid'),'Cafe');
      assert.equal(await p.inputValue('#auth'),'WPA2PSK');
      await p.click('#show-list');
      await p.waitForSelector('#networks button');
      await checkActions(p, []);
      assert.equal(await p.locator('#networks button').count(),3);
      await p.click('#close');
      assert(!(await f()).commands.includes('wifi'));
    });
    await scenario(browser, 'Annulation et validation avant toute écriture', async(p,f)=>{
      await p.click('#activate');
      await p.keyboard.press('Escape');
      await p.fill('#ssid','Vente');
      await p.fill('#password','trop');
      await p.click('#save');
      await p.waitForSelector('#validation');
      assert(!(await f()).commands.includes('switch'));
      await p.fill('#password',password);
      await p.click('#save');
      await p.click('#cancel');
      await p.waitForSelector('#save:enabled');
      assert(!(await f()).commands.includes('wifi'));
      assert.equal(await p.inputValue('#password'), password);
      await checkActions(p, ['validate_wifi','validate_wifi']);
    });
    await scenario(browser, 'Relecture non conforme, nouvel essai sans réécriture', async(p,f)=>{
      await filled(p);
      await save(p);
      await p.waitForSelector('#done-icon.warning');
      await f({ssid:'Boutique'});
      await p.click('#verify');
      await p.waitForSelector('#done-icon.good');
      const commands = (await f()).commands;
      assert.equal(commands.filter(a=>a==='wifi').length,1);
      assert(commands.filter(a=>a==='verify').length >= 2);
    },{mode:'wifi',ignore:['wifi_sta_name']});
    await scenario(browser, 'TP85H sur Wi-Fi confirmé, chiffrement vide et Bluetooth non renseigné', async(p,f)=>{
      await filled(p);
      await save(p);
      await p.waitForSelector('#done-icon.good');
      await checkActions(p,['validate_wifi',true,'wifi','verify','verify',false]);
      assert.match(await p.textContent('#done-text'),/ne précise pas le chiffrement/);
      assert.match(await p.textContent('#done-text'),/joignable en Wi-Fi/);
      assert.equal(await p.textContent('#wifi-state'),'Connectée');
      assert.equal(await p.textContent('#wifi-name'),'Boutique');
      assert.equal(await p.textContent('#bt-state'),'État inconnu');
      assert.equal(await p.textContent('#bt-name'),'TP85H');
      await p.click('#back');
      if (process.env.TP85_CAPTURE_UI) await p.screenshot({path:'.build/wifi-links.png'});
      await p.click('#test-link');
      await checkActions(p,['identify']);
      assert.match(await p.textContent('#notice-text'),/confirmé/);
      await f({link:'different',btStatus:'connected'});
      await p.click('#refresh');
      await checkActions(p,['status']);
      assert.equal(await p.textContent('#bt-state'),'Connectée');
      assert.equal(await p.textContent('#wifi-state'),'IP à vérifier');
      await f({link:'unreachable',btStatus:'disconnected',ssid:'<img src=x>   123456789012345678'});
      await p.click('#refresh');
      await checkActions(p,['status']);
      assert.equal(await p.textContent('#bt-state'),'Déconnectée');
      assert.equal(await p.textContent('#wifi-state'),'Non joignable');
      assert.equal(await p.locator('#wifi-name img').count(),0);
      await p.setViewportSize({width:790,height:555});
      await p.emulateMedia({colorScheme:'dark'});
      if (process.env.TP85_CAPTURE_UI) await p.screenshot({path:'.build/wifi-links-small.png'});
      assert(await p.evaluate(()=>document.querySelector('aside').scrollWidth <= document.querySelector('aside').clientWidth));
      await f({power:false});
      await p.evaluate(()=>poll());
      await p.waitForSelector('#device-hint');
      assert.equal(await p.textContent('#wifi-name'),'');
      assert.equal(await p.textContent('#bt-name'),'');
      assert(await p.isHidden('#test-link'));
    },{mode:'wifi',link:'connected',btName:'TP85H',ip:'192.168.10.81',cipher:''});
    await scenario(browser, 'Même réseau déjà joignable, aucune clé ni écriture sans reconfiguration volontaire',async(p,f,share)=>{
      await p.click('#computer-wifi');
      await p.waitForSelector('#replace-wifi');
      assert.match(await p.textContent('#done-title'),/Déjà connectée/);
      await checkActions(p,['computer_wifi_preview','status']);
      assert.equal(share.requests.length,1);
      assert(!(await f()).commands.includes('wifi'));
      share.applyError = 'cancelled';
      await p.click('#replace-wifi');
      await checkActions(p,['computer_wifi_preview','computer_wifi_apply']);
      assert(!(await f()).commands.includes('wifi'));
    },{mode:'wifi',client:true,ssid:'  Boutique  ',auth:'WPA2PSK',ip:'192.168.10.81',link:'connected'});
    await scenario(browser, 'Deux lectures suffisent sans adresse IP, sans fausse connexion', async(p,f)=>{
      await filled(p);
      await save(p);
      await p.waitForSelector('#done-icon.good');
      await checkActions(p,['validate_wifi',true,'wifi','verify','verify',false]);
      assert.equal(await p.textContent('#wifi-state'),'Sans adresse IP');
      assert(await p.isHidden('#check-network'));
      await f({ip:'192.168.10.81',link:'connected'});
      await p.click('#verify');
      await checkActions(p,['verify','verify']);
      assert.equal(await p.textContent('#wifi-state'),'Connectée');
    },{mode:'wifi'});
    for (const blocked of ['verify','detect_usb']) await scenario(browser, 'Lecture bloquée, arrêt ou délai et réponse tardive ignorée pour ' + blocked, async(p,f)=>{
      await p.evaluate(name=>{
        const send = window.sendToMock;
        window.sendToMock = body=>{
          if (state.pending && body.action === name && !window.resumeRead) {
            return new Promise(resolve=>{ window.resumeRead = () => resolve({ok:true,data:{devices:[],verified:true}}); });
          }
          return send(body);
        };
      },blocked);
      await filled(p);
      await save(p);
      await p.waitForFunction(()=>!!window.resumeRead);
      assert(await p.isVisible('#stop-verification'));
      assert.match(await p.textContent('#progress-elapsed'),/s restantes/);
      if (blocked==='verify') await p.click('#stop-verification');
      await p.waitForSelector('#done-icon.warning');
      assert.match(await p.textContent('#done-text'),blocked==='verify'?/arrêtée/:/Délai/);
      assert(await p.isEnabled('#verify'));
      assert(await p.isHidden('#stop-verification'));
      assert(await p.evaluate(()=>!state.busy && !state.status && actions.at(-1)===false));
      await p.click('#verify');
      await p.waitForSelector('#done-icon.good');
      await p.evaluate(async()=>{ await resumeRead(); await wait(60); });
      assert.equal(await p.textContent('#done-title'),'Réglages enregistrés');
      assert.equal(await p.textContent('#wifi-name'),'Boutique');
      assert.equal((await f()).commands.filter(a=>a==='wifi').length,1);
    },{mode:'wifi'});
    await scenario(browser, 'Refus sur la clé, aucune confirmation positive', async(p,f)=>{
      await filled(p);
      await save(p);
      await p.waitForSelector('#notice.error:not([hidden])');
      assert.match(await p.textContent('#notice-text'), /refusé/);
      await checkActions(p, ['validate_wifi',true,'wifi',false]);
      assert(!(await f()).commands.includes('verify'));
      assert.equal(await p.inputValue('#password'), '');
    },{mode:'wifi',refuse:['wifi_sta_password']});
    await scenario(browser, 'Réseau ouvert, champs IP fixe et clé effacée', async p=>{
      await filled(p);
      await p.selectOption('#auth','OPEN');
      assert.equal(await p.inputValue('#password'),'');
      assert(await p.isHidden('#password-field'));
      await p.selectOption('#ipmode','static');
      await p.click('#save');
      await p.waitForSelector('#validation');
      await p.fill('#static-ip','192.168.10.120');
      await p.fill('#gateway','192.168.10.1');
      await p.fill('#netmask','255.255.255.0');
      await save(p);
      await p.waitForSelector('#done-icon.good');
      assert.match(await p.textContent('#done-text'),/192\.168\.10\.120/);
    },{mode:'wifi'});
    await scenario(browser, 'Ouverture de la liste sans recherche, même avant le premier scan', async p=>{
      await p.click('#show-list');
      await p.waitForSelector('#scan-again');
      await checkActions(p, []);
      await p.click('#scan-again');
      await p.waitForSelector('#confirm');
      await p.click('#cancel');
      await checkActions(p, []);
    });
    await scenario(browser, 'Réseau enregistré distinct des résultats et sécurité personnelle à confirmer', async(p,f,share)=>{
      await p.click('#show-list');
      assert.match(await p.textContent('#networks'),/Enregistré/);
      assert(await p.isVisible('#scan-again'));
      await checkActions(p,[]);
      share.nearby = [{ssid:'Autre',security:'WPA2PSK',extra:'AES',confirmWPA2:true}];
      await p.click('#scan-again');
      await p.waitForSelector('#networks button:has-text("Autre"):has-text("WPA2")');
      assert.match(await p.textContent('#networks'),/WPA2 à confirmer/);
      await p.locator('#networks button').first().click();
      assert.match(await p.textContent('#scan-note'),/accepte WPA2/);
      assert(await p.isVisible('#scan-note'));
      await checkActions(p,['computer_wifi_networks']);
      assert(!(await f()).commands.includes('wifi'));
    },{mode:'wifi',client:true,ssid:'Boutique',auth:'WPA2PSK'});
    await scenario(browser, 'Scan vide, liste réouverte sans nouveau scan et saisie manuelle', async p=>{
      await p.click('#scan');
      await p.waitForSelector('#scan-again');
      await checkActions(p,['computer_wifi_networks','scan']);
      assert.match(await p.textContent('#dialog-body'), /aucun réseau/);
      await p.click('#close');
      await p.click('#show-list');
      await p.waitForSelector('#scan-again');
      await checkActions(p,[]);
      await p.locator('#networks button').last().click();
      assert(await p.isVisible('#scan-note'));
      assert(await p.isVisible('#ssid'));
      await filled(p);
      await save(p);
      await p.waitForSelector('#done-icon.good');
    },{mode:'wifi',scan:''});
    await scenario(browser, 'Choix et enregistrement après scan avec en-tête, séparateurs et chiffrement combiné', async(p,f)=>{
      await p.click('#scan');
      await p.waitForSelector('#networks button');
      await checkActions(p,['computer_wifi_networks','scan']);
      assert.equal(await p.locator('#networks button').count(),4);
      await p.locator('#networks button').nth(1).click();
      assert.equal(await p.inputValue('#ssid'),'  Atelier  ');
      assert.equal(await p.inputValue('#auth'),'WPAPSK');
      assert.equal(await p.inputValue('#cipher'),'TKIP');
      await p.fill('#password',password);
      await p.click('[aria-controls="password"]');
      await p.click('#show-list');
      await p.locator('#networks button').first().click();
      assert.equal(await p.inputValue('#ssid'),'Cafe, Bar');
      assert.equal(await p.inputValue('#password'),'');
      assert.equal(await p.getAttribute('#password','type'),'password');
      assert.equal(await p.inputValue('#auth'),'WPA2PSK');
      assert.equal(await p.inputValue('#cipher'),'AES');
      await p.fill('#password',password);
      await save(p);
      await p.waitForSelector('#done-icon.good');
      assert.equal((await f()).commands.filter(a=>a==='scan').length,1);
      assert.equal((await f()).commands.filter(a=>a==='wifi').length,1);
    },{mode:'wifi',ip:'192.168.10.81',scan:'No.\tSSID\tSecurity\r\n1,"Cafe, Bar",WPA2/WPA3-Personal,AES\r\n2;  Atelier  ;WPA-PSK/TKIP\r\n3\tSalon\tWPA2-PSK/AES\r\n'});
    await scenario(browser, 'Liste immédiate de l’ordinateur conservée si le module refuse la recherche', async(p,f,share)=>{
      share.nearby = [{ssid:'  Local  ',security:'WPA2PSK',extra:'AES'}];
      await filled(p);
      await p.click('#scan');
      await p.waitForSelector('#networks button');
      if (process.env.TP85_CAPTURE_UI) await p.screenshot({path:'.build/networks-computer.png'});
      assert.match(await p.textContent('#dialog-body'), /ordinateur/);
      await checkActions(p,['computer_wifi_networks']);
      await p.click('#scan-again');
      await p.waitForSelector('#networks button:has-text("Local")');
      assert.match(await p.textContent('#dialog-body'), /conservée/);
      await p.locator('#networks button').first().click();
      assert.equal(await p.inputValue('#ssid'),'  Local  ');
      assert.equal(await p.inputValue('#password'),'');
      assert.equal(await p.inputValue('#auth'),'WPA2PSK');
      await checkActions(p,['scan']);
      assert.deepEqual(share.requests, []);
      assert(!(await f()).commands.includes('wifi'));
    },{mode:'wifi',refuse:['wifi_scan']});
    await scenario(browser, 'Accès Wi-Fi refusé, réouverture puis relance volontaire', async(p,f,share)=>{
      share.nearbyError = 'Autorisation de localisation refusée.';
      await p.click('#scan');
      await p.waitForSelector('#scan-again');
      assert.match(await p.textContent('#dialog-body'), /localisation/);
      if (process.env.TP85_CAPTURE_UI) await p.screenshot({path:'.build/networks-empty.png'});
      await p.click('#close');
      await p.click('#show-list');
      await checkActions(p,['computer_wifi_networks','scan']);
      await f({scan:'1\tNouveau\tOPEN\r\n'});
      await p.click('#scan-again');
      await p.waitForSelector('#networks button:has-text("Nouveau")');
      await checkActions(p,['computer_wifi_networks','scan']);
      await p.locator('#networks button').first().click();
      assert.equal(await p.inputValue('#ssid'),'Nouveau');
      assert(await p.isHidden('#scan-note'));
    },{mode:'wifi',scan:''});
    await scenario(browser, 'Traitement des noms réseau comme texte et refus WPA3', async p=>{
      await p.click('#scan');
      await p.waitForSelector('#networks button');
      assert.equal(await p.locator('#networks img').count(),0);
      assert(await p.locator('#networks button').first().isDisabled());
      await p.locator('#networks button').nth(1).click();
      assert.equal(await p.inputValue('#ssid'), '<img src=x>');
      assert.equal(await p.inputValue('#auth'),'OPEN');
    },{mode:'wifi', scan:'1\tSecure\tWPA3\r\n2\t<img src=x>\tOPEN\r\n'});
    await scenario(browser, 'Point d’accès, ticket, diagnostic et annulation de remise à zéro', async(p,f)=>{
      await p.click('#show-tools');
      await p.click('#ticket');
      await p.click('#config-page');
      await p.click('#info');
      await p.waitForSelector('#diagnostic');
      await p.click('#close');
      await p.locator('.tool summary').first().click();
      await p.fill('#ap-password','abc');
      await p.click('#save-ap');
      await p.waitForSelector('#ap-error');
      await p.fill('#ap-password',password);
      await p.click('#save-ap');
      await p.click('#cancel');
      await checkActions(p, ['test','config_page','info','validate_ap','validate_ap']);
      await p.click('#save-ap');
      await p.click('#accept');
      await p.waitForSelector('#done-icon.good');
      await p.click('#back');
      await p.locator('.tool summary').nth(1).click();
      await p.click('#reset');
      await p.click('#cancel');
      const commands = (await f()).commands;
      assert(commands.includes('test') && commands.includes('config_page') && commands.includes('ap'));
      assert(!commands.includes('wifi_default'));
      await checkActions(p, ['validate_ap',true,'ap','verify','verify',false]);
      await p.click('#reset');
      await p.click('#accept');
      await checkActions(p, [true,'wifi_default',false]);
    },{mode:'wifi'});
    await scenario(browser, 'Port TCP seul et réglages du bip après confirmation', async p=>{
      await p.click('#net');
      await p.fill('#ip','192.168.10.42:9102');
      await p.check('#direct-port');
      await p.click('#connect [type=submit]');
      await p.waitForSelector('#enable-beep:enabled');
      await checkActions(p,['network_port']);
      assert.match(await p.textContent('#link-text'),/Port joignable/);
      assert.equal(await p.textContent('#copy-ip'),'192.168.10.42');
      assert.equal(await p.textContent('#endpoint'),'9102');
      assert(await p.isDisabled('#reset'));
      await p.fill('#beep-count','0');
      await p.click('#enable-beep');
      await checkActions(p,[]);
      await p.fill('#beep-count','2');
      await p.click('#enable-beep');
      assert.match(await p.textContent('#dialog-body'),/192\.168\.10\.42:9102/);
      await p.click('#cancel');
      await checkActions(p,[]);
      for (const id of ['enable-beep','disable-beep','set-volume']) {
        await p.click('#'+id);
        await p.click('#accept');
        await checkActions(p,[true,'receipt_settings',false]);
        assert.match(await p.textContent('#notice-text'), /sans confirmation/);
      }
    });
    await scenario(browser, 'Port accessible malgré la lecture sans réponse', async p=>{
      await p.evaluate(()=>{
        const original = window.sendToMock;
        window.sendToMock = body => body.mode === 'net' && body.action === 'status'
          ? {ok:false,data:{code:'timeout',error:'Silence'}} : original(body);
      });
      await p.click('#net');
      await p.fill('#ip','192.168.10.42');
      await p.click('#connect [type=submit]');
      await p.waitForSelector('#enable-beep:enabled');
      await checkActions(p,['status','network_port']);
      assert.match(await p.textContent('#link-text'),/identité inconnue/);
    });
    await scenario(browser, 'Bonjour, validation IPv4, passage USB / réseau', async p=>{
      await p.click('#net');
      await p.fill('#ip','800.2.3.4');
      await p.click('#connect [type=submit]');
      await p.waitForSelector('#net-error');
      await p.click('#discover');
      await p.click('#hosts button');
      await p.click('#connect [type=submit]');
      await p.waitForFunction(()=>document.querySelector('#link-text').textContent.includes('réseau'));
      assert(await p.isDisabled('#save'));
      assert(await p.isHidden('#computer-wifi'));
      await p.evaluate(()=>$('computer-wifi').onclick());
      assert(!(await p.evaluate(()=>actions)).includes('computer_wifi_preview'));
      await p.click('#usb');
      await p.waitForSelector('#save:enabled');
    });
    await scenario(browser, 'Bascule manuelle et commandes de dépannage', async p=>{
      await p.click('#show-tools');
      await p.locator('.tool summary').nth(1).click();
      await p.click('#switch-interface');
      await p.click('#cancel');
      await checkActions(p, []);
      await p.click('#switch-interface');
      await p.click('#accept');
      await checkActions(p, [true,'switch','status',false]);
      await p.locator('.tool summary').nth(2).click();
      await p.click('#raw-set');
      await checkActions(p, []);
      await p.fill('#raw-name','wifi_mac');
      await p.click('#raw-get');
      await checkActions(p, ['raw_get']);
      assert.equal(await p.getAttribute('#raw-value','type'), 'password');
      for (const verb of ['set','do']) {
        await p.click('#raw-' + verb);
        await p.click('#cancel');
        await checkActions(p, []);
        await p.fill('#raw-value',password);
        await p.getByRole('button',{name:'Afficher la valeur à écrire'}).click();
        assert.equal(await p.getAttribute('#raw-value','type'), 'text');
        assert.equal(await p.getAttribute('#raw-reveal','aria-pressed'), 'true');
        await p.click('#raw-' + verb);
        await p.click('#accept');
        await checkActions(p, [true,'raw_' + verb,false]);
        assert.equal(await p.inputValue('#raw-value'), '');
        assert.equal(await p.getAttribute('#raw-value','type'), 'password');
        assert.equal(await p.getAttribute('#raw-reveal','aria-pressed'), 'false');
      }
    });
    await scenario(browser, 'Bonjour ignore succès et erreur des anciennes recherches', async p=>{
      await p.evaluate(()=>{
        const original = window.sendToMock;
        window.replies = [];
        window.sendToMock = body => body.action === 'discover'
          ? new Promise(resolve => replies.push(resolve)) : original(body);
      });
      for (let i=0;i<3;i++) {
        if (i) await p.click('#close');
        await p.click('#net');
        await p.click('#discover');
      }
      await p.evaluate(()=>replies[0]({ok:false, data:{error:'ancienne erreur'}}));
      await p.waitForTimeout(30);
      assert(await p.isDisabled('#discover'));
      assert.match(await p.textContent('#hosts'), /Recherche/);
      await p.evaluate(()=>replies[2]({ok:true,data:{devices:[{name:'Récente',ip:'192.168.1.2'},{name:'Récente',ip:'192.168.1.2',port:9101}]}}));
      await p.waitForSelector('#hosts button');
      await p.evaluate(()=>replies[1]({ok:true,data:{devices:[{name:'Ancienne'}]}}));
      await p.waitForTimeout(30);
      assert.match(await p.textContent('#hosts'), /Récente/);
      await p.getByText('192.168.1.2:9100', {exact:true}).click({timeout:2000});
      assert.equal(await p.inputValue('#port'), '9100');
      await p.getByText('192.168.1.2:9101', {exact:true}).click({timeout:2000});
      assert.equal(await p.inputValue('#port'), '9101');
    });
    await scenario(browser, 'DHCP et diagnostic sans données', async p=>{
      await p.evaluate(()=>{
        const original = window.sendToMock;
        const client = {...state.status, mode:'client', ssid:'Test'};
        const fixed = {...client,ip:'192.168.1.50',raw:{wifi_dhcp:'disable',wifi_gatew:'192.168.1.1',wifi_netmask:'255.255.255.0'}};
        setStatus(fixed);
        setStatus({...client, raw:{wifi_dhcp:'enable'}});
        window.sendToMock = body => body.action === 'info'
          ? {ok:true,data:{...client,raw:window.emptyRaw}} : original(body);
        window.fixed = fixed;
      });
      for (const id of ['static-ip','gateway','netmask']) assert.equal(await p.inputValue('#'+id),'');
      await p.evaluate(()=>setStatus({...fixed,ip:undefined}));
      assert.equal(await p.inputValue('#static-ip'),'');
      await p.click('#show-tools');
      for (const value of [{},undefined]) {
        await p.evaluate(raw=>window.emptyRaw = raw,value);
        await p.click('#info');
        await p.waitForSelector('#dialog[open]');
        assert.match(await p.textContent('#dialog-body'), /Aucune information/);
        await p.click('#close');
      }
    });
    await scenario(browser, 'Moteur natif simulé de bout en bout, WPA3 seul puis WPA2/WPA3 en USB', async(p,f)=>{
      await p.click('#computer-wifi');
      await p.waitForSelector('#notice.warning');
      assert.match(await p.textContent('#notice-text'), /WPA3/);
      assert.equal(await p.inputValue('#ssid'),'  Boutique  ');
      assert.equal(await p.inputValue('#password'),'');
      await checkActions(p,['computer_wifi_preview']);
      await f({nativeWifi:'mixed'});
      await p.click('#computer-wifi');
      await p.click('#accept');
      await p.waitForSelector('#done-icon.good');
      await checkActions(p,['computer_wifi_preview',true,'switch','status',false,'computer_wifi_preview','computer_wifi_apply',true,'verify','verify',false]);
      assert.equal(await p.inputValue('#ssid'),'  Boutique  ');
      assert.equal(await p.inputValue('#auth'),'WPA2PSK');
      assert.equal(await p.inputValue('#cipher'),'AES');
      assert.equal(await p.inputValue('#password'),'');
      assert(!(await p.content()).includes('fake-sharing-key-42'));
      await p.click('#back');
      await p.click('#scan');
      await p.waitForSelector('#networks button');
      assert.match(await p.textContent('#dialog-body'), /ordinateur/);
      await p.locator('#networks button').first().click();
      assert.equal(await p.inputValue('#ssid'),'  Boutique  ');
      await checkActions(p,['computer_wifi_networks']);
      assert.equal((await f()).commands.filter(a=>a==='computer_wifi_apply').length,1);
    },{nativeWifi:'wpa3',ip:'192.168.10.81',scan:''});
    await scenario(browser, 'Sécurité non confirmée, suggestion sans bascule, partage ou lecture de clé', async(p,f,share)=>{
      await filled(p);
      await p.click('[aria-controls="password"]');
      await p.selectOption('#ipmode','static');
      share.profile = {ssid:'  Boutique  ',manual:'Vérifiez le WPA2 en 2,4 GHz avant de saisir le mot de passe.'};
      await p.click('#computer-wifi');
      await p.waitForSelector('#notice.warning');
      await checkActions(p,['computer_wifi_preview']);
      assert.equal(await p.inputValue('#ssid'),share.profile.ssid);
      assert.equal(await p.inputValue('#password'),'');
      assert.equal(await p.getAttribute('#password','type'),'password');
      assert.equal(await p.inputValue('#auth'),'WPA2PSK');
      assert.equal(await p.inputValue('#ipmode'),'dhcp');
      assert.match(await p.textContent('#notice-text'), /WPA2/);
      assert(await p.evaluate(()=>document.activeElement.id === 'password'));
      assert.deepEqual((await f()).commands, ['status']);
    });
    await scenario(browser, 'Réseau personnel générique, avertissement avant la bascule et confirmation native', async(p,f,share)=>{
      share.profile.confirmWPA2 = true;
      await p.click('#computer-wifi');
      await p.waitForSelector('#confirm');
      assert.match(await p.textContent('#dialog-body'), /WPA2 à confirmer.*2,4 GHz/);
      await p.click('#accept');
      await p.waitForSelector('#done-icon.good');
      const last = share.requests.at(-1);
      assert.equal(last.action,'computer_wifi_apply');
      assert.equal(last.auth,'WPA2PSK');
      assert(!('confirmWPA2' in last));
    },{ip:'192.168.10.81'});
    await scenario(browser, 'Wi-Fi de cet ordinateur, aperçu, bascule puis vérification USB', async(p,f,share)=>{
      assert.deepEqual(share.requests, []);
      if (process.env.TP85_CAPTURE_UI) {
        await p.screenshot({path:'.build/share-ethernet.png'});
        await p.setViewportSize({width:790,height:555});
        await p.screenshot({path:'.build/share-small.png'});
      }
      await p.click('#computer-wifi');
      await p.waitForSelector('#confirm');
      assert.match(await p.textContent('#dialog-body'), /Boutique.*restera actif/);
      if (process.env.TP85_CAPTURE_UI) await p.screenshot({path:'.build/share-confirm.png'});
      await p.click('#cancel');
      await checkActions(p,['computer_wifi_preview']);
      await p.click('#computer-wifi');
      await p.click('#accept');
      await p.waitForSelector('#done-icon.good');
      await checkActions(p,['computer_wifi_preview',true,'switch','status',false,'computer_wifi_preview','computer_wifi_apply',true,'verify','verify',false]);
      const [,preview,renewed,apply] = share.requests;
      assert(preview.usb_id && preview.session && renewed.session);
      assert.notEqual(renewed.session,preview.session);
      assert.deepEqual(renewed,{...preview,session:renewed.session});
      assert.deepEqual(apply,{...renewed,action:'computer_wifi_apply',...share.profile});
      assert.deepEqual(Object.keys(preview).sort(),['action','mode','session','usb_id','verbose']);
      assert.equal(apply.mode,'usb');
      assert.equal(await p.inputValue('#ssid'),share.profile.ssid);
      assert.equal(await p.inputValue('#ipmode'),'dhcp');
      assert.equal(await p.inputValue('#password'),'');
      assert(!(await p.content()).includes(password));
      await p.click('#verify');
      await checkActions(p,['verify','verify']);
      assert.equal((await f()).commands.filter(a=>a==='wifi').length,1);
    },{ip:'192.168.10.81'});
    for (const change of [{ssid:'Boutique'}, {auth:'WPAPSK'}, {encry:'TKIP'}, {auth:'WPA3'}]) {
      await scenario(browser, 'Partage interrompu après bascule si le réseau change ' + JSON.stringify(change), async(p,f,share)=>{
        await p.click('#computer-wifi');
        await p.waitForSelector('#confirm');
        share.profile = {...share.profile,...change};
        await p.click('#accept');
        await checkActions(p,['computer_wifi_preview',true,'switch','status',false,'computer_wifi_preview']);
        assert.match(await p.textContent('#notice-text'), change.auth === 'WPA3' ? /incompatible/ : /changé/);
        assert(!(await f()).commands.includes('wifi'));
        assert(await p.isEnabled('#computer-wifi'));
      });
    }
    await scenario(browser, 'Partage refusé, changement de réseau ou de périphérique et saisie manuelle', async(p,f,share)=>{
      await p.fill('#ssid','Autre réseau');
      share.previewError = 'computer_wifi';
      await p.click('#computer-wifi');
      await checkActions(p,['computer_wifi_preview']);
      assert.match(await p.textContent('#notice-text'), /computer_wifi/);
      share.previewError = null;
      for (const code of ['cancelled','wifi_changed','wifi_key','changed']) {
        share.applyError = code;
        if (code === 'wifi_key') {
          await p.fill('#password','ancienne valeur');
          await p.click('[aria-controls="password"]');
          await p.selectOption('#ipmode','static');
        }
        await p.click('#computer-wifi');
        await checkActions(p,['computer_wifi_preview','computer_wifi_apply']);
        assert((await p.textContent('#notice-text')).includes(code));
        if (code === 'wifi_key') {
          assert.equal(await p.inputValue('#ssid'),share.profile.ssid);
          assert.equal(await p.inputValue('#password'),'');
          assert.equal(await p.getAttribute('#password','type'),'password');
          assert.equal(await p.inputValue('#auth'),share.profile.auth);
          assert.equal(await p.inputValue('#ipmode'),'dhcp');
          assert(await p.isEnabled('#save'));
          assert(await p.evaluate(()=>document.activeElement.id === 'password'));
        }
      }
      assert(await p.isHidden('#computer-wifi'));
      assert(!(await f()).commands.includes('wifi'));
    },{mode:'wifi'});
    await scenario(browser, 'Réseau ouvert, compatibilité et tailles de fenêtre', async(p,f,share)=>{
      for (const [width,height,colorScheme] of [[990,670,'light'],[790,555,'dark']]) {
        await p.setViewportSize({width,height});
        await p.emulateMedia({colorScheme});
        assert(await p.isVisible('#computer-wifi'));
        assert(await p.evaluate(()=>$('scroll').scrollWidth <= $('scroll').clientWidth));
        if (process.env.TP85_CAPTURE_UI) await p.screenshot({path:'.build/share-'+colorScheme+'.png'});
      }
      share.profile = {ssid:'Boutique',auth:'WPA3',encry:'AES'};
      await p.click('#computer-wifi');
      await checkActions(p,['computer_wifi_preview']);
      assert.match(await p.textContent('#notice-text'), /incompatible/);
      share.profile = {ssid:'Boutique',auth:'OPEN',encry:'NONE'};
      await p.click('#computer-wifi');
      await p.waitForSelector('#done-icon.good');
      await checkActions(p,['computer_wifi_preview','computer_wifi_apply',true,'verify','verify',false]);
      assert.equal(await p.inputValue('#auth'),'OPEN');
    },{mode:'wifi',ip:'192.168.10.81'});
    await scenario(browser, 'Réponses sans données réservées à la copie et à la garde', async p=>{
      await p.evaluate(async ()=>{
        const original = window.sendToMock;
        window.sendToMock = () => ({ok:true});
        await request('writing',{active:true});
        await request('writing',{active:false});
        await request('copy',{text:'test'});
        window.sendToMock = () => ({ok:false});
        for (const action of ['copy','writing']) {
          const code = await request(action).then(()=>null, error=>error.code);
          if (code !== 'disconnected') throw Error('Échec sans données mal traité pour ' + action);
        }
        for (const reply of [{ok:true}, null, {}, {ok:true,data:[]}]) {
          window.sendToMock = () => reply;
          const code = await request('status').then(()=>null, error=>error.code);
          if (code !== 'disconnected') throw Error('Réponse acceptée à tort');
        }
        window.sendToMock = original;
      });
    });
    for (const ap of [false,true]) await scenario(browser, 'Secrets effacés si garde refusée en mode ' + (ap?'AP':'client'), async p=>{
      await p.evaluate(()=>{
        const original = window.sendToMock;
        const buildPlan = plan;
        plan = mode => window.submitted = buildPlan(mode);
        window.sendToMock = body => {
          if (body.action !== 'writing') return original(body);
          if (body.active) return null;
          // Keep the release acknowledgement pending until the UI has recovered.
          return new Promise(resolve => { window.acknowledgeRelease = () => resolve({ok:true}); });
        };
      });
      if (ap) {
        await p.click('#show-tools');
        await p.locator('.tool summary').first().click();
        await p.fill('#ap-password',password);
      } else await filled(p);
      await p.click(ap?'[aria-controls="ap-password"]':'[aria-controls="password"]');
      await p.click(ap?'#save-ap':'#save');
      await p.click('#accept');
      await p.waitForSelector('#notice.error:not([hidden])');
      assert.match(await p.textContent('#notice-text'), /Réponse indisponible/);
      await checkActions(p,[ap?'validate_ap':'validate_wifi',true,false]);
      assert(await p.evaluate(()=>submitted.password === '' && [...document.querySelectorAll('.reveal')].every(button=>{
        const field = $(button.getAttribute('aria-controls'));
        return !field.value && field.type === 'password' && button.getAttribute('aria-pressed') === 'false';
      })));
      await p.evaluate(()=>acknowledgeRelease());
    },{mode:'wifi'});
    await scenario(browser, 'Mesure de portée et signal Wi-Fi (2,4 GHz, 5 GHz seul, hors portée, suivi)', async(p,f)=>{
      await p.waitForSelector('#check-signal:visible');
      await p.click('#check-signal');
      await p.waitForSelector('#signal-view:visible');
      await p.waitForFunction(()=>document.querySelector('#signal-rating').textContent.includes('Bon signal'));
      assert.match(await p.textContent('#signal-ssid'), /  Boutique  /);
      assert.match(await p.textContent('#signal-metrics'), /76 %.*-62 dBm/);
      assert.match(await p.textContent('#signal-compat'), /2,4 GHz/);
      assert.equal(await p.locator('#signal-bars span.on').count(), 3);

      await f({signal:{found:true,found_2ghz:false,connected:false,rssi:-54,quality:92,rating:'excellent',band:'5',channel:36,ap_count:1,ap_count_2ghz:0,measured_at:'08:20:00'}});
      await p.click('#signal-refresh');
      await p.waitForFunction(()=>document.querySelector('#signal-compat').textContent.includes('uniquement en 5 GHz'));
      assert.equal(await p.locator('#signal-hero.warn').count(), 1);

      await f({signal:{found:false,found_2ghz:false,connected:false,quality:0,rating:'absent',band:'',ap_count:0,ap_count_2ghz:0,measured_at:'08:20:03'}});
      await p.click('#signal-refresh');
      await p.waitForFunction(()=>document.querySelector('#signal-rating').textContent.includes('Hors de portée'));
      assert.equal(await p.locator('#signal-bars span.on').count(), 0);

      await p.click('#signal-live');
      assert.equal(await p.getAttribute('#signal-live','aria-pressed'), 'true');
      await p.click('#close');
      await p.waitForFunction(()=>signalState.live === false);

      await p.fill('#ssid', 'AutreReseau');
      await p.click('#check-signal-form');
      await p.waitForFunction(()=>document.querySelector('#signal-ssid').textContent === 'AutreReseau');
      assert(await p.isVisible('#signal-switch'));
      await p.click('#signal-switch');
      await p.waitForFunction(()=>document.querySelector('#signal-ssid').textContent === '  Boutique  ');
      await p.click('#close');
    },{mode:'wifi',client:true,ssid:'  Boutique  ',ip:'192.168.10.81',auth:'WPA2PSK',link:'connected'});
    if (windows) await scenario(browser, 'WebView2 rejette les réponses invalides et libère la fenêtre au délai', async p=>{
      for (const reply of [undefined, null, {ok:'oui'}, {ok:true,data:null}]) {
        await p.evaluate(async reply=>{
          const channel = window.chrome.webview;
          channel.postMessage = ({id}) => channel.dispatchEvent(new MessageEvent('message',{data:{id,reply}}));
          await task(()=>request('info'));
        },reply);
        assert.match(await p.textContent('#notice-text'), /Réponse indisponible/);
        assert(await p.evaluate(()=>state.status === null && !state.busy));
      }
      await p.evaluate(()=>{
        const timer = window.setTimeout;
        let delays = 0;
        window.setTimeout = (fn,ms) => timer(fn,ms === 90000 && !delays++ ? 5 : ms);
        window.chrome.webview.postMessage = ({body}) => actions.push(body.active);
        state.status = {interface:'eth'};
        task(()=>withWriting(()=>printer('switch')));
      });
      await checkActions(p,[true,false]);
      assert(await p.evaluate(()=>state.status === null));
      assert.match(await p.textContent('#notice-text'), /Réponse indisponible/);
    });
    console.log(passed,'parcours d’interface validés');
  } finally { await browser.close(); }
}
run().catch(error=>{console.error(error);process.exitCode=1;});
