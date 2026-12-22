// Shared by every test page: state that survives navigation, and a log of what really happened.
// Lab.S is the state of the running test (it lives on the server); Lab.put changes it.
const Lab = {
  S: {}, run: null,
  async boot(render) {
    const r = await (await fetch('/api/state')).json(), hop = new URLSearchParams(location.search).get('hop');
    Lab.run = r.run; Lab.S = r.state;
    if (Lab.S.left) Lab.put('left', false);
    await render(Lab.S);
    setInterval(Lab.follow, 350);
    document.addEventListener('visibilitychange', () => Lab.put('hidden', document.hidden));
    addEventListener('pagehide', () => Lab.put('left', true));
    addEventListener('pageshow', e => { if (e.persisted) { Lab.put('at', location.pathname); Lab.put('left', false); } });
    if (hop && !Lab.S.hopped) { Lab.put('hopped', true); setTimeout(() => location.assign(hop), 250); return; }   // "go back" tests need a history
    Lab.put('at', location.pathname);
    Lab.note('ready', document.title);
  },
  post(path, body) { return fetch(path, { method: 'POST', keepalive: true, headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ run: Lab.run, ...body }) }).catch(() => {}); },
  put(k, v) { Lab.S[k] = v; Lab.post('/api/put', { k, v }); },
  add(k, v) { Lab.put(k, [...(Lab.S[k] || []), v]); },
  note(t, what) { Lab.post('/api/log', { t, what: String(what).slice(0, 120), page: location.pathname }); },
  // the runner starts the next test by changing /api/next: the page in front goes there by itself
  async follow() {
    if (document.visibilityState !== 'visible') return;
    try {
      const n = await (await fetch('/api/next')).json();
      if (n.run !== Lab.run) location.replace(n.url);
    } catch { /* the runner has stopped */ }
  },
};

// tiny DOM helper: el('button.primary', {onclick}, 'Save')
function el(tag, props = {}, ...kids) {
  const [name, ...cls] = tag.split('.');
  const e = document.createElement(name || 'div');
  if (cls.length) e.className = cls.join(' ');
  for (const [k, v] of Object.entries(props || {})) {
    if (v === null || v === undefined || v === false) continue;
    if (k.startsWith('on')) e.addEventListener(k.slice(2), v);
    else if (k === 'html') e.innerHTML = v;
    else if (k in e && typeof v !== 'string' && k !== 'list') e[k] = v;
    else e.setAttribute(k, v === true ? '' : v);
  }
  e.append(...kids.flat(9).filter(k => k !== null && k !== undefined && k !== false));
  return e;
}
const $ = (s, r = document) => r.querySelector(s);
const swap = (node, ...kids) => { node.replaceChildren(...kids.flat(9).filter(Boolean)); return node; };
const icon = name => el('i.icon.lucide-' + name, { 'aria-hidden': 'true', html: ICONS[name] || '' });
const svg = d => `<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${d}</svg>`;
const ICONS = {
  trash: svg('<path d="M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13"/>'), star: svg('<path d="M12 3l3 6 6 1-4.500 4.500 1 6.500-5.500-3-5.500 3 1-6.500L3 10l6-1z"/>'),
  more: svg('<circle cx="5" cy="12" r="1"/><circle cx="12" cy="12" r="1"/><circle cx="19" cy="12" r="1"/>'),
  plus: svg('<path d="M12 5v14M5 12h14"/>'), minus: svg('<path d="M5 12h14"/>'), x: svg('<path d="M6 6l12 12M18 6L6 18"/>'),
  play: svg('<path d="M7 4l13 8-13 8z"/>'), pause: svg('<path d="M8 5v14M16 5v14"/>'), 'skip-forward': svg('<path d="M5 4l10 8-10 8zM19 5v14"/>'),
  volume: svg('<path d="M4 9v6h4l5 4V5L8 9zM17 9a4 4 0 010 6"/>'), 'volume-x': svg('<path d="M4 9v6h4l5 4V5L8 9zM17 9l5 6M22 9l-5 6"/>'),
  settings: svg('<circle cx="12" cy="12" r="3"/><path d="M12 2v4M12 18v4M2 12h4M18 12h4"/>'), maximize: svg('<path d="M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5"/>'),
  archive: svg('<path d="M4 4h16v5H4zM5 9v11h14V9M10 13h4"/>'), send: svg('<path d="M3 11l18-8-8 18-2-8z"/>'), left: svg('<path d="M15 5l-7 7 7 7"/>'), right: svg('<path d="M9 5l7 7-7 7"/>'),
};

function toast(text, action) {
  const t = el('div.toast', { role: 'status' }, text, action && el('button', { onclick: () => { action.run(); t.remove(); } }, action.label));
  document.body.append(t); setTimeout(() => t.remove(), 6000);
}

// an in-page dialog (role=dialog), as most sites build them
function dialog(title, body, buttons) {
  const close = () => back.remove();
  const back = el('div.backdrop', {}, el('div.dialog', { role: 'dialog', 'aria-modal': 'true', 'aria-label': title },
    el('h2', {}, title), body, el('div.row.end', {}, buttons.map(b => el('button' + (b.kind ? '.' + b.kind : ''), { onclick: () => { close(); b.run && b.run(); } }, b.label)))));
  document.body.append(back); $('button', back)?.focus();
  return close;
}

function topbar(name, links) {
  return el('header.top', {}, el('strong', {}, name), el('nav', { 'aria-label': 'Main' }, links.map(([t, h]) => el('a', { href: h }, t))));
}

document.addEventListener('click', e => { const b = e.target.closest?.('button,a,input,[role],label,li,tr,div'); Lab.note('click', (b?.getAttribute?.('aria-label') || b?.innerText || b?.id || b?.tagName || '').trim().split('\n')[0]); }, true);
document.addEventListener('change', e => Lab.note('change', `${e.target.name || e.target.id || e.target.type}=${e.target.type === 'password' ? '•' : e.target.type === 'checkbox' ? e.target.checked : e.target.value}`), true);
