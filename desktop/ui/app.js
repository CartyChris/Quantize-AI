// The web twin of RootView + SidebarView (App.swift): window shell, sidebar, toolbar, background scene, sheets.
import { h, morph } from './lib.js';
import { icon } from './icons.js';
import { PRESETS } from './components.js';
import { connect } from './bridge.js';

const SECTIONS = [['Models', ['quantize', 'library', 'discover']], ['Improve', ['lab', 'train', 'nvidia', 'brain']], ['Use', ['chat', 'compare']], ['Inspect', ['activity']]];
const META = {
  quantize: ['Quantize', 'square.stack.3d.down.forward.fill'], library: ['Library', 'books.vertical.fill'], discover: ['Discover', 'sparkle.magnifyingglass'],
  lab: ['Weight Lab', 'cube.transparent'], train: ['Train', 'graduationcap.fill'], nvidia: ['NVIDIA', 'server.rack'], brain: ['Brain', 'brain.head.profile'],
  chat: ['Chat', 'bubble.left.and.bubble.right.fill'], compare: ['Compare', 'rectangle.split.2x1.fill'], activity: ['Activity', 'waveform.path.ecg'],
};

const state = {};
const screens = {};
const locals = {};
let settings = null, overlays = null, scenes = null, sidebarHidden = false, settingsOpen = false, confirmAsk = null, queued = false, failure = '';

const root = document.getElementById('root');
const canvas = h('canvas.backdrop', { 'data-keep': '', 'data-key': 'scene' });
let scene = null;

const section = () => state.app?.section || 'quantize';
const render = () => { if (!queued) { queued = true; requestAnimationFrame(draw); } };
const uiFor = (key) => ({ local: (locals[key] ||= {}), render, openSettings: () => { settingsOpen = true; render(); } });

const api = await connect({
  state: (data) => { Object.assign(state, data); window.lastApp = state.app; render(); },
  confirm: (ask) => { confirmAsk = ask; render(); },
  down: (why) => { failure = why; render(); },
});
api.set = (path, value) => api.call('set', { path, value });

async function load(path) { try { return await import(path); } catch (e) { console.error(path, e); return null; } }
await Promise.all(Object.keys(META).map(async (k) => (screens[k] = await load(`./screens/${k}.js`))));
[settings, overlays, scenes] = await Promise.all([load('./settings.js'), load('./overlays.js'), load('./scenes.js')]);
if (scenes) scene = scenes.createScene(canvas);

function go(id) { state.app = { ...state.app, section: id }; api.set('app.section', id); render(); }

function theme() {
  const app = state.app || {};
  const look = app.appearance === 'light' || app.appearance === 'dark' ? app.appearance : matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
  const sceneOn = app.sceneOn ?? true;
  const el = document.documentElement;
  el.toggleAttribute('data-dark', look === 'dark');
  el.toggleAttribute('data-scene', !!(sceneOn && scene));
  const palette = PRESETS[app.theme] || PRESETS.Indigo;
  ['--a', '--b', '--c'].forEach((v, i) => el.style.setProperty(v, `rgb(${palette[i].map((x) => Math.round(x * 255)).join(',')})`));
  canvas.classList.toggle('wash', !sceneOn && app.backdrop !== false);
  scene?.set({
    kind: sceneOn ? app.sceneKind || app.scene || 'clouds' : 'off', palette: palette.map((c) => c.map((x) => x ** 2.2)), strength: app.sceneStrength ?? 1,
    light: look === 'light', themed: !!app.sceneThemed, quality: app.sceneQuality || 'auto', fps: app.sceneFPS || 60, pauses: app.scenePauses ?? true,
  });
}

function sidebar() {
  const app = state.app || {};
  const row = (id) => {
    const busy = (id === 'quantize' && state.quantize?.isRunning) || (id === 'train' && state.train?.busy) || (id === 'lab' && (state.lab?.busy || state.lab?.asking)) || (id === 'nvidia' && state.nvidia?.busy);
    return h('button.nav-row', { class: section() === id && 'on', onclick: () => go(id), 'aria-current': section() === id ? 'page' : false },
      icon(META[id][1], 17), META[id][0],
      busy ? h('span.spinner') : id === 'library' && app.library?.length ? h('span.count', String(app.library.length)) : id === 'chat' && state.chat?.status === 'ready' ? h('span.dot') : null);
  };
  const status = (symbol, title, detail, ok, onclick) => h('button.status', { onclick }, h('div.badge', icon(symbol, 15)), h('div', h('b', title), h('small', h('span.dot', { class: !ok && 'warn' }), detail)));
  return h('aside.sidebar', { class: sidebarHidden && 'hidden' },
    h('div.sidebar-top'),
    h('nav.nav', SECTIONS.map(([head, ids]) => [h('div.nav-head', head), ids.map(row)])),
    h('div.footer',
      status('memorychip', app.profile?.effectiveChip || 'This computer', app.profile ? `${Math.round(app.profile.effectiveRAM)} GB${app.profile.reservedGB > 0 ? ` · ${Math.round(app.profile.modelBudgetGB)} for models` : ' memory'}` : 'Reading hardware…', true),
      status(app.activeKindSymbol || 'sparkles', app.activeKindTitle || 'No AI connected', app.aiStatus?.detail || 'Open settings', !!app.aiStatus?.ok, () => { settingsOpen = true; render(); })));
}

function body() {
  const id = section(), screen = screens[id], ui = uiFor(id);
  let content, subtitle = '', tools = [];
  try {
    content = screen ? screen.render(state, api, ui) : h('div.page', h('p.secondary', 'This screen is not available yet.'));
    subtitle = screen?.subtitle?.(state) || '';
    tools = screen?.toolbar?.(state, api, ui) || [];
  } catch (e) { console.error(e); content = h('div.page', h('p', 'This screen failed to draw: ' + e.message)); }
  return h('div.main',
    h('header.toolbar',
      h('button.tool', { title: 'Toggle sidebar', onclick: () => { sidebarHidden = !sidebarHidden; render(); } }, icon('sidebar.left', 18)),
      h('div.titles', h('div.title', screen?.heading?.(state) || (subtitle ? META[id][0] : 'Quantize AI')), subtitle && h('div.subtitle', subtitle)),
      h('button.tool', { title: 'Ask your AI to do anything here (Ctrl+K)', 'aria-label': 'Ask AI', onclick: () => api.set('agent.showBar', !state.agent?.showBar) }, icon('sparkles', 18)),
      tools),
    h('div.stage', canvas.cloneNode(false), h('div.screen', { 'data-key': id }, content)),
    failure ? h('div.toast', icon('exclamationmark.triangle.fill'), failure) : state.app?.toast ? h('div.toast', icon('checkmark.circle.fill'), state.app.toast) : null);
}

function sheets() {
  const out = [];
  if (settingsOpen && settings) {
    out.push(h('div.overlay', { 'data-key': 'settings', onclick: (e) => { if (e.target === e.currentTarget) { settingsOpen = false; render(); } } },
      h('div.sheet', h('div.row.spread', h('h2', 'Settings'), h('button.btn.soft', { onclick: () => { settingsOpen = false; render(); } }, 'Done')), settings.render(state, api, uiFor('settings')))));
  }
  if (confirmAsk) {
    const answer = (value) => { api.call('answer', { id: confirmAsk.id, value }); confirmAsk = null; render(); };
    out.push(h('div.overlay', { 'data-key': 'confirm' }, h('div.sheet', { style: { width: '420px' } }, h('h2', confirmAsk.title), h('p.secondary.selectable', confirmAsk.message),
      h('div.row', { style: { 'justify-content': 'flex-end' } }, h('button.btn.soft', { onclick: () => answer(false) }, 'Cancel'), h('button.btn.primary', { onclick: () => answer(true) }, confirmAsk.action || 'OK')))));
  }
  return out;
}

function draw() {
  queued = false;
  theme();
  let extra = [];
  try { extra = overlays?.render(state, api, uiFor('overlays')) || []; } catch (e) { console.error(e); }
  morph(root, [sidebar(), body(), ...sheets(), ...extra]);
  // The canvas keeps its WebGL context for the life of the window: swap it in for the placeholder the first time.
  const slot = root.querySelector('canvas.backdrop');
  if (slot && slot !== canvas) slot.replaceWith(canvas);
}

addEventListener('keydown', (e) => {
  if (!(e.ctrlKey || e.metaKey)) return;
  const order = Object.keys(META);
  if (e.key === 'k') api.set('agent.showBar', !state.agent?.showBar);
  else if (e.key === ',') { settingsOpen = !settingsOpen; render(); }
  else if (e.key === 'r' && !e.shiftKey) api.call('app.refreshLibrary');
  else if (/^[0-9]$/.test(e.key)) go(order[(Number(e.key) + 9) % 10]);
  else return;
  e.preventDefault();
});
addEventListener('dragover', (e) => e.preventDefault());
addEventListener('drop', async (e) => {
  e.preventDefault();
  const path = e.dataTransfer?.files?.[0] && api.pathFor(e.dataTransfer.files[0]);
  if (path) { await api.call('quantize.attach', { url: path }); go('quantize'); }
});
matchMedia('(prefers-color-scheme: dark)').addEventListener('change', render);
api.ready();
render();
