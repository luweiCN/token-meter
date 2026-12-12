import { app, BrowserWindow } from 'electron';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { registerIpcHandlers } from './ipc.js';
import { registerCodexAuto } from './codexAuto.js';
import { registerCodexReset } from './codexReset.js';
import { isPairURL, isRecord } from '../shared/pairing.js';
import { queueInvitation } from './pairInvitation.js';
import { queueSettingsOpen } from './settingsNavigation.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));

// dev 模式用独立的用户数据目录：与正式安装版共用时触发 Chromium 的
// singleton 冲突，后启动的实例白屏或直接退出。
if (process.env.VITE_DEV_SERVER_URL) {
  app.setPath('userData', `${app.getPath('userData')}-dev`);
}

let mainWindow: BrowserWindow | null = null;

export function getMainWindow(): BrowserWindow | null {
  return mainWindow;
}

export function createWindow(): BrowserWindow {
  const window = new BrowserWindow({
    width: 1180,
    height: 760,
    // 概览页在约 720px 以下无处可去（右栏已收进浮层、主区已单列），设下限止损（spec §7.5）。
    minWidth: 720,
    // OpenDesign 稿：红绿灯融进侧栏顶部（.sidebar-drag 留出拖拽区）。
    titleBarStyle: 'hiddenInset',
    webPreferences: {
      preload: path.join(__dirname, '../preload.js'),
      nodeIntegration: false,
      contextIsolation: true,
      sandbox: true
    }
  });

  mainWindow = window;
  window.on('closed', () => {
    if (mainWindow === window) {
      mainWindow = null;
    }
  });

  if (process.env.VITE_DEV_SERVER_URL) {
    void window.loadURL(process.env.VITE_DEV_SERVER_URL);
  } else {
    void window.loadFile(path.join(__dirname, '../../dist-renderer/index.html'));
  }

  focusMainWindow();

  return window;
}

export function focusMainWindow(): void {
  if (!mainWindow) {
    createWindow();
    return;
  }

  if (mainWindow.isMinimized()) {
    mainWindow.restore();
  }

  mainWindow.show();
  mainWindow.focus();
  app.focus({ steal: true });
}

export function registerAppLifecycle(): void {
  const incoming = process.env.TOKENMETER_PAIR_INVITATION;
  delete process.env.TOKENMETER_PAIR_INVITATION;
  const invitation = isPairURL(incoming) ? incoming : undefined;
  const openSettings = process.argv.includes('--open-settings');
  const launchData = {
    ...(invitation ? { invitation } : {}),
    ...(openSettings ? { openSettings } : {})
  };
  if (!app.requestSingleInstanceLock(launchData)) {
    app.quit();
    return;
  }
  if (invitation) queueInvitation(invitation);
  if (openSettings) queueSettingsOpen();
  app.on('second-instance', (_event, _argv, _directory, data: unknown) => {
    const added = isRecord(data) && queueInvitation(data.invitation);
    const requested = isRecord(data) && data.openSettings === true;
    if (requested) queueSettingsOpen();
    focusMainWindow();
    if (added) mainWindow?.webContents.send('pair:link');
    if (requested) mainWindow?.webContents.send('settings:openRequested');
  });

  app.whenReady().then(() => {
    // Dock 图标：内嵌 Electron.app 的默认图标换成品牌图。vite 把主进程打到
    // dist-main/main/ 子目录，assets 在 Electron/assets → 上两级。必须 try/catch：
    // setIcon 抛错会中断 whenReady 链，IPC handler 全部注册不上、整页报
    // No handler registered（实测踩过）。图标失败只能是装饰性损失。
    try {
      app.dock?.setIcon(path.join(__dirname, '../../assets/dock-icon.png'));
    } catch {
      /* 图标加载失败不影响功能 */
    }
    registerIpcHandlers();
    registerCodexReset(getMainWindow);
    registerCodexAuto(getMainWindow);
    createWindow();
  });

  app.on('activate', () => {
    if (BrowserWindow.getAllWindows().length === 0) {
      createWindow();
      return;
    }

    focusMainWindow();
  });

  app.on('window-all-closed', () => {
    if (process.platform !== 'darwin') app.quit();
  });
}

registerAppLifecycle();
