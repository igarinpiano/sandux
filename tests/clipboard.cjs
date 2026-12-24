// Tests copy and paste on the screen (noVNC) in a real browser. Called from tests/clipboard.sh
//   node clipboard.cjs URL PASSWORD mac|other BOX
const { execSync } = require('child_process');
const { readFileSync } = require('fs');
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
// Keep a record of what happened in the browser, and print it on failure, to see why the screen did not connect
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
  // Even if loading is cut off halfway (right after a box starts, Chrome may take that for a network change), the screen appears
  let cut = 0;
  await p.route('**/core/rfb.js', (r) => (cut++ ? r.continue() : r.abort('internetdisconnected')));
  await p.goto(url);
  await p.fill('#noVNC_password_input', pw);
  await p.keyboard.press('Enter');
  await p.waitForTimeout(3000);
  t('if loading is cut off halfway, it reloads and the screen appears', cut >= 2, cut);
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
  // Cmd+C/V do nothing in a browser on Linux, so do what a browser on a Mac would do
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
  t('selecting alone does not change your clipboard', (await getClip()) === 'MAC-SECRET', await getClip());
  const status = () => p.evaluate(() => document.getElementById('noVNC_status').textContent);
  const st0 = await status();
  t(
    'after selecting, it says that it worked and shows the text',
    /C to copy \(selected, but not copied yet.*箱の文字/.test(st0),
    st0,
  );
  await C();
  t(
    'text can be selected with an ordinary drag and copied with the key (Japanese too)',
    (await getClip()).includes('箱の文字-from-box'),
    await getClip(),
  );
  const st = await status();
  t('it shows what was copied', /^Copied \(.*箱の文字/.test(st), st);
  // Programs in the box can cause a "selection" too. Show nothing when the user did not do anything
  await p.waitForTimeout(1600);
  sh('tmux set-buffer -w FROM-THE-AGENT');
  await p.waitForTimeout(900);
  const got = await p.evaluate(() => document.getElementById('noVNC_clipboard_text').value);
  const st2 = await status();
  t('if the box selects something by itself, it shows nothing', got === 'FROM-THE-AGENT' && !st2.includes('AGENT'), [got, st2]);
  const s1 = '貼り付け-ABC 123';
  await setClip(s1);
  sh('tmux send-keys -t main C-c');
  await p.waitForTimeout(400);
  const before = last();
  t('copying on your own machine alone puts nothing into the box', !before.includes('ABC'), before);
  await V(s1);
  t('the key pastes into the terminal (Japanese too)', last().endsWith('$ ' + s1), last());
  await p.keyboard.type('xyz');
  await p.waitForTimeout(500);
  t('typing works as usual after pasting', last().endsWith(s1 + 'xyz'), last());
  await p.keyboard.press('Control+c');
  await p.waitForTimeout(400);
  t('Ctrl+C reaches the box as before', /\$\s*$/.test(last()), last());
  sh(
    'sh -c "printf %s \\"<title>SANDUX-TEST</title><body style=margin:0><textarea id=a style=width:900px;height:400px autofocus></textarea>\\" > /tmp/t.html"',
  );
  execSync(
    `${cli} exec -d --user agent ${box} chromium --no-first-run --user-data-dir=/tmp/cprof --window-position=600,0 --window-size=1000,800 file:///tmp/t.html`,
  );
  // Wait for the window before using it (how long it takes depends on how busy the machine is)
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
  t('paste and copy work in the box\'s Chromium too', (await getClip()) === s2 + 'Z', await getClip());
  // Windows that were minimized or closed can be brought back with the mouse alone
  const frames = () =>
    execSync(`${cli} exec -i --user agent ${box} python3 -`, { input: readFileSync(`${__dirname}/windows.py`) })
      .toString()
      .split('\n')
      .filter((l) => l.startsWith('window'))
      .map((l) => (l.startsWith('window 0 ') ? 'terminal' : 'browser'))
      .join('+');
  const press = async (x, y) => {
    await p.mouse.click(X(x), Y(y), { delay: 60 });
    await p.waitForTimeout(2500);
    return frames();
  };
  // The notice about copying lies over the window buttons for a few seconds, and takes the click
  await p.waitForFunction(([x, y]) => document.elementFromPoint(x, y)?.id !== 'noVNC_status', [X(1516), Y(20)]);
  const shown = [await press(1516, 20), await press(40, 888)];
  t(
    'a minimized browser comes back, with its page',
    shown.join() === 'terminal,terminal+browser' && windows().includes('SANDUX-TEST'),
    shown,
  );
  shown.splice(0, 2, await press(755, 10), await press(200, 888));
  t('a minimized terminal comes back from the taskbar', shown.join() === 'browser,terminal+browser', shown);
  shown.splice(0, 2, await press(787, 10));
  t('a closed terminal opens again', shown.join() === 'terminal+browser', shown);
  t('no errors on the page', err.length === 0, err);
  if (bad) await explain();
  await b.close();
  process.exit(bad);
})().catch(async (e) => {
  console.log(`NG    ${mode}: ${e.message}`);
  await explain();
  process.exit(1);
});
