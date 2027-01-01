// Everything that floats over the window: the agent bar, the activity box, the pet and confetti (Studio.swift).
import { h } from './lib.js';
import { icon } from './icons.js';
import { button, markdown } from './components.js';
import * as k from './studio-kit.js';

let ctx = null;   // the latest { state, api, ui }, for timers and document listeners

export function render(state, api, ui) {
  ctx = { state, api, ui };
  pet(state);
  confetti(state);
  return [state.agent?.showBar && agentBar(state, api, ui), hud(state, api, ui)].filter(Boolean);
}

// MARK: agent bar (Ctrl+K)
function agentBar(state, api, ui) {
  const agent = state.agent || {}, set = k.setter(state, api, ui), close = () => set('agent.showBar', false);
  const connected = !!state.app?.aiStatus?.ok, first = state.app?.library?.[0];
  const ideas = ['Which of my models would run best on this PC, and why?', 'Find a strong coding model under 6 GB on Hugging Face and tell me what to download',
    ...(first ? [`Quantize ${first.name} to the smallest size that keeps most of its quality`] : []), 'Build a 24-example dataset that teaches small HTML games, then train my smallest MLX model on it'];
  if (!document.querySelector('.agent-shade')) queueMicrotask(() => document.querySelector('.agent-input textarea')?.focus());
  const run = () => { if ((ctx.state.agent?.goal || '').trim() && !ctx.state.agent?.running) api.call('agent.run'); };
  return h('div.agent-shade', { 'data-key': 'agent', onclick: (e) => { if (e.target === e.currentTarget) close(); }, onkeydown: (e) => { if (e.key === 'Escape') close(); } },
    h('div.agent-bar.glass', { role: 'dialog', 'aria-label': 'Ask AI' },
      h('div.agent-input', h('span', { style: { color: 'var(--accent)', display: 'flex' } }, icon('sparkles', 22)),
        k.area(agent.goal, (v) => set('agent.goal', v), { placeholder: `Ask ${(connected && state.app?.activeKindTitle) || 'your AI'} to do anything in this app…`, rows: 1, onEnter: run, key: 'goal' }),
        h('button', { title: 'Ask', 'aria-label': 'Ask', disabled: !(agent.goal || '').trim() || agent.running, onclick: run }, icon('arrow.up.circle.fill', 28))),
      h('div.agent-ideas',
        !connected && h('div.icon-line.orange-text', { style: { padding: '10px', 'font-size': '12px' } }, icon('exclamationmark.circle', 13), h('span', 'No AI is connected. Add one in Settings, or load a model in Chat and pick “Model loaded in Chat”.')),
        ideas.map((i) => h('button', { onclick: () => { set('agent.goal', i); document.querySelector('.agent-input textarea')?.focus(); } }, icon('arrow.up.left', 13), h('span.ellipsis', i))))));
}

// MARK: activity box
const current = (c) => (c?.jobs || []).find((j) => j.id === (c.currentID ?? c.focus)) ?? [...(c?.jobs || [])].reverse().find(isRunning) ?? c?.jobs?.at(-1);
function isRunning(j) { return j.running ?? !j.finishedAt; }
const saved = (key, fallback) => { const v = Number(localStorage.getItem('qai.' + key)); return localStorage.getItem('qai.' + key) !== null && Number.isFinite(v) ? v : fallback; };
const save = (key, v) => localStorage.setItem('qai.' + key, String(v));
const clamp = (v, lo, hi) => Math.min(Math.max(v, Math.min(lo, hi)), Math.max(lo, hi));
const elapsed = (j) => k.fmt.duration(Math.max(0, ((j.finishedAt ? Date.parse(j.finishedAt) : Date.now()) - Date.parse(j.startedAt)) / 1000) || 0);

const ring = (job) => {
  const circle = (extra) => h('circle', { cx: 17, cy: 17, r: 15.5, fill: 'none', 'stroke-width': 3, 'stroke-linecap': 'round', ...extra });
  const C = 2 * Math.PI * 15.5, running = isRunning(job);
  return h('div.hud-ring',
    h('svg.track', { width: 34, height: 34, class: running && job.progress == null && 'turn' }, circle({ stroke: 'var(--line)' }),
      running && circle({ stroke: 'var(--accent)', 'stroke-dasharray': `${C * (job.progress == null ? 0.28 : Math.max(0.03, job.progress))} ${C}`, transform: 'rotate(-90 17 17)' })),
    running ? icon('sparkles', 14) : h('span', { class: job.ok ? 'green-text' : 'orange-text', style: { display: 'flex' } }, icon(job.ok ? 'checkmark' : 'exclamationmark', 15)));
};

const LOOKS = { thought: ['brain', 'rgb(168,120,240)'], tool: ['wrench.and.screwdriver.fill', 'rgb(70,140,245)'], result: ['arrow.turn.down.right', 'var(--green)'], final: ['checkmark.seal.fill', 'var(--green)'], error: ['exclamationmark.triangle.fill', 'var(--orange)'], info: ['circle.fill', 'var(--secondary)'] };
function stepRow(api, ui, step) {
  const [symbol, colour] = LOOKS[step.kind] || LOOKS.info, key = 'step' + step.id, open = ui.local[key];
  return h('div.step', h('span.icon-slot', { style: { color: colour, width: '16px', display: 'flex', 'justify-content': 'center', 'margin-top': '2px' } }, icon(symbol, step.kind === 'info' ? 6 : 12)),
    h('div.body',
      h('div.row.spread', { style: { 'flex-wrap': 'nowrap', 'align-items': 'baseline' } },
        step.kind === 'final' ? markdown(step.title, api) : h('div.title.selectable', { class: [step.kind === 'tool' && 'mono', step.kind === 'thought' && 'secondary'].filter(Boolean).join(' ') || false, style: step.kind === 'thought' ? { 'font-style': 'italic' } : false }, step.title),
        h('time', new Date(step.time).toLocaleTimeString())),
      step.detail && [h('div.detail.mono.selectable', { class: open ? 'pre' : 'clamp3' }, step.detail),
        step.detail.length > 160 && k.link(open ? 'Show less' : 'Show all', () => { ui.local[key] = !open; ui.render(); })]));
}

function hud(state, api, ui) {
  const c = state.activity, job = current(c);
  if ((state.app?.hudEnabled ?? true) === false || !c || c.dismissed || !job) return null;
  const set = k.setter(state, api, ui), open = !!c.expanded, running = isRunning(job), steps = job.steps || [], jobs = c.jobs || [];
  const w = open ? Math.min(saved('hud.w', 460), innerWidth - 24) : 320, ht = open ? Math.min(saved('hud.h', 440), innerHeight - 24) : 66;
  const x = clamp(saved('hud.x', 0), -(innerWidth - w - 24), 0), y = clamp(saved('hud.y', -76), -(innerHeight - ht - 24), 0);
  // Follow the newest step when one arrives.
  if (open && ui.local.stepCount !== `${job.id}:${steps.length}`) { ui.local.stepCount = `${job.id}:${steps.length}`; requestAnimationFrame(() => requestAnimationFrame(() => { const el = document.querySelector('.hud-steps'); if (el) el.scrollTop = el.scrollHeight; })); }
  const stopAll = () => ['agent.stop', 'quantize.cancel', 'train.cancel', 'compare.stop', 'lab.cancel', 'discover.cancelAll'].forEach((m) => api.call(m));
  return h('div.hud.glass', { 'data-key': 'hud', class: open && 'open', style: { width: w + 'px', height: ht + 'px', transform: `translate(${x}px,${y}px)` } },
    h('div.hud-head', { ondblclick: () => set('activity.expanded', !open) },
      ring(job),
      h('div.what', h('b', job.title), h('small', job.provider && [h('em', job.provider), ' · '], job.note || (running ? 'Working…' : 'Done'))),
      h('span.secondary.small', { 'data-elapsed': job.startedAt, 'data-finished': job.finishedAt || '' }, elapsed(job)),
      h('button.plain', { title: open ? 'Collapse' : 'Show every step', 'aria-label': open ? 'Collapse' : 'Show every step', onclick: () => set('activity.expanded', !open) }, icon(open ? 'chevron.down' : 'chevron.up', 12)),
      h('button.plain.quiet', { title: 'Hide until the next task', 'aria-label': 'Hide until the next task', onclick: () => set('activity.dismissed', true) }, icon('xmark', 11))),
    open && [
      h('div.hud-tools',
        k.menu(`${jobs.length} task${jobs.length === 1 ? '' : 's'}`, 'list.bullet', [...jobs].reverse().map((j) => ({ title: `${isRunning(j) ? '◌' : j.ok ? '✓' : '!'} ${j.title.slice(0, 60)}`, pick: () => set('activity.focus', j.id) })), { cls: 'quiet-menu' }),
        h('span.grow'),
        h('button.plain', { title: 'Copy the full log', 'aria-label': 'Copy the full log', onclick: () => k.copy(api, steps.map((s) => `[${s.kind}] ${s.title}\n${s.detail}`).join('\n\n'), 'Copied every step') }, icon('doc.on.doc', 13)),
        running && button('Stop', { symbol: 'stop.fill', tint: 'red', onclick: stopAll })),
      h('div.hud-steps',
        !steps.length && h('div.tertiary.center', { style: { 'padding-top': '20px', 'font-size': '12px' } }, 'Waiting for the first step…'),
        steps.map((s) => stepRow(api, ui, s)),
        !running && job.note && steps.at(-1)?.kind !== 'final' ? h('b.selectable', { style: { 'font-size': '12.5px', 'font-weight': '500' } }, job.note) : null),
      h('div.grip', { title: 'Resize' }, icon('arrow.up.left.and.arrow.down.right', 10))]);
}
setInterval(() => document.querySelectorAll('.hud [data-elapsed]').forEach((el) => { el.textContent = elapsed({ startedAt: el.dataset.elapsed, finishedAt: el.dataset.finished }); }), 1000);

// Dragging the box by its header, or resizing it by the grip.
document.addEventListener('pointerdown', (e) => {
  const grip = e.target.closest?.('.hud .grip'), head = e.target.closest?.('.hud-head');
  if ((!grip && !head) || e.target.closest('button')) return;
  const box = e.target.closest('.hud'), start = { x: e.clientX, y: e.clientY, w: box.offsetWidth, h: box.offsetHeight, sx: saved('hud.x', 0), sy: saved('hud.y', -76) };
  const move = (m) => {
    const dx = m.clientX - start.x, dy = m.clientY - start.y;
    if (grip) { save('hud.w', Math.max(340, start.w + dx)); save('hud.h', Math.max(220, start.h + dy)); save('hud.x', Math.min(0, start.sx)); save('hud.y', Math.min(0, start.sy)); }
    else { save('hud.x', clamp(start.sx + dx, -(innerWidth - box.offsetWidth - 24), 0)); save('hud.y', clamp(start.sy + dy, -(innerHeight - box.offsetHeight - 24), 0)); }
    ctx.ui.render();
  };
  const up = () => { removeEventListener('pointermove', move); removeEventListener('pointerup', up); };
  addEventListener('pointermove', move); addEventListener('pointerup', up);
});

// MARK: pet. It lives outside #root so that a redraw never restarts it.
const pip = { el: null, say: null, canvas: null, timer: 0, job: undefined, busy: false };
const pick = (list) => list[Math.floor(Math.random() * list.length)];
function say(options, force) {
  if (!force && !ctx.state.app?.petChatty) return;
  clearTimeout(pip.timer);
  pip.say.textContent = pick(options);
  pip.timer = setTimeout(() => { pip.say.textContent = ''; }, 2600);
}
function jump() {
  pip.el?.classList.add('hop');
  setTimeout(() => pip.el?.classList.remove('hop'), 220);
}
function mood() {
  const job = current(ctx.state.activity);
  if (job?.finishedAt && Date.now() - Date.parse(job.finishedAt) < 6000) return job.ok ? 'happy' : 'worried';
  return (ctx.state.activity?.jobs || []).some(isRunning) || ctx.state.chat?.isGenerating ? 'working' : 'idle';
}
function place(x = saved('pet.x', 250), y = saved('pet.y', -76)) { pip.el.style.left = 20 + x + 'px'; pip.el.style.bottom = 20 - y + 'px'; }
function pet(state) {
  const app = state.app || {};
  if (!app.petEnabled) { pip.el?.remove(); pip.el = null; return; }
  const size = app.petSize || 92, job = current(state.activity), busy = (state.activity?.jobs || []).some(isRunning);
  if (!pip.el) {
    pip.say = h('div.say.glass'); pip.canvas = h('canvas');
    pip.el = h('div.pet', { role: 'button', 'aria-label': 'Pet' }, pip.say, pip.canvas);
    pip.job = job?.id; pip.busy = busy;
    document.body.append(pip.el);
    place(); drag(); requestAnimationFrame(animate);
  }
  pip.el.title = `${app.petName || 'Pip'} — drag me around, or click to say hi`;
  Object.assign(pip.canvas.style, { width: size + 'px', height: size * 1.12 + 'px' });
  if (job?.id !== pip.job) { pip.job = job?.id; if (job) say(['Ooh, a new job!', 'On it.', 'Let’s go!']); }
  if (busy !== pip.busy) { pip.busy = busy; if (!busy) { say(job?.ok === false ? ['Hmm, that one needs a look.', 'We’ll get it next time.'] : ['Done!', 'Nice work.', 'Ta-da!']); jump(); } }
}
function drag() {
  pip.el.onpointerdown = (e) => {
    const start = { x: e.clientX, y: e.clientY, px: saved('pet.x', 250), py: saved('pet.y', -76) };
    let moved = false;
    pip.el.setPointerCapture(e.pointerId);
    const at = (m) => { const size = ctx.state.app?.petSize || 92; return [clamp(start.px + m.clientX - start.x, 0, Math.max(0, innerWidth - size - 40)), clamp(start.py + m.clientY - start.y, -(innerHeight - size - 60), 0)]; };
    pip.el.onpointermove = (m) => { moved ||= Math.hypot(m.clientX - start.x, m.clientY - start.y) > 2; if (moved) place(...at(m)); };
    pip.el.onpointerup = (m) => {
      pip.el.onpointermove = pip.el.onpointerup = null;
      if (moved) { const [x, y] = at(m); save('pet.x', x); save('pet.y', y); return; }
      jump();
      const app = ctx.state.app || {}, n = app.library?.length || 0;
      say([`Hi, I’m ${app.petName || 'Pip'}.`, `You have ${n} model${n === 1 ? '' : 's'}.`, `${Math.trunc(app.profile?.effectiveRAM || 0)} GB to play with!`, 'Smaller is cuter.', 'Bits are delicious.', 'Try Ctrl+K!'], true);
    };
  };
}
let petFrame = 0;
function animate(now) {
  if (!pip.el?.isConnected) return;
  requestAnimationFrame(animate);
  if (now - petFrame < 33) return;
  petFrame = now;
  face(matchMedia('(prefers-reduced-motion: reduce)').matches ? 1 : Date.now() / 1000);
}
function face(t) {
  const app = ctx.state.app || {}, w = app.petSize || 92, dpr = devicePixelRatio || 1, c = pip.canvas, feeling = mood(), hue = (app.petHue ?? 0.1) * 360;
  if (c.width !== Math.round(w * dpr)) { c.width = Math.round(w * dpr); c.height = Math.round(w * 1.12 * dpr); }
  const g = c.getContext('2d');
  g.setTransform(dpr, 0, 0, dpr, 0, 0); g.clearRect(0, 0, w, w * 1.12);
  const ellipse = (x, y, ew, eh, fill) => { g.beginPath(); g.ellipse(x + ew / 2, y + eh / 2, ew / 2, eh / 2, 0, 0, 7); g.fillStyle = fill; g.fill(); };
  const arc = (x, y, r, from, to) => { g.beginPath(); g.arc(x, y, r, from * Math.PI / 180, to * Math.PI / 180); g.strokeStyle = dark; g.lineCap = 'round'; g.stroke(); };
  const dark = 'rgb(33,33,31)', breathe = Math.sin(t * (feeling === 'working' ? 5 : 2)) * 0.02, sway = feeling === 'working' ? Math.sin(t * 5) * 2.5 : Math.sin(t * 1.1) * 1.2;
  ellipse(w * 0.2, w * 0.98, w * 0.6, w * 0.1, 'rgba(0,0,0,.18)');
  g.translate(w / 2, w * 0.97); g.rotate(sway * Math.PI / 180); g.scale(1 + breathe, 1 - breathe); g.translate(-w / 2, -w * 0.97);
  // HSB (h, .72, 1) over (h, .83, .97), written as HSL.
  const body = g.createLinearGradient(0, 0, 0, w);
  body.addColorStop(0, `hsl(${hue},100%,64%)`); body.addColorStop(1, `hsl(${hue},93%,57%)`);
  g.beginPath(); g.roundRect(w * 0.06, w * 0.07, w * 0.88, w * 0.9, w * 0.27); g.fillStyle = body; g.fill();
  const blink = t % 4.3 < 0.13 ? 0.08 : 1;
  const look = feeling === 'working' ? [Math.sin(t * 2.2) * w * 0.022, w * 0.015] : [Math.sin(t * 0.7) * w * 0.018, Math.cos(t * 0.5) * w * 0.012];
  for (const cx of [0.335, 0.665]) {
    const x = w * cx, y = w * 0.44;
    g.lineWidth = w * 0.04;
    if (feeling === 'happy') arc(x, y + w * 0.05, w * 0.09, 200, 340);
    else {
      const eh = w * 0.26 * blink;
      ellipse(x - w * 0.085, y - eh / 2, w * 0.17, eh, '#fff');
      if (blink > 0.5) { ellipse(x - w * 0.038 + look[0], y - w * 0.075 + look[1], w * 0.076, w * 0.15, dark); ellipse(x - w * 0.018 + look[0], y - w * 0.06 + look[1], w * 0.028, w * 0.036, '#fff'); }
    }
    ellipse(w * (cx < 0.5 ? 0.16 : 0.72), w * 0.56, w * 0.12, w * 0.07, 'rgba(235,102,92,.6)');
  }
  g.lineWidth = w * 0.042;
  if (feeling === 'worried') arc(w / 2, w * 0.78, w * 0.11, 200, 340);
  else if (feeling === 'working') { g.beginPath(); g.ellipse(w / 2, w * 0.68 + Math.sin(t * 5) * w * 0.006, w * 0.045, w * 0.04, 0, 0, 7); g.strokeStyle = dark; g.stroke(); }
  else arc(w / 2, w * 0.6, w * (feeling === 'happy' ? 0.17 : 0.14), 10, 170);
}

// MARK: confetti
let tick;
function confetti(state) {
  const next = state.app?.confettiTick;
  if (next === undefined) return;
  const first = tick === undefined, changed = next !== tick;
  tick = next;
  if (first || !changed || matchMedia('(prefers-reduced-motion: reduce)').matches) return;
  jump();
  const c = h('canvas.confetti'), W = innerWidth, H = innerHeight, dpr = devicePixelRatio || 1, start = performance.now();
  c.width = W * dpr; c.height = H * dpr;
  document.body.append(c);
  const g = c.getContext('2d'), rnd = (a, b) => a + Math.random() * (b - a);
  const bits = Array.from({ length: 130 }, () => ({ x: Math.random(), v: rnd(20, 260), spin: rnd(-7, 7), size: rnd(7, 13), hue: pick([0.58, 0.66, 0.74, 0.88, 0.12]) * 360, drift: rnd(0, 6) }));
  const step = (now) => {
    const e = (now - start) / 1000;
    if (e > 3.2) return c.remove();
    g.setTransform(dpr, 0, 0, dpr, 0, 0); g.clearRect(0, 0, W, H);
    for (const b of bits) {
      const y = -20 + b.v * e + 220 * e * e;
      if (y >= H + 20) continue;
      g.save(); g.translate(W * b.x + Math.sin(e * 3 + b.drift) * 26, y); g.rotate(b.spin * e);
      g.globalAlpha = Math.max(0, 1 - Math.max(0, e - 1.8));
      g.fillStyle = `hsl(${b.hue},100%,63%)`; g.beginPath(); g.roundRect(-b.size / 2, -b.size / 4, b.size, b.size / 2, 2); g.fill(); g.restore();
    }
    requestAnimationFrame(step);
  };
  requestAnimationFrame(step);
}
