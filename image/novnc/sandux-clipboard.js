// 画面（noVNC）で、いつものコピーと貼り付けのキーを使えるようにする。
//   Mac: Cmd+C / Cmd+V    ほか: Ctrl+Shift+C / Ctrl+Shift+V
//
// 自動の同期はしない。Mac のクリップボードを読むのは貼り付けのキーを押したとき、書き換えるのは
// コピーのキーを押したときだけ。同期すると、Mac でコピーしたパスワードなどが箱の中の AI に見え、
// AI が Mac のクリップボードを勝手に書き換えることもできてしまう。
//
// 読み書きはブラウザのふつうのコピーと貼り付けに任せる（許可の確認が出ず、Safari でも動く）。
// そのために、キーを押した瞬間だけ、見えない入力欄に移る。
import UI from './ui.js';

const mac = /^Mac/.test(navigator.platform);
const box = document.createElement('textarea');
box.setAttribute('aria-hidden', 'true');
box.tabIndex = -1;
box.style.cssText = 'position:fixed;left:-100px;top:0;width:1px;height:1px;opacity:0';
document.body.appendChild(box);

const back = () => { box.value = ''; UI.rfb?.focus({ preventScroll: true }); };
const show = (text, ms = 2000) => UI.showStatus(text, 'normal', ms);
const count = text => `${text.length}文字`;
const brief = (text) => {
    const line = text.trim().replace(/\s+/g, ' ');
    return line.slice(0, 60) + (line.length > 60 ? '…' : '');
};

// 箱の端末（tmux）は、選び終えた瞬間に色を消す。選べたことが分かるように、選んだ文字とコピーのしかたを出す。
// 箱の中の AI も「選択」を起こせるので、出すのは、使う人がマウスかキーを操作した直後だけ
let touched = -Infinity;
for (const type of ['mouseup', 'keyup']) window.addEventListener(type, () => { touched = performance.now(); }, true);
const selected = (text) => {
    if (!text.trim() || performance.now() - touched > 1500) return;
    show(`${mac ? 'Cmd+C' : 'Ctrl+Shift+C'} を押すとコピーします（選んだだけで、まだコピーしていません・${count(text)}）: ${brief(text)}`, 5000);
};
const receive = UI.clipboardReceive;
UI.clipboardReceive = (e) => { receive(e); selected(e.detail.text); };
UI.rfb?.addEventListener('clipboard', e => selected(e.detail.text));    // もうつながっているとき

window.addEventListener('keydown', (e) => {
    const held = mac ? e.metaKey && !e.ctrlKey : e.ctrlKey && e.shiftKey && !e.metaKey;
    if (!held || e.altKey || !['KeyC', 'KeyV'].includes(e.code)) return;
    // noVNC 自身の入力欄（パスワードなど）では、ブラウザのふつうの動きのままにする
    if (!UI.connected || document.activeElement?.matches('input, textarea, select')) return;

    e.stopImmediatePropagation();       // noVNC に渡すと、箱に「v」などと打ち込まれてしまう
    UI.rfb._keyboard?._allKeysUp?.();      // 箱の側では、Cmd や Ctrl を離したことにする

    if (e.code === 'KeyC') {
        // 箱で最後に選んだ文字。noVNC が、選ばれるたびにこの欄に入れている
        const text = document.getElementById('noVNC_clipboard_text').value;
        if (!text) { e.preventDefault(); show('箱の中で、先に文字をドラッグして選んでください'); return; }
        box.value = text;
        box.focus({ preventScroll: true });
        box.select();
        if (!mac) { e.preventDefault(); document.execCommand('copy'); }  // Ctrl+Shift+C はブラウザのコピーではない
        // 何をコピーしたかを見せる（選んだあとに、AI が中身をすり替えることもできるため）
        show(`コピーしました（${count(text)}）: ${brief(text)}`);
    } else {
        box.focus({ preventScroll: true });
    }
    setTimeout(back, 300);
}, true);

box.addEventListener('paste', (e) => {
    e.preventDefault();
    const text = e.clipboardData.getData('text/plain');
    back();
    if (!text || !UI.connected) return;
    UI.rfb.clipboardPasteFrom(text);
    // Shift+Insert: 端末（xterm）でも Chromium でも「貼り付け」になる
    UI.rfb.sendKey(0xffe1, 'ShiftLeft', true);
    UI.rfb.sendKey(0xff63, 'Insert');
    UI.rfb.sendKey(0xffe1, 'ShiftLeft', false);
});
