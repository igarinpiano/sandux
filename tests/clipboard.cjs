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
const [, , url, pw, mode, box] = process.argv;
const mac = mode === 'mac';
const cli = process.env.SANDUX_BACKEND || 'docker';
const sh = (c) => execSync(`${cli} exec --user agent ${box} ${c}`).toString();
const last = () => sh('tmux capture-pane -p -t main').trimEnd().split('\n').pop();
let bad = 0;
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
  const selected = await page?.evaluate(() => document.getElementById('noVNC_clipboard_text')?.value).catch(() => '');
  note(`selected in the box: ${JSON.stringify(selected)}`);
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
  const c = await b.newContext({
    viewport: { width: 1600, height: 900 },
    permissions: ['clipboard-read', 'clipboard-write'],
  });
  if (mac) await c.addInitScript(() => Object.defineProperty(navigator, 'platform', { get: () => 'MacIntel' }));
  const p = await c.newPage();
  watch(p);
  const err = [];
  p.on('pageerror', (e) => err.push(e.message));
  // 読み込みの途中で通信が切れても（箱の起動直後に、Chrome がネットワークの変化と見なして切ることがある）、画面が出る
  let cut = 0;
  await p.route('**/core/rfb.js', (r) => (cut++ ? r.continue() : r.abort('internetdisconnected')));
  await p.goto(url);
  await p.fill('#noVNC_password_input', pw);
  await p.keyboard.press('Enter');
  await p.waitForTimeout(3000);
  t('読み込みが途中で切れても、読み直して画面が出る', cut >= 2, cut);
  const cv = await p.locator('canvas').first().boundingBox();
  const X = (x) => cv.x + (x * cv.width) / 1600,
    Y = (y) => cv.y + (y * cv.height) / 900;
  const setClip = (s) => p.evaluate((s) => navigator.clipboard.writeText(s), s),
    getClip = () => p.evaluate(() => navigator.clipboard.readText());
  const drag = async () => {
    await p.mouse.move(X(8), Y(38));
    await p.mouse.down();
    await p.mouse.move(X(80), Y(38), { steps: 5 });
    await p.mouse.move(X(200), Y(38), { steps: 8 });
    await p.mouse.up();
    await p.waitForTimeout(900);
  };
  // Linux のブラウザでは Cmd+C/V が効かないので、Mac のブラウザがすることを代わりに起こす
  const V = async (s) => {
    if (!mac) {
      await p.keyboard.press('Control+Shift+V');
    } else {
      await p.keyboard.down('Meta');
      await p.keyboard.down('v');
      await p.evaluate((s) => {
        const d = new DataTransfer();
        d.setData('text/plain', s);
        document.activeElement.dispatchEvent(
          new ClipboardEvent('paste', { clipboardData: d, bubbles: true, cancelable: true }),
        );
      }, s);
      await p.keyboard.up('v');
      await p.keyboard.up('Meta');
    }
    await p.waitForTimeout(900);
  };
  const C = async () => {
    if (!mac) {
      await p.keyboard.press('Control+Shift+C');
    } else {
      await p.keyboard.down('Meta');
      await p.keyboard.down('c');
      await p.evaluate(() => document.execCommand('copy'));
      await p.keyboard.up('c');
      await p.keyboard.up('Meta');
    }
    await p.waitForTimeout(500);
  };
  await p.mouse.click(X(300), Y(500));
  await setClip('MAC-SECRET');
  sh(`tmux send-keys -t main "clear; echo 箱の文字-from-box" Enter`);
  await p.waitForTimeout(800);
  await drag();
  t('選んだだけでは、Mac のクリップボードは変わらない', (await getClip()) === 'MAC-SECRET', await getClip());
  const status = () => p.evaluate(() => document.getElementById('noVNC_status').textContent);
  const st0 = await status();
  t(
    '選び終えると、選べたことを中身つきで知らせる',
    /C を押すとコピーします.*まだコピーしていません.*箱の文字/.test(st0),
    st0,
  );
  await C();
  t(
    'ふつうのドラッグで選び、キーでコピーできる（日本語も）',
    (await getClip()).includes('箱の文字-from-box'),
    await getClip(),
  );
  const st = await status();
  t('コピーした中身を表示する', /^コピーしました.*箱の文字/.test(st), st);
  // 箱の中のプログラムも「選択」を起こせる。使う人が操作していないときは、知らせを出さない
  await p.waitForTimeout(1600);
  sh('tmux set-buffer -w FROM-THE-AGENT');
  await p.waitForTimeout(900);
  const got = await p.evaluate(() => document.getElementById('noVNC_clipboard_text').value);
  const st2 = await status();
  t('箱が勝手に選んでも、知らせを出さない', got === 'FROM-THE-AGENT' && !st2.includes('AGENT'), [got, st2]);
  const s1 = '貼り付け-ABC 123';
  await setClip(s1);
  sh('tmux send-keys -t main C-c');
  await p.waitForTimeout(400);
  const before = last();
  t('Mac でコピーしただけでは、箱に入らない', !before.includes('ABC'), before);
  await V(s1);
  t('キーで端末に貼り付けられる（日本語も）', last().endsWith('$ ' + s1), last());
  await p.keyboard.type('xyz');
  await p.waitForTimeout(500);
  t('貼り付けのあとも、ふつうに打てる', last().endsWith(s1 + 'xyz'), last());
  await p.keyboard.press('Control+c');
  await p.waitForTimeout(400);
  t('Ctrl+C は、これまでどおり箱に届く', /\$\s*$/.test(last()), last());
  sh(
    'sh -c "printf %s \\"<title>SANDUX-TEST</title><body style=margin:0><textarea id=a style=width:900px;height:400px autofocus></textarea>\\" > /tmp/t.html"',
  );
  execSync(
    `${cli} exec -d --user agent ${box} chromium --no-first-run --user-data-dir=/tmp/cprof --window-position=600,0 --window-size=1000,800 file:///tmp/t.html`,
  );
  // 窓が出てから操作する（出るまでの時間は、機械の混み具合で変わる）
  const windows = () => sh(`sh -c "DISPLAY=:1 xwininfo -root -tree"`);
  for (let i = 0; i < 60 && !windows().includes('SANDUX-TEST'); i++) await p.waitForTimeout(500);
  note(`windows:\n${windows().replace(/^/gm, '        ')}`);
  await p.waitForTimeout(3000);
  await p.mouse.click(X(900), Y(300));
  await p.waitForTimeout(500);
  const s2 = 'chromium-貼り付け';
  await setClip(s2);
  await V(s2);
  await p.keyboard.type('Z');
  await p.waitForTimeout(500);
  await setClip('');
  await p.keyboard.press('Control+a');
  await p.waitForTimeout(900);
  await C();
  t('箱の Chromium でも、貼り付けとコピーができる', (await getClip()) === s2 + 'Z', await getClip());
  t('画面のエラーがない', err.length === 0, err);
  if (bad) await explain();
  await b.close();
  process.exit(bad);
})().catch(async (e) => {
  console.log(`NG    ${mode}: ${e.message}`);
  await explain();
  process.exit(1);
});
