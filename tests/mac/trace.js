// 試験用: ページで起きたことを、試験のサーバーに送る
const send = (s) => navigator.sendBeacon('/log', s);
const el = () => { const a = document.activeElement; return a ? a.tagName + (a.id ? '#' + a.id : '') : '-'; };
for (const t of ['keydown', 'keyup', 'beforecopy', 'copy', 'beforepaste', 'paste', 'focusin', 'blur', 'focus'])
  window.addEventListener(t, (e) => {
    if ((t === 'blur' || t === 'focus') && e.target !== window) return;
    const k = e.code ? ` ${e.key} ${e.code} meta=${e.metaKey} ime=${e.isComposing}` : '';
    send(`${t}${k} active=${el()}`);
    if (e.code) setTimeout(() => send(`  after ${t} ${e.code}: prevented=${e.defaultPrevented} active=${el()} sel=${JSON.stringify(String(document.activeElement?.value ?? '').slice(0, 20))}`), 0);
  }, true);
window.addEventListener('error', (e) => send(`error ${e.message || e.target?.src}`), true);
send(`start platform=${navigator.platform} touch=${navigator.maxTouchPoints} ua=${navigator.userAgent}`);
setInterval(() => { const s = document.getElementById('noVNC_status'); const v = (s?.className.includes('noVNC_open') ? s.textContent : '') + '|' + document.getElementById('noVNC_clipboard_text')?.value; if (v !== window.lastV) send('status ' + (window.lastV = v)); }, 200);
