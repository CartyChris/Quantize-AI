// The web twin of CompareView and CompareCard (HarnessViews.swift).
import { h } from '../lib.js';
import { icon } from '../icons.js';
import { card, chip, button, sectionTitle, formatIcon, emptyPane, markdown, bytes, FORMATS, spinner } from '../components.js';
import { hasAI } from './quantize.js';

export const title = 'Compare';
export const subtitle = () => 'One prompt, several quantization levels';

export const render = (state, api) => {
  const c = state.compare || {}, app = state.app || {}, selected = c.selected || [], results = c.results || [];
  const models = (app.library || []).filter((m) => m.format !== 'hf' || app.mlx);
  const done = results.filter((r) => r.state === 'done').length;
  return h('div.split',
    h('div.pane.compare-side', sectionTitle('Models'), h('div.secondary', { style: { 'font-size': '11.5px' } }, 'Pick up to four. They run one after another so each gets the whole machine.'),
      h('div.compare-models', models.map((m) => {
        const on = selected.includes(m.id);
        return h('button', { class: on && 'on', disabled: c.isRunning, 'aria-pressed': String(on), onclick: () => api.call('compare.toggle', { id: m.id }) },
          h('span', { class: on ? 'brand-icon' : 'tertiary' }, icon(on ? 'checkmark.circle.fill' : 'circle', 16)),
          h('div.col.grow', { style: { gap: '1px' } }, h('b.ellipsis', { style: { 'font-size': '12px', 'font-weight': 500 } }, m.name), h('div.small.secondary', `${FORMATS[m.format] || m.format} · ${bytes(m.sizeBytes)}`)));
      })),
      sectionTitle('Prompt'),
      h('textarea', { 'aria-label': 'Prompt', oninput: (e) => api.set('compare.prompt', e.target.value), value: c.prompt || '' }),
      h('div.row', c.isRunning ? h('button.btn.primary.destructive', { onclick: () => api.call('compare.stop') }, icon('stop.fill', 14), 'Stop')
        : button(`Run ${selected.length} Model${selected.length === 1 ? '' : 's'}`, { kind: 'primary', symbol: 'play.fill', disabled: !selected.length, onclick: () => api.call('compare.run') }))),
    h('div.compare-main', !results.length ? emptyPane('Same prompt, side by side', 'rectangle.split.2x1', 'Choose the original and a few quantized steps to see exactly what each one loses — and how much faster it runs.')
      : h('div.col', { style: { padding: '20px', gap: '14px' } },
        done > 1 && card({ highlighted: !!c.verdict }, h('div.row', { style: { 'flex-wrap': 'nowrap', 'align-items': 'flex-start', gap: '12px' } }, h('span.brand-icon', icon('sparkles', 17)),
          h('div.col', { style: { gap: '6px', 'align-items': 'flex-start' } }, h('p.selectable', { class: !c.verdict && 'secondary' }, c.verdict || 'Have your connected AI read every answer and tell you which variant held up.'),
            h('button.btn.soft.accent', { disabled: c.isJudging || c.isRunning || !hasAI(app), onclick: () => api.call('compare.judge') }, c.isJudging && spinner(), c.isJudging ? 'Judging…' : c.verdict ? 'Judge Again' : 'Judge with AI')))),
        h('div.compare-grid', results.map((r) => resultCard(r, api))))));
};

function resultCard(r, api) {
  const m = r.model;
  const badge = r.state === 'running' ? spinner() : r.state === 'done' ? r.tps != null && chip(`${r.tps.toFixed(0)} tok/s`, 'speedometer', 'green') : r.state === 'failed' ? chip('Failed', 'xmark', 'red') : chip('Waiting');
  return card(null, h('div.col', { style: { gap: '10px' } },
    h('div.row', { style: { 'flex-wrap': 'nowrap', gap: '10px' } }, formatIcon(m.format, 30),
      h('div.col.grow', { style: { gap: '1px' } }, h('b.ellipsis', m.name), h('div.small.secondary', `${bytes(m.sizeBytes)}${m.quant ? ` · ${m.quant}` : ''}`)), badge),
    h('hr.rule'),
    r.error ? h('div.bad-text.selectable', r.error) : !r.text ? h('div.tertiary', r.state === 'running' ? (r.loadSeconds == null ? 'Loading…' : 'Thinking…') : '—') : markdown(r.text, api),
    r.loadSeconds != null && h('div.small.tertiary', `Loaded in ${r.loadSeconds.toFixed(1)}s`)));
}
