// One API for both hosts: Electron's preload (window.qaiHost) or the dev server's HTTP endpoints.
export async function connect(on) {
  const host = window.qaiHost;
  const waiting = new Map(); let seq = 0;
  const receive = (msg) => {
    if (msg.event) return on[msg.event]?.(msg.data);
    const w = waiting.get(msg.id); if (!w) return; waiting.delete(msg.id);
    msg.error ? w.reject(new Error(msg.error)) : w.resolve(msg.result);
  };
  let send;
  if (host) { host.onMessage(receive); send = (m) => host.send(m); }
  else {
    const token = new URLSearchParams(location.search).get('token') || '';
    const events = new EventSource(`/events?token=${token}`);
    events.onmessage = (e) => receive(JSON.parse(e.data));
    await new Promise((resolve) => { events.onopen = resolve; events.onerror = resolve; });
    send = (m) => fetch(`/call?token=${token}`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(m) });
  }
  const call = (method, params = {}) => new Promise((resolve, reject) => { const id = ++seq; waiting.set(id, { resolve, reject }); send({ id, method, params }); })
    .catch((e) => { console.warn(method, e.message); on.state({ app: { ...(window.lastApp || {}), toast: e.message } }); return null; });
  return {
    call,
    pick: async (opts) => (host ? host.pick(opts) : prompt(opts?.title || 'Path')),
    pathFor: (file) => (host ? host.pathFor(file) : null),
    ready: () => call('ready'),
  };
}
