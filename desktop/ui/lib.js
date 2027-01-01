// Tiny DOM helpers: h() builds nodes, morph() patches the live tree so focus, scroll and text selection survive a state update.
const EVENTS = ['onclick', 'oninput', 'onchange', 'onkeydown', 'ondragover', 'ondragleave', 'ondrop', 'ondblclick', 'oncontextmenu'];
const PROPS = ['value', 'checked', 'disabled', 'selected'];

export function h(tag, props, ...kids) {
  const [name, ...classes] = tag.split('.');
  const svg = ['svg', 'path', 'circle', 'rect', 'g', 'line', 'polyline', 'ellipse', 'text', 'defs', 'linearGradient', 'stop'].includes(name);
  const el = svg ? document.createElementNS('http://www.w3.org/2000/svg', name) : document.createElement(name || 'div');
  if (classes.length) el.setAttribute('class', classes.join(' '));
  if (props && (props instanceof Node || typeof props !== 'object' || Array.isArray(props))) { kids.unshift(props); props = null; }
  for (const [k, v] of Object.entries(props || {})) {
    if (v === undefined || v === null || v === false) continue;
    if (EVENTS.includes(k) || PROPS.includes(k)) el[k] = v;
    else if (k === 'class') el.setAttribute('class', `${el.getAttribute('class') || ''} ${v}`.trim());
    else if (k === 'style' && typeof v === 'object') for (const [p, x] of Object.entries(v)) el.style.setProperty(p, x);
    else if (k === 'html') el.innerHTML = v;                       // only for our own icon paths, never for model or server text
    else el.setAttribute(k, v === true ? '' : v);
  }
  for (const kid of kids.flat(Infinity)) if (kid !== null && kid !== undefined && kid !== false) el.append(kid instanceof Node ? kid : String(kid));
  return el;
}

export function morph(parent, next) {
  const old = [...parent.childNodes];
  next.forEach((n, i) => {
    const o = old[i];
    if (!o) return parent.append(n);
    if (o.nodeType !== n.nodeType || o.nodeName !== n.nodeName || (o.dataset?.key ?? '') !== (n.dataset?.key ?? '')) return parent.replaceChild(n, o);
    patch(o, n);
  });
  for (const o of old.slice(next.length)) o.remove();
}

function patch(o, n) {
  if (o.nodeType === Node.TEXT_NODE) { if (o.data !== n.data) o.data = n.data; return; }
  if (o.dataset?.keep !== undefined) return;                       // canvases and other nodes that manage themselves
  for (const a of [...o.attributes]) if (!n.hasAttribute(a.name)) o.removeAttribute(a.name);
  for (const a of n.attributes) if (o.getAttribute(a.name) !== a.value) o.setAttribute(a.name, a.value);
  for (const e of EVENTS) if (o[e] !== n[e]) o[e] = n[e];
  if (n.dataset?.html !== undefined) { if (o.innerHTML !== n.innerHTML) o.innerHTML = n.innerHTML; }
  else morph(o, [...n.childNodes]);
  for (const p of PROPS) if (p in n && o[p] !== n[p] && !(p === 'value' && document.activeElement === o)) o[p] = n[p];
}
