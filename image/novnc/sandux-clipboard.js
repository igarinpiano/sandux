// Makes the usual copy and paste keys work on the screen (noVNC).
//  Mac: Cmd+C / Cmd+V    others: Ctrl+Shift+C / Ctrl+Shift+V
//
// There is no automatic sync. Your clipboard is read only when you press the paste key, and written only when you
// press the copy key. With sync, the AI in the box could see passwords and other things you copy elsewhere, and
// could overwrite your clipboard whenever it liked.
//
// Reading and writing is left to the browser's ordinary copy and paste (no permission prompts, and it works in Safari).
// For that, the focus moves to an invisible text field just for the moment the key is pressed.
import UI from './ui.js';

const mac = /^Mac/.test(navigator.platform);
const box = document.createElement('textarea');
box.setAttribute('aria-hidden', 'true');
box.tabIndex = -1;
box.style.cssText = 'position:fixed;left:-100px;top:0;width:1px;height:1px;opacity:0';
document.body.appendChild(box);

const back = () => { box.value = ''; UI.rfb?.focus({ preventScroll: true }); };
const show = (text, ms = 2000) => UI.showStatus(text, 'normal', ms);
const count = text => `${text.length} character${text.length === 1 ? '' : 's'}`;
const brief = (text) => {
    const line = text.trim().replace(/\s+/g, ' ');
    return line.slice(0, 60) + (line.length > 60 ? '...' : '');
};

// The box's terminal (tmux) drops the highlight as soon as you finish selecting. To show that it worked, display the
// selected text and how to copy it. The AI in the box can cause a "selection" too, so only right after you used the mouse or keys
let touched = -Infinity;
for (const type of ['mouseup', 'keyup']) window.addEventListener(type, () => { touched = performance.now(); }, true);
const selected = (text) => {
    if (!text.trim() || performance.now() - touched > 1500) return;
    show(`Press ${mac ? 'Cmd+C' : 'Ctrl+Shift+C'} to copy (selected, but not copied yet; ${count(text)}): ${brief(text)}`, 5000);
};
const receive = UI.clipboardReceive;
UI.clipboardReceive = (e) => { receive(e); selected(e.detail.text); };
UI.rfb?.addEventListener('clipboard', e => selected(e.detail.text));    // if it is already connected

window.addEventListener('keydown', (e) => {
    const held = mac ? e.metaKey && !e.ctrlKey : e.ctrlKey && e.shiftKey && !e.metaKey;
    if (!held || e.altKey || !['KeyC', 'KeyV'].includes(e.code)) return;
    // In noVNC's own fields (the password and so on), leave everything to the browser
    if (!UI.connected || document.activeElement?.matches('input, textarea, select')) return;

    e.stopImmediatePropagation();       // or noVNC would type a "v" or so into the box
    UI.rfb._keyboard?._allKeysUp?.();      // as far as the box knows, Cmd or Ctrl was released

    if (e.code === 'KeyC') {
        // The text last selected in the box. noVNC puts it into this field at every selection
        const text = document.getElementById('noVNC_clipboard_text').value;
        if (!text) { e.preventDefault(); show('Select text in the box first, by dragging'); return; }
        box.value = text;
        box.focus({ preventScroll: true });
        box.select();
        if (!mac) { e.preventDefault(); document.execCommand('copy'); }  // Ctrl+Shift+C is not a copy key in browsers
        // Show what was copied (the AI could have swapped it after you selected it)
        show(`Copied (${count(text)}): ${brief(text)}`);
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
    // Shift+Insert: means paste both in the terminal (xterm) and in Chromium
    UI.rfb.sendKey(0xffe1, 'ShiftLeft', true);
    UI.rfb.sendKey(0xff63, 'Insert');
    UI.rfb.sendKey(0xffe1, 'ShiftLeft', false);
});
