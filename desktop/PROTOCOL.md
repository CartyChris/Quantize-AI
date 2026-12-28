# Desktop app (Windows and Linux)

`ui/` (web UI) ⇄ `main.js`/`preload.js` (Electron) or `dev-server.js` ⇄ `qai-server` (Swift, the Mac app's own stores) over stdio, one JSON object per line.

## Wire format
- UI → server: `{"id":1,"method":"chat.send","params":{...}}`  → `{"id":1,"result":…}` or `{"id":1,"error":"message"}`
- server → UI: `{"event":"state","data":{"app":{…},"chat":{…}}}` — each top-level key is a whole snapshot of one store; only changed stores are sent.
- Server asks the person something: `{"event":"confirm","data":{"id":"c1","title","message","action"}}` → UI calls `answer {id, value: true|false}`.

## Naming rule (no translation layer, so both sides can be written from the Swift)
- State keys: `app` is AppModel itself; `quantize`, `chat`, `compare`, `activity`, `lab`, `train`, `agent`, `nvidia`, `discover`, `toolServers`, … are AppModel's store properties.
- Inside a store, keys are the Swift property names (stored, plus computed ones the views read). Enums are their raw values (add `title`/`symbol` fields where views show them). URLs are path strings. Dates are ISO 8601.
- Method = `<store>.<swiftFunctionName>` (`app.` for AppModel); params use the Swift parameter names, e.g. `quantize.attach {"url":"/path"}`.
- Writing a property (a SwiftUI binding): `set {"path":"chat.temperature","value":0.7}`.
- `app.openURL {url}`, `app.reveal {path}` open a link or show a file.

## UI module contract
`ui/screens/<section>.js`, one per AppSection raw value, exports:
```js
export const title = 'Chat';
export const subtitle = (state) => '';          // optional
export const toolbar = (state, api, ui) => [];  // optional, nodes for the right of the toolbar
export const render = (state, api, ui) => node; // the screen body
```
- `state` is the merged snapshots; treat anything as possibly missing (`state.chat?.messages ?? []`).
- `api.call(method, params)`, `api.set(path, value)`, `api.pick({kind:'model'|'folder'|'file'|'save', title, filters})` → path or null.
- `ui.local` is this screen's view-only state (SwiftUI `@State`); mutate then `ui.render()`.
- Build with `h()` from `lib.js` and the components in `components.js`; icons by SF Symbol name in `icons.js` (add your own drawings for missing names; never copy Apple's).
- `ui/settings.js` exports `render(state, api, ui)` for the settings sheet; `ui/overlays.js` exports `render(state, api, ui)` returning an array of nodes (agent bar, activity box, pet, confetti).
- Never put model or server text into innerHTML.
