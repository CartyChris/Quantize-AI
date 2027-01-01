const { contextBridge, ipcRenderer, webUtils } = require('electron');
contextBridge.exposeInMainWorld('qaiHost', {
  send: (msg) => ipcRenderer.send('qai', msg),
  onMessage: (cb) => ipcRenderer.on('qai', (_e, msg) => cb(msg)),
  pick: (opts) => ipcRenderer.invoke('pick', opts),
  pathFor: (file) => webUtils.getPathForFile(file),
});
