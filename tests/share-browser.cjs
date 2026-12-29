// For share-browser.sh: DIR (with key and cert)  PORT of the gate  PORT for https  CODE  [folder for screenshots]
const [dir, gate, port, code, shots] = process.argv.slice(2);
const fs = require('fs'), http = require('http'), https = require('https');
const { chromium, devices } = require('playwright-core');
let fails = 0;
const check = (what, ok, more = '') => { fails += !ok; console.log(ok ? `OK    ${what}` : `NG    ${what}\n      ${more}`); };

const ahead = (req) => ({ host: '127.0.0.1', port: gate, method: req.method, path: req.url,
    headers: { ...req.headers, 'x-forwarded-proto': 'https', 'x-forwarded-for': '203.0.113.9' } });
const tunnel = https.createServer({ key: fs.readFileSync(`${dir}/key`), cert: fs.readFileSync(`${dir}/cert`) }, (req, res) => {
    req.pipe(http.request(ahead(req), (r) => { res.writeHead(r.statusCode, r.headers); r.pipe(res); }).on('error', () => res.destroy()));
});
tunnel.on('upgrade', (req, socket) => {
    http.request(ahead(req)).on('upgrade', (r, up, early) => {
        const fields = Object.entries(r.headers).map(([k, v]) => `${k}: ${v}\r\n`).join('');
        socket.write(`HTTP/1.1 101 Switching Protocols\r\n${fields}\r\n`); socket.write(early);
        up.pipe(socket).pipe(up); up.on('error', () => socket.destroy()); socket.on('error', () => up.destroy());
    }).on('response', () => socket.destroy()).on('error', () => socket.destroy()).end();
});

(async () => {
    await new Promise(done => tunnel.listen(port, '127.0.0.1', done));
    const browser = await chromium.launch({ channel: process.env.PW_CHANNEL, executablePath: process.env.PW_EXECUTABLE, args: ['--no-proxy-server', '--host-resolver-rules=MAP box.test 127.0.0.1'] });
    const connected = page => page.waitForFunction(() => document.documentElement.classList.contains('noVNC_connected')
        && document.querySelector('#noVNC_container canvas')?.width > 300, null, { timeout: 20000 }).then(() => true, () => false);
    for (const [name, options] of [['another computer', { viewport: { width: 1280, height: 800 } }], ['a phone', devices['iPhone 15']]]) {
        const context = await browser.newContext({ ...options, defaultBrowserType: undefined, ignoreHTTPSErrors: true });
        const page = await context.newPage(), errors = [];
        page.on('pageerror', e => errors.push(String(e)));
        page.on('console', m => m.type() === 'error' && errors.push(m.text()));
        await page.goto(`https://box.test:${port}/`);
        if (shots) await page.screenshot({ path: `${shots}/${name}-code.png` });
        await page.fill('input', 'wrong'); await page.click('button');
        await page.waitForFunction(() => /not the code/.test(document.querySelector('[role=alert]').textContent), null, { timeout: 10000 }).catch(() => {});
        check(`${name}: a wrong code is refused`, /not the code/.test(await page.textContent('[role=alert]')));
        errors.length = 0;
        if (name === 'a phone') await page.goto(`https://box.test:${port}/?x#code=${code}`);   // the whole address, as from a message
        else { await page.fill('input', code.toUpperCase()); await page.press('input', 'Enter'); }
        check(`${name}: the screen opens, without asking for another password`, await connected(page), `${page.url()} ${errors}`);
        check(`${name}: the code is not in the address any more`, !page.url().includes(code), page.url());
        await page.waitForTimeout(1500);
        if (shots) await page.screenshot({ path: `${shots}/${name}-screen.png` });
        check(`${name}: no errors`, errors.length === 0, errors.join('\n      '));
        const [cookie] = await context.cookies();
        check(`${name}: the cookie is for this address and https only`, cookie?.name === '__Host-sandux' && cookie.secure && cookie.httpOnly && cookie.sameSite === 'Strict', JSON.stringify({ ...cookie, value: '' }));
        await page.reload(); check(`${name}: it opens again after a reload`, await connected(page));
        // A page of another site that is open in the same browser
        const other = await context.newPage();
        await other.route('https://evil.test/', r => r.fulfill({ contentType: 'text/html', body: '<p>x' }));
        await other.goto('https://evil.test/');
        const got = await other.evaluate(p => new Promise((done) => {
            const s = new WebSocket(`wss://box.test:${p}/websockify`, 'binary');
            s.onopen = () => done('open'); s.onerror = () => done('refused');
        }), port);
        check(`${name}: another site cannot connect`, got === 'refused', got);
        await context.close();
    }
    await browser.close();
    process.exit(fails ? 1 : 0);
})().catch((e) => { console.log(`NG    ${e}`); process.exit(1); });
