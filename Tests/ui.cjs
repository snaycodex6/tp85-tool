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
  const mock = cp.spawn(windows ? 'Tests/windows-engine.sh' : '.build/tests', ['--simulate'],
    { stdio: ['pipe', 'pipe', 'inherit'] });
  const queue = [];
  readline.createInterface({input: mock.stdout}).on('line', line => queue.shift()(JSON.parse(line)));
  const post = body => new Promise(resolve => {
    queue.push(resolve);
    mock.stdin.write(JSON.stringify(body) + '\n');
  });
  const fixture = async params => (await post({ action:'_fixture', ...params })).data;
  const page = await browser.newPage({ viewport: {width:990, height:670}, reducedMotion:'reduce' });
  const errors = [];
  const consoleText = [];
  page.on('pageerror', e => errors.push(e.message));
  page.on('console', message => consoleText.push(message.text()));
  page.setDefaultTimeout(4500);
  try {
    await fixture(initial);
    await page.exposeFunction('sendToMock', post);
    await page.addInitScript(useWebView2 => {
      if (useWebView2) {
        const channel = new EventTarget();
        channel.postMessage = async ({ id, body }) => {
          const reply = await window.sendToMock(body);
          channel.dispatchEvent(new MessageEvent('message', { data: { id, reply } }));
        };
        window.chrome.webview = channel;
      } else {
        window.webkit = { messageHandlers: {printer: {postMessage: body => window.sendToMock(body)}} };
      }
      // Compress only the printer's restart delay, not input or dialog events.
      const now = Date.now.bind(Date), start = now(), timer = window.setTimeout.bind(window);
      Date.now = () => start + (now() - start) * 90;
      window.setTimeout = (fn, ms, ...args) => timer(fn, [400,2500,4000].includes(ms) ? 14 : ms, ...args);
    }, windows);
    await page.goto(url);
    if (initial.power !== false && !initial.multi) await page.waitForSelector('body.connected #save:enabled');
    await fn(page, fixture);
    assert.deepEqual(errors, []);
    assert(!consoleText.join(' ').includes(password));
    const leaks = await page.evaluate(value => document.querySelector('#log').textContent.includes(value)
      || (location.protocol !== 'file:' && (JSON.stringify(localStorage) + JSON.stringify(sessionStorage)).includes(value)), password);
    assert.equal(leaks, false);
    console.log('✓',name);
    passed++;
  } catch (e) {
    await page.screenshot({path:'.build/ui-failure.png'});
    console.error(name,errors);
    throw e;
  } finally { await page.close(); mock.stdin.end(); }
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
    await scenario(browser, 'Branchement, retrait, nouvelle détection, effacement des secrets', async(p,f) => {
      await p.waitForSelector('#device-hint');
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
      await p.click('#check-network');
      await p.waitForFunction(()=>document.querySelector('#done-title').textContent.includes('joignable'));
      assert.deepEqual((await f()).commands,['status','validate_wifi','switch','status','wifi','verify','verify','identify']);
    },{ip:'192.168.10.81'});
    await scenario(browser, 'Recherche après bascule, dédoublonnage et sélection WPA2', async(p,f)=>{
      await p.click('#scan');
      await p.click('#accept');
      await p.waitForSelector('#networks button');
      assert.equal(await p.locator('#networks button').count(),3);
      await p.locator('#networks button').first().click();
      assert.equal(await p.inputValue('#ssid'),'Cafe');
      assert.equal(await p.inputValue('#auth'),'WPA2PSK');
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
    await scenario(browser, 'Refus sur la clé, aucune confirmation positive', async(p,f)=>{
      await filled(p);
      await save(p);
      await p.waitForSelector('#notice.error:not([hidden])');
      assert.match(await p.textContent('#notice-text'), /refusé/);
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
    await scenario(browser, 'Scan vide, nom saisi à la main', async p=>{
      await p.click('#scan');
      await p.waitForSelector('#scan-note');
      assert(await p.isVisible('#ssid'));
      await filled(p);
      await save(p);
      await p.waitForSelector('#done-icon.good');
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
      await p.fill('#ap-password',password);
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
    },{mode:'wifi'});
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
      await p.click('#usb');
      await p.waitForSelector('#save:enabled');
    });
    console.log(passed,'parcours d’interface validés');
  } finally { await browser.close(); }
}
run().catch(error=>{console.error(error);process.exitCode=1;});
