// For tests: sends what happens on the page to the test server
const send = (s) => navigator.sendBeacon('/log', s);
const el = () => {
  const a = document.activeElement;
  return a ? a.tagName + (a.id ? '#' + a.id : '') : '-';
};
for (const t of ['keydown', 'keyup', 'beforecopy', 'copy', 'beforepaste', 'paste', 'focusin', 'blur', 'focus'])
  window.addEventListener(
    t,
    (e) => {
      if ((t === 'blur' || t === 'focus') && e.target !== window) return;
      const k = e.code ? ` ${e.key} ${e.code} meta=${e.metaKey} ime=${e.isComposing}` : '';
      send(`${t}${k} active=${el()}`);
      if (e.code)
        setTimeout(
          () =>
            send(
              `  after ${t} ${e.code}: prevented=${e.defaultPrevented} active=${el()} sel=${JSON.stringify(String(document.activeElement?.value ?? '').slice(0, 20))}`,
            ),
          0,
        );
    },
    true,
  );
window.addEventListener('error', (e) => send(`error ${e.message || e.target?.src}`), true);
send(`start platform=${navigator.platform} touch=${navigator.maxTouchPoints} ua=${navigator.userAgent}`);
setInterval(() => {
  const s = document.getElementById('noVNC_status');
  const v =
    (s?.className.includes('noVNC_open') ? s.textContent : '') +
    '|' +
    document.getElementById('noVNC_clipboard_text')?.value;
  if (v !== window.lastV) send('status ' + (window.lastV = v));
}, 200);
window.addEventListener('DOMContentLoaded', () =>
  send(`page clipboard-keys=${!!document.querySelector('script[src*=sandux-clipboard]')} url=${location.search}`),
);
// When the password field appears, report where it is on the screen (to click it with a real mouse)
const wait = setInterval(() => {
  const r = document.getElementById('noVNC_password_input')?.getBoundingClientRect();
  if (!r?.width) return;
  clearInterval(wait);
  setTimeout(() => {
    const q = document.getElementById('noVNC_password_input').getBoundingClientRect();
    send(
      `input ${Math.round(screenX + (outerWidth - innerWidth) / 2 + q.x + q.width / 3)} ${Math.round(screenY + outerHeight - innerHeight + q.y + q.height / 2)}`,
    );
  }, 800);
}, 200);
