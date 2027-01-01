// Electron host: one window, one qai-server child, messages passed straight through.
const { app, BrowserWindow, ipcMain, dialog, shell, Menu } = require('electron');
const { spawn } = require('child_process');
const path = require('path');
const fs = require('fs');
const readline = require('readline');

const root = app.isPackaged ? process.resourcesPath : path.join(__dirname, '..');
const exe = process.platform === 'win32' ? 'qai-server.exe' : 'qai-server';
const serverPath = process.env.QAI_SERVER_BIN || (app.isPackaged ? path.join(root, 'engine', exe) : path.join(root, '.build-server', 'debug', exe));
// The llama.cpp that ships with the app (fetch-llama.js); QAI_LLAMA_BIN set by the user wins.
const llama = path.join(app.isPackaged ? root : __dirname, 'llama-bin');
let child, win;

function start() {
  child = spawn(serverPath, [], { env: { ...(fs.existsSync(llama) && { QAI_LLAMA_BIN: llama }), ...process.env, QAI_RESOURCES: path.join(root, 'Resources') }, stdio: ['pipe', 'pipe', 'inherit'], windowsHide: true });
  readline.createInterface({ input: child.stdout }).on('line', (line) => {
    let msg; try { msg = JSON.parse(line); } catch { return; }
    if (msg.event === 'openURL') { if (/^https?:\/\//.test(msg.data.url)) shell.openExternal(msg.data.url); return; }
    if (msg.event === 'reveal') { shell.showItemInFolder(msg.data.path); return; }
    win?.webContents.send('qai', msg);
  });
  const down = (why) => win?.webContents.send('qai', { event: 'down', data: why });
  child.on('error', (e) => down(`The engine could not start: ${e.message}`));
  child.on('exit', (code) => down(`The engine stopped (code ${code}). Restart the app.`));
}

app.whenReady().then(() => {
  Menu.setApplicationMenu(null);
  win = new BrowserWindow({ width: 1280, height: 840, minWidth: 1000, minHeight: 660, title: 'Quantize AI', backgroundColor: '#1e1e1e',
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: true, nodeIntegration: false, sandbox: true } });
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  win.webContents.on('will-navigate', (e) => e.preventDefault());
  win.loadFile(path.join(__dirname, 'ui', 'index.html'));
  start();
});
ipcMain.on('qai', (_e, msg) => child?.stdin.writable && child.stdin.write(JSON.stringify(msg) + '\n'));
ipcMain.handle('pick', async (_e, opts = {}) => {
  const title = opts.title || 'Choose';
  if (opts.kind === 'save') { const r = await dialog.showSaveDialog(win, { title, filters: opts.filters }); return r.canceled ? null : r.filePath; }
  // Windows and Linux cannot offer files and folders in one dialog, so ask which.
  let properties = [opts.kind === 'folder' ? 'openDirectory' : 'openFile'];
  if (opts.kind === 'model' || !opts.kind) {
    const { response } = await dialog.showMessageBox(win, { message: 'What kind of model?', buttons: ['GGUF file', 'Model folder', 'Cancel'], cancelId: 2 });
    if (response === 2) return null;
    properties = [response === 1 ? 'openDirectory' : 'openFile'];
  }
  const r = await dialog.showOpenDialog(win, { title, properties, filters: opts.filters });
  return r.canceled ? null : r.filePaths[0];
});
app.on('window-all-closed', () => app.quit());
app.on('before-quit', () => { child?.stdin.end(); setTimeout(() => child?.kill(), 1500); });
