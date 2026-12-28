// Lets a person open and download files in the browser. Playwright loads this for every page (PLAYWRIGHT_MCP_INIT_PAGE).
//
// Playwright waits for the file chooser on every page, for the upload command; and while anything waits for that, Chromium
// shows no dialog. So a person who pressed "open a file" saw nothing happen, and Claude's commands were refused from then
// on, until it dealt with a chooser that it knew nothing of. Here it waits only while a command is at work on the page.
//
// It also takes every download, and puts it into a hidden folder. Put a copy of what a person downloads into ~/Downloads.
//
// This reaches into Playwright (the tab that belongs to a page, and how its commands run). If a new version looks different,
// leave everything as it is; tests/browser.sh notices.
const fs = require('fs');
const os = require('os');
const path = require('path');

exports.default = async ({ page }) => {
  const tab = Object.getOwnPropertySymbols(page).map((s) => page[s]).find((t) => t?.page === page);
  const waiting = page.listeners('filechooser');
  if (typeof tab?.waitForCompletion !== 'function' || !waiting.length) return;

  const run = tab.waitForCompletion;
  let running = 0;
  const start = () => { if (!running++) for (const w of waiting) page.on('filechooser', w); };
  const stop = () => { if (!--running) for (const w of waiting) page.off('filechooser', w); };
  tab.waitForCompletion = async function (...args) {
    start();
    try {
      return await run.apply(this, args);
    } finally {
      stop();
    }
  };
  for (const w of waiting) page.off('filechooser', w);

  page.on('download', async (download) => {
    if (running) return;
    try {
      await download.saveAs(unused(path.join(os.homedir(), 'Downloads'), download.suggestedFilename()));
    } catch { /* cancelled, or the page is gone */ }
  });
};

// A name in the folder that is not taken: x.txt, x (1).txt, x (2).txt and so on
function unused(folder, name) {
  fs.mkdirSync(folder, { recursive: true });
  const { name: stem, ext } = path.parse(path.basename(name) || 'download');
  for (let n = 0; ; n++) {
    const file = path.join(folder, (n ? `${stem} (${n})` : stem) + ext);
    try {
      fs.closeSync(fs.openSync(file, 'wx'));
      return file;
    } catch (e) {
      if (e.code !== 'EEXIST') throw e;
    }
  }
}
