// 画面（noVNC）のコピーと貼り付けを、本物のブラウザで確かめる。tests/clipboard.sh から呼ばれる
//   node clipboard.cjs URL パスワード mac|other 箱の名前
const { execSync } = require('child_process');
let pw_;
try {
  pw_ = require('playwright-core');
} catch {
  pw_ = require('playwright');
}
const { chromium } = pw_;
const [, , url, pw, box] = process.argv;
const mode = 'probe';
const cli = process.env.SANDUX_BACKEND || 'docker';
// 画面につながらなかったときに理由が分かるように、ブラウザで起きたことを控えておき、失敗したら出す
let page;
const seen = [],
  t0 = Date.now();
const note = (s) => seen.push(`      ${Date.now() - t0}ms ${s}`);
const watch = (p) => {
  page = p;
  p.on('console', (m) => note(`console ${m.type()}: ${m.text()}`));
  p.on('pageerror', (e) => note(`error: ${e.message}`));
  p.on('requestfailed', (r) => note(`request failed: ${r.url()} ${r.failure()?.errorText}`));
  p.on('response', (r) => r.status() >= 400 && note(`http ${r.status()}: ${r.url()}`));
  p.on('websocket', (w) => {
    note('websocket open');
    w.on('close', () => note('websocket close'));
    w.on('socketerror', (e) => note(`websocket error: ${e}`));
  });
};
const explain = async () => {
  const state = await page
    ?.evaluate(() => [document.documentElement.className, document.getElementById('noVNC_status')?.textContent.trim()])
    .catch((e) => e.message);
  note(`page: ${JSON.stringify(state)}`);
  console.log(seen.join('\n'));
  for (const f of ['/etc/sandux/run/novnc.log', '/tmp/xvnc.log'])
    try {
      const log = execSync(`${cli} exec --user root ${box} tail -n 25 ${f}`).toString();
      console.log(log.replace(/^/gm, `      ${f.split('/').pop()}: `));
    } catch {}
};
const t = (n, ok, d) => {
  console.log((ok ? 'OK    ' : 'NG    ') + mode + ': ' + n + (ok ? '' : ' : ' + JSON.stringify(d)));
  if (!ok) bad = 1;
};
(async () => {
  const b = await chromium.launch(process.env.PW_CHANNEL ? { channel: process.env.PW_CHANNEL } : {});
  const p = await b.newPage();
  watch(p);
  await p.goto(url);
  await p.fill('#noVNC_password_input', pw, { timeout: 12000 });
  await p.keyboard.press('Enter');
  await p.waitForSelector('html.noVNC_connected', { state: 'attached', timeout: 12000 });
  if (seen.some((s) => s.includes('ERR_NETWORK_CHANGED'))) console.log('CUT');
  await b.close();
})().catch(async (e) => {
  console.log(`NG    ${e.message.split('\n')[0]}`);
  await explain();
  process.exit(1);
});
