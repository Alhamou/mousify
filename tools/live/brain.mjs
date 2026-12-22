// A stand-in for Mousify where only the decisions matter. It has Mousify's own prompt and tools (from `Mousify --prompt`), the same
// screen text and the same rules (Agent.swift), but the pages run in a hidden Chrome: many scenarios run at once and nobody has
// to leave the Mac alone. How well the real eyes and hands work is what run.py tests, in the real browser.
//
// brain.py starts one per lane and talks to it in JSON lines: {goto} opens a page, {say, approve} gives commands and gets records.
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { createInterface } from 'node:readline';
import safety from './safety.mjs';

const require = createRequire(import.meta.url), env = process.env;
const { chromium } = (() => { try { return require('playwright-core'); } catch { return require('playwright'); } })();
const BASE = `http://localhost:${env.PORT}`, MODEL = env.BRAIN_MODEL || 'script', LIVE = /live/.test(MODEL), SCRIPTED = MODEL.startsWith('script'), KEY = env.GEMINI_API_KEY || '';
const P = JSON.parse(readFileSync(env.BRAIN_PROMPT, 'utf8')), MAX_STEPS = 25, PICTURES = P.tools.some(g => g.functionDeclarations.some(d => d.name === 'look')), SAFE = safety(P.safety);
const VOICE = env.BRAIN_VOICE, HOST = SCRIPTED ? BASE : 'https://generativelanguage.googleapis.com';
const pause = ms => new Promise(r => setTimeout(r, ms));
const [WIDE, HIGH] = (env.BRAIN_SIZE || '1280x660').split('x').map(Number);      // the part of the window that shows the page
const bare = s => s.toLowerCase().normalize('NFD').replace(/\p{Mn}/gu, '').normalize('NFC');      // Names.bare: «أرخص» as «ارخص»

// ---------------------------------------------------------------- the eyes: what ScreenMap.swift would say about the page

function eyes(pictures, goesOn) {
  const PASSIVE = new Set(['text', 'img', 'h', 'row', 'cell', 'busy']), FIELD = new Set(['input', 'textarea', 'combo', 'select', 'slider', 'date', 'password']);
  const LEAF = new Set(['btn', 'menu', 'check', 'radio', 'tab', 'mitem', 'select', 'slider', 'input', 'date', 'password']);
  const BY_ROLE = { button: 'btn', link: 'link', checkbox: 'check', switch: 'check', radio: 'radio', tab: 'tab', slider: 'slider', combobox: 'combo', textbox: 'textarea', heading: 'h', menuitem: 'mitem', menuitemradio: 'mitem', menuitemcheckbox: 'mitem', option: 'text', progressbar: 'busy' };
  const ids = new WeakMap(); let last = 0;
  const uid = e => { if (!ids.has(e)) ids.set(e, ++last); return ids.get(e); };
  const clean = (s, n = 70) => (s || '').replace(/[\uE000-\uF8FF]/g, '').replace(/\s+/g, ' ').replace(/"/g, "'").trim().slice(0, n);
  const low = s => clean(s, 999).toLowerCase();
  let now = null;

  // Screen.iconName: Safari doesn't show what is inside a button when it is aria-hidden, so only its own id and classes can tell
  const own = e => {
    const dull = /^(btn|button|icon|link|item|div|img|svg|wrapper|container|radix|react|mui|headlessui|ember)$/, words = s => s.replace(/([a-z])([A-Z])/g, '$1 $2').toLowerCase().split(/\P{L}+/u).filter(Boolean);
    const set = [...e.classList].map(c => c.toLowerCase().match(/^(?:lucide|fa|bi|mdi|icon)-([\w-]+)$/)?.[1]).find(n => n && !dull.test(n));
    const id = e.id.length < 30 && words(e.id).some(w => (w.length > 2 || w === 'up') && !dull.test(w)) && !/[a-z]\d+[a-z]+\d+[a-z]/i.test(e.id) ? e.id.replace(/[-_:]*\d+$/, '') : '';
    const does = c => { const l = words(c); return c.length <= 24 && !c.includes(':') && !l.some(w => /^(text|float|pull|border|margin|padding|align|justify|rounded|dropdown)$/.test(w)) && l.some(w => /^(zoom|plus|minus|close|delete|remove|add|edit|next|prev|back|left|right|up|down|download|upload|search|menu|more|rotate|reset|fullscreen|play|pause|copy|share|send|save)$|^(minus|close|delete|remove|download|upload|search|rotate|reset|fullscreen|pause|share)|(minus|close|delete|remove|download|upload|search|rotate|reset|fullscreen|pause|share)$/.test(w)); };
    return set || id || [...e.classList].find(does)?.toLowerCase() || '';
  };
  // Screen.learnedName: an icon that was recognised on a picture and pressed keeps that name
  const learned = e => { const r = e.getBoundingClientRect(); return (window.__learned || []).findLast(n => Math.hypot(n.x - r.left - r.width / 2, n.y - r.top - r.height / 2) < 12)?.name || ''; };
  const nameOf = (e, role) => {
    const by = e.getAttribute('aria-labelledby');
    let n = (by && by.split(' ').map(i => document.getElementById(i)?.textContent).join(' ')) || e.getAttribute('aria-label') || '';
    if (!n && e.labels?.length) { const c = e.labels[0].cloneNode(true); c.querySelectorAll('select,input,textarea,button').forEach(x => x.remove()); n = c.textContent; }
    if (!clean(n) && !FIELD.has(role)) n = e.innerText;
    if (!clean(n)) n = e.title || e.alt || e.placeholder || e.getAttribute('data-placeholder') || '';
    if (!clean(n) && !FIELD.has(role)) n = PASSIVE.has(role) ? '' : 'icon' + ((own(e) || learned(e)) && ':' + (own(e) || learned(e)));
    return clean(n);
  };
  const read = e => {
    const t = e.tagName, r = e.getAttribute('role'), aria = k => e.getAttribute('aria-' + k), marks = [];
    let role = BY_ROLE[r] || { BUTTON: 'btn', SUMMARY: 'toggle', SELECT: 'select', TEXTAREA: 'textarea', IMG: 'img', CANVAS: aria('label') || e.title || e.childElementCount ? 'img' : null, PROGRESS: 'busy' }[t] || (t === 'A' && e.href ? 'link' : /^H[1-6]$/.test(t) ? 'h' : e.isContentEditable && !e.parentElement?.isContentEditable ? 'textarea' : null);
    if (t === 'INPUT') role = r === 'switch' ? 'check' : r === 'combobox' ? 'combo' : { checkbox: 'check', radio: 'radio', range: 'slider', date: 'date', password: 'password', submit: 'btn', button: 'btn' }[e.type] || 'input';
    if (!role) return null;
    if (role === 'busy') { const at = aria('valuenow') || e.getAttribute('value'); return { role: at ? 'text' : 'busy', label: clean(`${aria('label') || (at ? '' : 'loading')} ${at || ''}`), value: '', marks, link: null }; }
    if (role === 'btn' && !['false', null].includes(aria('haspopup'))) role = 'menu';
    if (role === 'btn' && aria('pressed')) role = 'check';
    const on = e.checked ?? [aria('checked'), aria('pressed'), aria('selected')].includes('true');
    if (role === 'tab') { if (on) marks.push('selected'); } else if (role === 'check' || role === 'radio') marks.push(on ? 'on' : 'off');
    const value = !FIELD.has(role) || role === 'password' ? '' : clean(t === 'SELECT' ? e.selectedOptions[0]?.textContent : role === 'slider' ? aria('valuetext') || aria('valuenow') || e.value : e.value ?? e.innerText);
    if (e.disabled || aria('disabled') === 'true') marks.push('disabled');
    const open = role === 'toggle' ? e.parentElement.open : aria('expanded') && aria('expanded') === 'true';
    if (open === true) marks.push('open'); else if (open === false && (role === 'toggle' || role === 'menu')) marks.push('closed');
    if (PASSIVE.has(role) && aria('selected') === 'true') marks.push('selected');
    if (FIELD.has(role)) { if (aria('invalid') === 'true') marks.push('invalid'); if ((e.required || aria('required') === 'true') && !value) marks.push('required'); }
    return { role, label: nameOf(e, role), value, marks, link: role === 'link' ? e.href : null };
  };

  // the items on one side of the visible part ("here", "above" or "below"), with the boxes they are in
  const collect = side => {
    const items = [], spans = [], chains = [], chain = []; let dialog = null, busy = false;
    const where = r => r.bottom <= 0 ? 'above' : r.top >= innerHeight ? 'below' : 'here';
    const holds = (a, b) => a.left - 3 <= b.left && a.top - 3 <= b.top && a.right + 3 >= b.right && a.bottom + 3 >= b.bottom;
    const keep = it => {
      const passive = PASSIVE.has(it.role);
      if (it.label && !it.label.startsWith('icon')) for (let j = items.length - 1; j >= Math.max(0, items.length - 4); j--) {
        const o = items[j]; if (o.label !== it.label) continue;
        const dx = Math.max(o.r.left, it.r.left) - Math.min(o.r.right, it.r.right), dy = Math.max(o.r.top, it.r.top) - Math.min(o.r.bottom, it.r.bottom);
        if (!((it.link && it.link === o.link) || holds(o.r, it.r) || holds(it.r, o.r) || (passive !== PASSIVE.has(o.role) && (Math.abs(o.y - it.y) < 8 || (dy < 16 && dx < 60))))) continue;
        if (!passive && PASSIVE.has(o.role)) { items[j] = it; chains[j] = [...chain]; }
        return;
      }
      if (it.role === 'text' && items.slice(-3).some(o => o.label.length > it.label.length && (it.label.length > 2 || !PASSIVE.has(o.role)) && o.label.includes(it.label) && holds(o.r, it.r))) return;
      const p = items.at(-1);
      if (it.role === 'text') {                                                                                       // "52" "°", "Humidity" ":" "50%"
        if (p?.role === 'text' && p.label.length + it.label.length < 90 && !(/\p{L}/u.test(p.label) && /\p{L}/u.test(it.label))) {
          const gap = Math.max(p.r.left, it.r.left) - Math.min(p.r.right, it.r.right), tall = Math.max(p.r.height, it.r.height);
          if (Math.abs((p.r.top + p.r.bottom - it.r.top - it.r.bottom) / 2) < tall / 2 && gap > -3 && gap < Math.max(6, tall * 0.3)) {
            const left = Math.min(p.r.left, it.r.left), right = Math.max(p.r.right, it.r.right), top = Math.min(p.r.top, it.r.top), bottom = Math.max(p.r.bottom, it.r.bottom);
            Object.assign(p, { label: p.label + (gap > 1.5 ? ' ' : '') + it.label, r: { left, right, top, bottom, width: right - left, height: bottom - top }, x: (left + right) / 2, y: (top + bottom) / 2 }); return;
          }
        }
        if (/^[ |()[\]·•›»/:,;–—-]+$/.test(it.label)) return;
      }
      if (/^(input|search|textarea|combo)$/.test(it.role) && it.label && p && !p.label && /^(input|search|textarea|combo)$/.test(p.role) && holds(p.r, it.r)) { items[items.length - 1] = it; chains[items.length - 1] = [...chain]; return; }
      items.push(it); chains.push([...chain]);
    };
    const add = (what, r, el) => {
      if (what.role === 'img' && !what.label && r.width >= 48 && r.height >= 48) what.label = `photo ${Math.round(r.width)}x${Math.round(r.height)}`;
      if (what.role === 'busy' || what.role === 'text' && what.label.length < 24 && /^(loading|جاري التحميل|يتم التحميل)/i.test(what.label)) busy = true;
      if (r.width >= 2 && r.height >= 2 && where(r) === side && what.label !== '') keep({ ...what, r, x: r.left + r.width / 2, y: r.top + r.height / 2, el, uid: uid(el) });
    };
    const moved = (r, x, y) => ({ left: r.left + x, right: r.right + x, top: r.top + y, bottom: r.bottom + y, width: r.width, height: r.height });
    const walk = (parent, x, y) => {
      for (const n of parent.childNodes) {
        if (n.nodeType === 3 && n.data.trim()) { const g = document.createRange(); g.selectNodeContents(n); add({ role: 'text', label: clean(n.data), value: '', marks: [], link: null }, moved(g.getBoundingClientRect(), x, y), n); continue; }
        if (n.nodeType !== 1 || /^(SCRIPT|STYLE|TEMPLATE|svg)$/.test(n.tagName) || n.getAttribute('aria-hidden') === 'true') continue;
        if (n.getAttribute('aria-busy') === 'true') busy = true;
        const s = getComputedStyle(n); if (s.display === 'none' || s.visibility === 'hidden') continue;
        const box = spans.length, r = moved(n.getBoundingClientRect(), x, y), it = read(n);
        // Safari leaves out boxes that say nothing: a card of <div>s is a flat list there. Only one with text or buttons in a line of its own stays.
        const inline = c => c.nodeType === 3 ? c.data.trim() : c.nodeType === 1 && getComputedStyle(c).display.startsWith('inline');
        const plain = /^(DIV|SPAN|SECTION)$/.test(n.tagName) && !['role', 'aria-label', 'aria-labelledby'].some(k => n.hasAttribute(k)) && !n.onclick && !(/^(block|inline-block|flow-root)$/.test(s.display) && [...n.childNodes].some(inline));
        spans.push([items.length, 0]); if (!plain) chain.push(box);
        if (it) add(it, r, n);
        if (/dialog/.test(n.getAttribute('role') || '') || n.tagName === 'DIALOG') dialog = box;
        if (n.tagName === 'IFRAME') { try { walk(n.contentDocument.body, x + r.left, y + r.top); } catch { /* another site */ } } else if (!it || !LEAF.has(it.role)) { if (n.shadowRoot) walk(n.shadowRoot, x, y); walk(n, x, y); }
        if (!plain) chain.pop(); spans[box][1] = items.length;
      }
    };
    walk(document.body, 0, 0);
    // look-alikes get the name of the row or card they are in
    const same = {}, count = {}; for (const it of items) if (['text', 'h', 'link'].includes(it.role)) count[it.label] = (count[it.label] || 0) + 1;
    items.forEach((it, i) => { if (!PASSIVE.has(it.role)) (same[it.role + it.label] ||= []).push(i); });
    const place = (i, all) => {
      let texts = '';
      for (const b of [...chains[i]].reverse()) {
        const [from, to] = spans[b]; if (to - from > 60 || all.some(k => k !== i && k >= from && k < to)) break;
        const near = items.slice(from, to).filter((o, k) => from + k !== i && o.label.length > 1 && o.label !== items[i].label && !o.label.startsWith('icon'));
        const h = near.find(o => o.role === 'h') || near.find(o => o.role === 'link' && /^\p{L}/u.test(o.label)); if (h) return h.label.slice(0, 40);
        const t = near.filter(o => o.role === 'text').map(o => o.label), first = t[0] || near[0]?.label;
        if (!texts && first) texts = first.length <= 12 && t.length > 1 ? first + ' ' + t[1] : first;
      }
      if (/\p{L}/u.test(texts)) return texts.slice(0, 40);
      const icon = /^(icon.*)?$/.test(items[i].label), before = [], back = icon ? 6 : i === all[0] ? Math.min(25, ...all.slice(1).map((k, n) => k - all[n])) - 1 : 25;
      for (let j = i - 1; j >= Math.max(0, i - back) && !all.includes(j); j--) if (['text', 'h', 'link'].includes(items[j].role) && items[j].label.length > 1) before.push(items[j]);
      const letters = l => (l.match(/\p{L}/gu) || []).length, size = o => Math.sqrt(o.r.width * o.r.height / o.label.length);
      const told = icon ? [] : before.filter(o => /^\p{L}/u.test(o.label) && letters(o.label) > (o.label.match(/\p{N}/gu) || []).length && count[o.label] - before.filter(b => b.label === o.label).length < Math.min(2, all.length - 1));
      const links = told.filter(o => o.role === 'link'), lines = links.filter(o => o.r.height < 80), tallest = Math.max(0, ...lines.map(o => o.r.height)), headed = all.slice(1).filter((k, n) => items.slice(all[n], k).some(o => o.role === 'h' && /\p{L}/u.test(o.label))).length * 2 >= all.length - 1;
      const title = headed && told.find(o => o.role === 'h') || lines.find(o => o.r.height > tallest - 2) || links[0] || told.filter(o => o.role === 'text').sort((a, b) => size(b) - size(a))[0];
      return (title || before.find(o => /\p{L}/u.test(o.label)) || before[0])?.label.slice(0, 40) || texts;
    };
    for (const g of Object.values(same)) if (g.length > 1 || ['', 'icon'].includes(items[g[0]].label)) { const p = g.map(i => place(i, g)); if (g.length === 1 || new Set(p).size > 1) g.forEach((i, k) => { items[i].place = p[k]; }); }
    for (const it of items) it.name = `${it.role} "${it.label}"` + (it.value ? ` = "${it.value}"` : '') + (it.place ? ` in "${it.place}"` : '') + it.marks.map(m => ` [${m}]`).join('');
    const inside = dialog === null ? [] : items.slice(...spans[dialog]);
    const under = (a, b) => b.role === 'text' && b.r.left < a.r.right && b.r.right > a.r.left && (b.r.top - a.r.bottom > -4 && b.r.top - a.r.bottom < 40 || a.r.top - b.r.bottom > -4 && a.r.top - b.r.bottom < 70);
    for (const it of items) if (/^photo \d+x\d+$/.test(it.label)) { const c = items.filter(o => under(it, o)).sort((a, b) => Math.abs(a.y - it.y) - Math.abs(b.y - it.y))[0]; if (c) { it.label += ' · ' + c.label.slice(0, 40); it.name = `img "${it.label}"`; } }
    return { items, spans, chains, busy, inDialog: dialog === null ? [0, 0] : spans[dialog], said: inside.filter(o => o.role === 'h' || o.role === 'text').map(o => o.label).join(' '), dialog: (inside.find(o => o.role === 'h') || inside.find(o => o.role === 'text') || inside[0])?.label };
  };

  /// Walker.homes: «Orbit Mouse» isn't the Orbit Mouse Pro
  const homesOf = (m, near) => {
    const letters = s => (s || '').toLowerCase().replace(/\P{L}/gu, ''), name = letters(near), fits = m.items.flatMap((it, i) => low(it.label).includes(low(near)) || low(it.place).includes(low(near)) ? [i] : []);
    const exact = name ? fits.filter(i => letters(m.items[i].label) === name || letters(m.items[i].place) === name) : []; return exact.length ? exact : fits;
  };
  const pick = (m, label, near) => {
    const w = low(label), rank = it => { const l = low(it.label), r = l === w || l === 'icon:' + w || low(`${it.label}=${it.value}`) === w ? 0 : l.startsWith(w) ? 2 : l.includes(w) ? 4 : null; return r === null ? null : r + (PASSIVE.has(it.role) ? 1 : 0); };
    const ranked = m.items.map((it, i) => [i, rank(it)]).filter(x => x[1] !== null); if (!ranked.length) return null;
    const best = Math.min(...ranked.map(x => x[1]));
    if (!near) return m.items[ranked.find(x => x[1] === best)[0]];
    const homes = homesOf(m, near); if (!homes.length) return null;
    const far = i => { if (homes.includes(i)) return 0; for (const b of [...m.chains[i]].reverse()) { const [f, t] = m.spans[b]; if (homes.some(h => h >= f && h < t)) return t - f; } return 1e9; };
    const close = ranked.filter(x => x[1] - best < 2).map(x => x[0]).filter(i => !homes.includes(i) || low(m.items[i].place).includes(low(near)));
    close.sort((a, b) => far(a) - far(b) || Math.abs(a - homes[0]) - Math.abs(b - homes[0]));
    return close.length ? m.items[close[0]] : null;
  };
  /// Agent.resolve: several icons or photos without a name, and no telling which
  const nameless = (it, near) => {
    const same = now.items.filter(o => o.role === it.role && o.label === it.label);
    if (it.label !== 'icon' && !it.label.startsWith('photo ') || same.length < 2 || near && homesOf(now, near).filter(i => same.includes(now.items[i])).length === 1) return null;
    return `${same.length} ${it.label === 'icon' ? 'icons' : 'pictures'} here have no name: ${pictures ? 'look first, then ' : ''}call it by the id of the one you mean`;
  };
  const brief = it => ({ role: it.role, label: it.label, value: it.value, place: it.place || '', name: it.name, x: it.x, y: it.y, w: it.r.width, h: it.r.height, uid: it.uid });

  return {
    look() {
      now = collect('here');
      const names = side => { const l = collect(side).items, c = l.filter(o => !PASSIVE.has(o.role) || o.role === 'h').filter(o => o.label && o.label !== 'icon').map(o => o.name); const next = c.slice(24).find(n => goesOn.test(n)); return c.length ? [...c.slice(0, 24), ...(next ? ['…', next] : [])].join(', ') + (c.length > 24 ? ', …' : '') : l.length ? 'only text' : ''; };
      const f = document.activeElement;
      return { title: document.title, url: location.href, dialog: now.dialog, said: now.said, inDialog: now.inDialog, busy: now.busy, focus: now.items.findIndex(o => o.el === f) + 1, items: now.items.map(brief), above: names('above'), below: names('below') };
    },
    /// Agent.resolve: the element a call means, or why there is none
    resolve({ id, label, near, seen }) {
      now ||= collect('here'); const byId = now.items[id - 1], w = low(label);
      if (!w) return byId ? this.take(byId) : { error: `no element ${id || 0} on the current screen` };
      const fits = byId && (!byId.label || byId.label === 'icon' || (seen && byId.label.startsWith('photo ')) || low(byId.label).includes(w) || w.includes(low(byId.label)));
      const anywhere = () => ['above', 'below'].map(s => pick(collect(s), label, near)).find(Boolean);
      if (near) {
        if (fits && (!byId.place || low(byId.place).includes(low(near)))) return this.take(byId);
        const here = pick(now, label, near), why = here && nameless(here, near); if (why) return { error: why };
        const it = here || anywhere(); return it ? this.take(it) : { error: `no «${w}» next to «${near}» on this page` };
      }
      if (fits) return this.take(byId);
      const it = pick(now, label);
      if (it) { const twins = now.items.filter(o => o.role === it.role && o.label === it.label && o.place), why = nameless(it); if (why) return { error: why }; return twins.length > 1 ? { error: `${twins.length} elements are called «${it.label}»: say which one with near, e.g. near="${twins[0].place}"` } : this.take(it); }
      const off = anywhere(); if (off) return this.take(off);
      const words = w.split(' ').filter(x => x.length > 2), close = now.items.filter(o => !PASSIVE.has(o.role) && words.some(x => low(o.label).includes(x))).slice(0, 4).map(o => o.name);
      return { error: `nothing is called «${w}» on this page` + (close.length ? '. Close to it: ' + close.join(', ') : '') };
    },
    take(it) {      // scroll it into view, remember it for the hand
      const i = now.items.indexOf(it), dialog = i >= now.inDialog[0] && i < now.inDialog[1] ? { heading: now.dialog, said: now.said } : null;
      this.el = it.el; const e = it.el.nodeType === 3 ? it.el.parentElement : it.el;
      if (it.y < 4 || it.y > innerHeight - 4) { e.scrollIntoView({ block: 'center' }); const r = e.getBoundingClientRect(); it = { ...it, x: r.left + r.width / 2, y: r.top + r.height / 2 }; }
      return { ...brief(it), dialog };
    },
    /// Actions.set for lists, sliders and dates; null for an ordinary field
    set(text, clear) {
      const e = this.el, say = () => e.dispatchEvent(new Event('change', { bubbles: true }));
      if (e.tagName === 'SELECT') {
        const o = [...e.options].find(x => low(x.textContent) === low(text)) || [...e.options].find(x => low(x.textContent).startsWith(low(text))) || [...e.options].find(x => low(x.textContent).includes(low(text)));
        if (!o) return { error: `no option «${text}». The options are: ${[...e.options].map(x => x.textContent).join(', ')}` };
        e.value = o.value; e.dispatchEvent(new Event('input', { bubbles: true })); say(); return { result: `chose “${o.textContent}”` };
      }
      const lo = +(e.min || e.getAttribute('aria-valuemin') || 0), hi = +(e.max || e.getAttribute('aria-valuemax') || 100);
      if (e.type === 'range' || e.getAttribute('role') === 'slider') {
        const p = text.trim().split(':').map(Number), n = p.length > 1 ? p.reduce((a, b) => a * 60 + b, 0) : text.includes('%') ? lo + (hi - lo) * parseFloat(text) / 100 : parseFloat(text);
        if (Number.isNaN(n)) return { error: `not a number: ${text}. It goes from ${lo} to ${hi}` };
        if (e.type === 'range') { e.value = n; say(); return { result: `set to ${e.value}` }; }
        const r = e.getBoundingClientRect(); e.dispatchEvent(new MouseEvent('click', { bubbles: true, clientX: r.left + r.width * (n - lo) / (hi - lo) })); return { result: `set to ${text}` };
      }
      if (e.type === 'date') { if (!/^\d{4}-\d\d-\d\d$/.test(text.trim())) return { error: 'write a date as YYYY-MM-DD and a time as HH:MM' }; e.value = text.trim(); say(); return { result: `set to ${text}` }; }
      e.focus(); if (e.tagName === 'INPUT') e.select?.(); else if (e.select) clear ? e.select() : e.setSelectionRange(1e9, 1e9); else { const s = getSelection(); s.selectAllChildren(e); if (!clear) s.collapseToEnd(); }
      return null;
    },
    holds() { return this.el.value ?? this.el.innerText ?? ''; },
    read() { return document.body.innerText.replace(/\n{2,}/g, '\n').slice(0, 24000); },
    scroll(d) { const page = innerHeight * 0.85; scrollTo(0, d === 'top' ? 0 : d === 'bottom' ? 1e7 : scrollY + (d === 'up' ? -page : page)); return Math.round(100 * scrollY / Math.max(1, document.documentElement.scrollHeight - innerHeight)); },
    show(text) {
      const w = document.createTreeWalker(document.body, 4); let hidden, seen;
      for (let n; (n = w.nextNode());) { const p = n.parentElement; if (!low(n.data).includes(low(text)) || /SCRIPT|STYLE/.test(p.tagName)) continue; const r = p.getBoundingClientRect(); if (r.height) { if (r.top > innerHeight || r.bottom < 0) hidden ||= p; else seen ||= p; } }
      (hidden || seen)?.scrollIntoView({ block: 'center' }); return !!(hidden || seen);
    },
  };
}

// ---------------------------------------------------------------- the browser around the page

const CHROME = ['btn "close window"', 'btn "full screen"', 'btn "minimize window"', 'btn "show sidebar"', 'menu "Tab Group picker"', 'btn "Go back"', 'btn "Go forward"', 'btn "Page Menu"', 'btn "Add page to Reading List"'];
const MENUS = ['Apple', 'Safari', 'File', 'Edit', 'View', 'History', 'Bookmarks', 'Window', 'Help'];

class World {
  constructor(ctx) { this.ctx = ctx; }
  get page() { const p = this.ctx.pages(); return this.front && p.includes(this.front) ? this.front : p[p.length - 1]; }
  watch(page) { page.on('dialog', d => { this.alert = d; }); this.front = page; }

  async look() {
    if (this.alert) {
      const items = [['text', this.alert.message()], ['btn', 'Cancel'], ['btn', 'OK']].map(([role, label], i) => ({ role, label, value: '', place: '', name: `${role} "${label}"`, x: 500, y: 200 + 40 * i, uid: 'alert' + i }));
      return this.map = this.print({ title: 'localhost', url: this.map?.url || BASE, dialog: this.alert.message(), items, above: '', below: '' });
    }
    if (this.blank) return this.map = this.print({ title: 'Start Page', url: '', items: [], above: '', below: '' });
    for (let i = 0; ; i++) {
      try { return this.map = this.print(await this.page.evaluate(() => __mousify.look())); } catch (e) { if (i > 40) throw e; await pause(100); }      // between two pages
    }
  }
  print(m) {
    const tabs = this.ctx.pages().filter(p => p !== this.page).map(() => 'tab "Start Page"').concat(`tab "${m.title}" [selected]`);
    const extra = [...CHROME, `input "smart search field" = "${m.url.replace('http://', '').slice(0, 70)}"`, 'btn "Reload this page"', 'btn "Share"', 'btn "New Tab"', 'btn "Tab Overview"', ...tabs, ...MENUS.map(t => `mbar "${t}"`)];
    m.lines = m.items.map((it, i) => `${i + 1} ${it.name} @${Math.round(it.x)},${Math.round(it.y + 122)}`).concat(extra.map((t, i) => `${m.items.length + i + 1} ${t} @${30 + i * 40},57`));
    m.gist = `${m.url} ${m.items.map(i => i.name).join('|')}`;
    m.text = `SCREEN app=Safari window="${m.title}"${m.url ? ' url=' + m.url : ''}${m.busy ? ' (still loading)' : ''}${m.dialog ? ` dialog="${m.dialog.slice(0, 60)}"` : ''}${m.focus ? ' focus=' + m.focus : ''}\n${m.lines.join('\n')}`;
    m.glance = (m.above ? '\nABOVE (scrolled away): ' + m.above : '') + (m.below ? '\nBELOW (scrolled away): ' + m.below : '');
    return m;
  }

  /// Look.swift. `area` as it looks now (`trim`: without its empty margins); or, without one, a sheet with only the `plain` items, cut out and enlarged, each under its id
  async snap(area, plain, about, trim, most = 1) {
    const shot = (await this.page.screenshot({ type: 'png' })).toString('base64'); this.easel ||= await (await browser.newContext()).newPage();
    const [jpeg, dots, part] = await this.easel.evaluate(async ({ shot, plain, area, trim, most }) => {
      const img = await createImageBitmap(await (await fetch('data:image/png;base64,' + shot)).blob()), c = document.createElement('canvas'), g = c.getContext('2d');
      if (trim) {
        const w = area.w / 4 | 0, h = area.h / 4 | 0; c.width = w; c.height = h; g.drawImage(img, area.x, area.y, area.w, area.h, 0, 0, w, h);
        const d = g.getImageData(0, 0, w, h).data, on = []; for (let i = 0; i < w * h; i++) if ([0, 1, 2].some(k => Math.abs(d[4 * i + k] - d[k]) > 12)) on.push([i % w, i / w | 0]);
        const [xs, ys] = [0, 1].map(k => on.map(p => p[k])), low = l => l.reduce((a, b) => Math.min(a, b)), high = l => l.reduce((a, b) => Math.max(a, b));
        if (on.length) { const x = Math.max(0, 4 * low(xs) - 12), y = Math.max(0, 4 * low(ys) - 12); area = { x: area.x + x, y: area.y + y, w: Math.min(area.w, 4 * high(xs) + 16) - x, h: Math.min(area.h, 4 * high(ys) + 16) - y }; }
      }
      if (area) { const k = Math.min(most, 768 / area.w); c.width = area.w * k; c.height = area.h * k; g.drawImage(img, area.x, area.y, area.w, area.h, 0, 0, c.width, c.height); } else {
        let x = 6, y = 0, row = 0; const at = [];
        for (const t of plain.slice(0, 40)) { const k = t.big ? Math.min(1, 230 / t.w, 150 / t.h) : Math.min(3, 60 / t.h, 200 / t.w), w = t.w * k, h = t.h * k; if (x + w > 760) { x = 6; y += row; row = 0; } at.push({ ...t, X: x, Y: y + 22, W: w, H: h }); x += Math.max(w, 36) + 12; row = Math.max(row, h + 30); }
        c.width = Math.max(...at.map(t => t.X + Math.max(t.W, 36))) + 6; c.height = y + row; g.fillStyle = '#fff'; g.fillRect(0, 0, c.width, c.height);
        for (const t of at) { g.fillStyle = '#ffe400'; g.fillRect(t.X, t.Y - 20, 8 + 10 * String(t.id).length, 18); g.fillStyle = '#000'; g.font = 'bold 15px Helvetica, Arial'; g.fillText(t.id, t.X + 4, t.Y - 6); g.drawImage(img, t.x, t.y, t.w, t.h, t.X, t.Y, t.W, t.H); }
      }
      const s = document.createElement('canvas'); s.width = 160; s.height = Math.max(1, 160 * c.height / c.width | 0); const q = s.getContext('2d'); q.drawImage(c, 0, 0, s.width, s.height);
      return [c.toDataURL('image/jpeg', 0.6).split(',')[1], [...q.getImageData(0, 0, s.width, s.height).data].filter((_, i) => i % 4 === 1), area];
    }, { shot, plain, area, trim, most });
    return { jpeg, dots, area: part, about };
  }
  box(l, dx = 24, dy = 16) { const x = Math.max(0, Math.min(...l.map(i => i.x - i.w / 2)) - dx), y = Math.max(0, Math.min(...l.map(i => i.y - i.h / 2)) - dy); return { x, y, w: Math.min(WIDE, Math.max(...l.map(i => i.x + i.w / 2)) + dx) - x, h: Math.min(HIGH, Math.max(...l.map(i => i.y + i.h / 2)) + dy) - y }; }
  /// The item at a place of the picture `area`: what has an id is clicked by it.
  at({ x, y }, area) {
    const X = area.x + x / 1000 * area.w, Y = area.y + y / 1000 * area.h, far = i => Math.hypot(i.x - X, i.y - Y);
    return this.map.items.filter(i => !/^(text|img|h|row|cell|busy)$/.test(i.role) && Math.max(i.w, i.h) < 200 && Math.abs(i.x - X) < i.w / 2 + 8 && Math.abs(i.y - Y) < i.h / 2 + 8).sort((a, b) => far(a) - far(b))[0];
  }
  around(it, about) { return it.w < 80 && it.h < 80 ? this.snap(this.box([it], 110, 50), [], about) : this.snap(this.box([it]), [], about); }
  async picture(id, whole) {
    const all = this.map.items, one = all[id - 1]; if (id && !one) return [{ error: `no element ${id} on the current screen` }, 0];
    const plain = whole || one ? [] : all.filter(i => i.label === 'icon' || i.label.startsWith('photo ')).map(i => ({ id: all.indexOf(i) + 1, x: i.x - i.w / 2, y: i.y - i.h / 2, w: i.w, h: i.h, big: i.label !== 'icon' }));
    const p = this.seen = one ? await this.around(one, `a picture of ${one.name}`) : plain.length ? await this.snap(null, plain, 'a sheet with everything on screen that has no name, each under its id')
      : await this.snap({ x: 0, y: 0, w: WIDE, h: HIGH }, [], 'a picture of the page', true);
    p.uid = one?.uid; if (env.BRAIN_KEEP) writeFileSync(`${env.BRAIN_KEEP}/${Date.now()}.jpg`, Buffer.from(p.jpeg, 'base64'));
    return [{ result: p.about, picture: p.jpeg }, 0];
  }
  /// Look.closer: the part of the last picture around a place on it, enlarged, and how a place on that is written on the whole picture
  async closer(at) {
    const a = this.seen.area; if (Math.max(a.w, a.h) <= 600) return null;
    const w = Math.min(480, a.w), h = Math.min(320, a.h), x = Math.max(a.x, Math.min(a.x + a.w - w, a.x + at.x / 1000 * a.w - w / 2)), y = Math.max(a.y, Math.min(a.y + a.h - h, a.y + at.y / 1000 * a.h - h / 2));
    const p = await this.snap({ x, y, w, h }, [], 'a part of the page, enlarged', false, 2);
    return [{ result: p.about, picture: p.jpeg }, q => ({ x: Math.round((x - a.x + q.x / 1000 * w) / a.w * 1000), y: Math.round((y - a.y + q.y / 1000 * h) / a.h * 1000) })];
  }
  /// Look.pair: before and after a click, side by side
  async pair(a, b, it) {
    const jpeg = await this.easel.evaluate(async ({ pics, area, it }) => {
      const small = it && Math.max(it.w, it.h) < 80, X = small ? Math.max(area.x, it.x - it.w / 2 - 10) : area.x, Y = small ? Math.max(area.y, it.y - it.h / 2 - 10) : area.y, W = small ? it.w + 20 : area.w, H = small ? it.h + 20 : area.h;
      const k = Math.min(4, 374 / W, 240 / H), c = document.createElement('canvas'), g = c.getContext('2d'), room = Math.max(W * k, 74); c.width = 2 * room + 24; c.height = H * k + 30; g.fillStyle = '#fff'; g.fillRect(0, 0, c.width, c.height);
      for (const [n, pic] of pics.entries()) { const img = await createImageBitmap(await (await fetch('data:image/jpeg;base64,' + pic)).blob()), s = img.width / area.w, x = 6 + n * (room + 12), tag = ['before', 'after'][n]; g.fillStyle = '#ffe400'; g.fillRect(x, 2, 14 + 9 * tag.length, 18); g.fillStyle = '#000'; g.font = 'bold 15px Helvetica, Arial'; g.fillText(tag, x + 4, 16); g.drawImage(img, (X - area.x) * s, (Y - area.y) * s, W * s, H * s, x, 22, W * k, H * k); }
      return c.toDataURL('image/jpeg', 0.6).split(',')[1];
    }, { pics: [a.jpeg, b.jpeg], area: a.area, it });
    if (env.BRAIN_KEEP) writeFileSync(`${env.BRAIN_KEEP}/${Date.now()}-pair.jpg`, Buffer.from(jpeg, 'base64'));
    return { result: 'the same place before and after a click', picture: jpeg };
  }
  /// Agent.newLook: what was clicked, when it looks different now
  async newLook() {
    const b = this.before; if (!b || this.alert) return null;
    const now = await this.snap(b.area, [], 'the same part of the screen, after your click'); return b.dots.filter((d, i) => Math.abs(d - now.dots[i]) > 14).length >= 3 ? { ...now, uid: b.uid } : null;
  }

  async hand(at, { double, right }) {
    const press = this.page.mouse.click(at.x, at.y, { clickCount: double ? 2 : 1, button: right ? 'right' : 'left' });
    await Promise.race([press.catch(() => {}), pause(600)]);                       // a browser dialog holds the click until it is answered
  }

  /// Agent.hasDraft
  draft() { return this.map.items.some(i => i.value && (i.role === 'textarea' || SAFE.composes(i.label))); }
  /// Agent.perform for everything that is not answer, ask or done: [response, how long to let the page settle]
  async act(name, a, gate, several = () => null, see = null) {
    const page = this.page, js = (f, x) => page.evaluate(f, x);
    if (this.alert && name === 'click') {
      const yes = /^ok$/i.test(a.label || '') || this.map.items[a.id - 1]?.label === 'OK', d = this.alert; this.alert = null; await (yes ? d.accept() : d.dismiss()); return [{ result: `pressed btn "${yes ? 'OK' : 'Cancel'}"` }, 1];
    }
    if (this.blank && ['click', 'read_page', 'scroll', 'scroll_to', 'drag'].includes(name)) return [{ error: 'this is an empty tab' }, 0];
    switch (name) {
      case 'look': return this.picture(+a.id || 0, a.page);
      case 'click': {
        const drawn = LIVE && PICTURES && a.x === undefined && a.label && !this.map.items.some(i => i.label.toLowerCase().includes(a.label.toLowerCase())), pic = this.map.items[a.id - 1];      // Agent.drawnPlace
        if (drawn && (pic ? pic.role === 'img' && !/^photo/.test(a.label) : !a.id && this.seen?.area && (await js(x => __mousify.resolve(x), { label: a.label })).error)) {
          const [p] = await this.picture(a.id, !pic), { at } = await see(p, `Where is «${a.label}»?`); if (at) a = { ...a, x: at.x, y: at.y };
        }
        if (a.x !== undefined && a.y !== undefined) {      // a place on the picture: a seat, a pin on a map
          const on = this.map.items[a.id - 1], p = this.seen, r = p?.area && (!on || !p.uid || p.uid === on.uid) ? p.area : on && { x: on.x - on.w / 2, y: on.y - on.h / 2, w: on.w, h: on.h };
          if (!r) return [{ error: p && !p.area ? 'that was a sheet of cut-outs: click by the number above the one you want, as id, without x and y' : 'x and y are a place on the picture you looked at last: call look with an id or page=true first' }, 0];
          if (!gate(SAFE.name(a.label || ''))) return [{ declined: true }, 0];
          this.before = await this.snap(r, [], ''); await this.hand({ x: r.x + a.x / 1000 * r.w, y: r.y + a.y / 1000 * r.h }, a); return [{ result: `clicked at ${a.x},${a.y}` }, 1];
        }
        const it = await js(x => __mousify.resolve(x), { ...a, seen: !!this.seen }); if (it.error) return [it, 0];
        const fits = several(it); if (fits) return [fits, 0];
        if (!gate(a.right ? 0 : SAFE.click(it.label.startsWith('icon') ? `${it.label} ${a.label || ''}` : it.label, { role: it.role, dialog: it.dialog?.said, draft: this.draft() }))) return [{ declined: true }, 0];
        this.last = it; if (PICTURES && ['btn', 'img'].includes(it.role)) this.before = await this.around(it, '');
        await this.hand(it, a);
        return [{ result: `${a.double ? 'double-clicked' : a.right ? 'opened menu' : 'pressed'} ${it.name}` }, it.role === 'link' || a.double ? 2 : 1];
      }
      case 'type_text': {
        const text = String(a.text ?? '');
        if (!a.id && !a.label && !this.blank) {
          const fields = this.map.items.filter(i => /^(input|textarea|combo)$/.test(i.role) && !i.name.includes('[disabled]')), takes = await js(() => { const e = document.activeElement; return !!e && (/^(INPUT|TEXTAREA|SELECT|IFRAME)$/.test(e.tagName) || e.isContentEditable); });
          if (!takes && fields.length > 1) return [{ error: 'no field has the focus, so the text would go nowhere. Say which one with label: ' + fields.slice(0, 5).map(i => `«${i.label}»`).join(', ') }, 0];
          if (!takes && fields.length) a = { ...a, label: fields[0].label };
          else if (a.replace && /^(input|textarea|combo)$/.test(this.map.items[this.map.focus - 1]?.role)) a = { ...a, id: this.map.focus };
        }
        if (a.id || a.label) {
          let it = await js(x => __mousify.resolve(x), a); if (it.error) return [it, 0];
          if (/^(btn|link|check|radio|menu|tab|mitem|toggle)$/.test(it.role)) {
            const fields = this.map.items.filter(i => /^(input|search|textarea|combo)$/.test(i.role) && i.label.toLowerCase().includes(it.label.toLowerCase())); if (fields.length !== 1) return [{ error: `${it.name} takes no text: click it first, then choose or type in what opens` }, 0];
            it = await js(x => __mousify.resolve(x), { label: fields[0].label }); if (it.error) return [it, 0];
          } else if (/^(text|h)$/.test(it.role)) {                                                                   // a caption: its field stands beside or below it
            const gap = o => Math.max(0, Math.abs(o.x - it.x) - (o.w + it.w) / 2) + Math.max(0, Math.abs(o.y - it.y) - (o.h + it.h) / 2);
            const next = this.map.items.filter(o => !/^(text|img|h|row|cell|busy)$/.test(o.role) && o.y + o.h / 2 > it.y - it.h / 2 + 4 && gap(o) < 60).sort((p, q) => gap(p) - gap(q))[0], field = next && /^(input|textarea|search|combo|select|slider|date|password)$/.test(next.role);
            if (!field || next.label && !alike(next.label, it.label) && !alike(next.place, it.label))
              return [{ error: `${it.name} is only a caption and takes no text.${next ? ` Next to it is ${this.map.items.indexOf(next) + 1} ${next.name}: ${field ? 'type there, if that is the right one' : 'click that first, then choose or type in what opens'}` : ''}` }, 0];
            it = await js(x => __mousify.resolve(x), { id: this.map.items.indexOf(next) + 1, label: next.label }); if (it.error) return [it, 0];
          }
          if (it.role === 'password' || SAFE.secret(it.label)) return [{ error: 'this looks like a password/code field: ask the user to type it' }, 0];
          if (!gate(a.submit ? SAFE.enter(it.label, it.dialog?.heading, it.dialog?.said) : 0)) return [{ declined: true }, 0];
          this.last = it; const set = await js(([t, clear]) => __mousify.set(t, clear), [text, !!a.replace]); if (set) return [set.result ? { result: `${set.result} in ${it.role} "${it.label}"` } : set, 1];
        } else if (this.blank) { if (!a.submit) return [{ result: 'typed into focused field' }, 1]; return this.go(text); }
        if (text || !(a.id || a.label)) await page.keyboard.insertText(text); else await page.keyboard.press('Backspace');
        const holds = a.id || a.label ? await js(() => __mousify.holds()).catch(() => text) : text;
        if (a.submit) await page.keyboard.press('Enter');
        return [{ result: `typed into ${this.last && (a.id || a.label) ? `${this.last.role} "${this.last.label}"` : 'focused field'}${a.submit ? ' + Enter' : ''}`, ...(holds.endsWith(text) ? {} : { field_shows: holds.slice(-80) }) }, a.submit ? 2 : 1];
      }
      case 'drag': {
        const from = await js(x => __mousify.resolve(x), a), to = await js(x => __mousify.resolve(x), { id: a.to_id, label: a.to_label }); if (from.error || to.error) return [from.error ? from : to, 0];
        if (!gate(SAFE.drop(to.label, to.role))) return [{ declined: true }, 0];
        this.last = from; const m = page.mouse; await m.move(from.x, from.y); await m.down(); await m.move(to.x, to.y - 5, { steps: 8 }); await m.move(to.x, to.y, { steps: 3 }); await m.up();
        return [{ result: `dragged ${from.name} onto ${to.name}` }, 1];
      }
      case 'press_keys': {
        const m = this.map, on = m.items[m.focus - 1], inside = m.dialog && (!on || m.focus > m.inDialog?.[0] && m.focus <= m.inDialog?.[1]);
        if (!gate(SAFE.keys(String(a.combo || ''), { role: on?.role, label: on?.label, draft: this.draft(), title: inside ? m.dialog : undefined, dialog: inside ? m.said : undefined }))) return [{ declined: true }, 0];
        return this.keys(String(a.combo || '').toLowerCase().replace(/\s/g, ''));
      }
      case 'scroll': return [{ result: `scrolled ${a.direction} (${await js(d => __mousify.scroll(d), a.direction)}%)` }, 1];
      case 'scroll_to': return [await js(t => __mousify.show(t), String(a.text || '')) ? { result: `scrolled to "${a.text}"` } : { error: 'text not found on this page' }, 1];
      case 'read_page': return [{ page: await js(() => __mousify.read()) }, 0];
      case 'wait': await pause(Math.min(5, Math.max(0.3, +a.seconds || 1)) * 1000); return [{ result: `waited ${a.seconds} s` }, 1];
      case 'open_url': return this.go(String(a.url || ''));
      case 'open_app': return [{ result: `switched to ${a.name}` }, 1];
      case 'screenshot': case 'make_folder': case 'put_files': case 'send_files': return this.file(name, a, gate);
      case 'quit_app': return gate(1) ? [{ result: `quit ${a.name}` }, 1] : [{ declined: true }, 0];
      default: return [{ error: `unknown function ${name}` }, 0];
    }
  }
  /// Files.swift and Capture.swift, on a disk that is only a list. Of a screenshot it notes which parts of the page are on it (data-k).
  async file(name, a, gate) {
    const d = this.disk ||= { files: [], dirs: ['Desktop', 'Documents', 'Downloads'], shots: [], sent: '', kept: [], topic: '' }, told = '. The user was told';
    const where = s => {
      s = String(s || '').replace(/^~\//, '').replace(/^(ال)?(مستندات|وثائق)/, 'Documents').replace(/^(سطح المكتب|الديسكتوب)/, 'Desktop').replace(/^(ال)?(تنزيلات|تحميلات)/, 'Downloads');
      return !s ? d.topic || 'Desktop' : d.dirs.find(x => bare(x) === bare(s)) || d.dirs.find(x => bare(x.split('/').at(-1)) === bare(s)) || d.dirs.find(x => alike(x.split('/').at(-1), s));
    };
    const send = how => { d.sent = `${how}: ${d.kept.join(', ')}`; return how === 'copy' ? 'copied to the clipboard; paste with cmd+v' : "opened AirDrop with it. The user picks the receiver there, you can't"; };
    const others = () => { const all = d.dirs.filter(x => x.includes('/')), make = 'make_folder makes one, but only when the user wants a new folder'; return all.length ? ` There are: ${all.slice(0, 20).map(x => `«${x}»`).join(', ')}. A name can be in another language: when one of them means the same, use it. Else ask; ${make}` : ` ${make}`; };
    if (name === 'make_folder') {
      const base = where(a.in || 'Documents'); if (!base) return [{ error: `there is no folder called «${a.in}». make_folder makes one` }, 0];
      const dir = `${base}/${a.name}`, old = d.dirs.includes(dir); if (!old) d.dirs.push(dir); d.topic = dir; return [{ result: `${old ? 'chose' : 'made'} the folder «${dir}». What is saved from now on goes there${told}` }, 0];
    }
    if (name === 'send_files') {
      const names = [a.files || []].flat(); if (names.length) d.kept = d.files.filter(f => names.some(n => bare(f).includes(bare(n).replace(/\*$/, ''))));
      return d.kept.length ? [{ result: send(a.how || 'airdrop') }, 0] : [{ error: 'there is nothing saved a moment ago: say which files' }, 0];
    }
    if (/^\/|\/\.|^~\/(\.|Library)/.test(a.folder || '')) return [{ error: `«${a.folder}» is outside the user's own folders` }, 0];
    const dir = where(a.folder); if (!dir) return [{ error: `there is no folder called «${a.folder}» in Documents, on the Desktop, in Downloads or in the home folder.${others()}` }, 0];
    if (name === 'put_files') {
      const names = [a.files || []].flat(); let found = names.length || a.since ? [] : [...d.kept];
      for (const n of names.length ? names : a.since ? ['*'] : []) {
        const base = n.split('/').at(-1), r = new RegExp('^' + bare(base).replace(/[.+?^${}()|[\]\\]/g, '\\$&').replaceAll('*', '.*') + (n.includes('*') ? '$' : '')), hits = d.files.filter(f => (!a.from || f.startsWith(where(a.from) + '/')) && r.test(bare(f.split('/').at(-1))));
        if (!hits.length) return [{ error: `no file fits «${n}». The newest there: ${d.files.slice(0, 12).map(f => `«${f}»`).join(', ')}. A name can be in another language: when one or more of them can be meant, use it or ask which` }, 0];
        if (hits.length > 1 && !n.includes('*')) return [{ error: `${hits.length} files fit «${n}»: ${hits.join(', ')}. Give the whole name, or «${n}*» if all of them are meant` }, 0];
        found.push(...hits);
      }
      if (!found.length) return [{ error: 'say which files: their names, or since when' }, 0];
      if (!gate(a.copy ? 1 : 2)) return [{ declined: true }, 0];
      if (!a.copy) d.files = d.files.filter(f => !found.includes(f)); d.kept = found.map(f => `${dir}/${f.split('/').at(-1)}`); d.files.push(...d.kept); d.topic = dir;
      return [{ result: `${a.copy ? 'copied' : 'moved'} ${d.kept.length} files to «${dir}»${told}` }, 0];
    }
    const it = a.id && this.map.items[a.id - 1], text = a.part || (it && /^(text|h)$/.test(it.role) ? it.label : ''), shot = text ? await this.page.evaluate(([part, to]) => {
      const plain = s => (s || '').toLowerCase().normalize('NFD').replace(/\p{Mn}/gu, '').normalize('NFC').split(/[^\p{L}\p{N}]+/u).filter(Boolean).join(' ');
      const all = [...document.querySelectorAll('h1,h2,h3,h4,p,li,td,th,summary')].filter(e => e.offsetHeight), has = (e, w) => (' ' + plain(e.innerText)).includes(' ' + plain(w)), level = e => /^H\d$/.test(e.tagName) ? +e.tagName[1] : 0;
      const exact = all.filter(e => level(e) && plain(e.innerText) === plain(part)), words = plain(part).split(" "); let hits = exact.length ? exact : all.filter(e => has(e, part)); if (!hits.length && words.length > 6) hits = all.filter(e => has(e, words.slice(0, 5).join(" "))); if (!hits.length) return { error: `nothing on this page begins with «${part}». Copy the heading or the first words exactly from the screen or from read_page` };
      if (hits.length > 1) return { error: `${hits.length} parts of this page have «${part}» in them. Copy more of the one that is meant, or ask the user` };
      const from = all.indexOf(hits[0]); let end = from; const close = h => { const n = all.findIndex((e, i) => i > h && level(e) && level(e) <= level(all[h])); return (n < 0 ? all.length : n) - 1; };
      if (to) { end = all.findIndex((e, i) => i >= from && level(e) && plain(e.innerText) === plain(to)); end = end >= 0 ? close(end) : all.findIndex((e, i) => i >= from && has(e, to)); if (end < 0) return { error: `after «${part}» nothing says «${to}»` }; }
      else if (level(hits[0])) end = close(from);
      return { keys: all.slice(from, end + 1).map(e => e.dataset.k).filter(Boolean) };
    }, [text, a.to || '']) : { keys: [it ? it.name : a.whole || 'window'] };
    if (shot.error) return [shot, 0];
    let f = `${dir}/${a.name || 'Screenshot 2026-12-22 at 20.00.00'}.png`; for (let n = 2; d.files.includes(f); n++) f = f.replace(/( \d+)?\.png$/, ` ${n}.png`); d.files.push(f); d.kept = [f]; d.shots.push(shot.keys); if (a.folder) d.topic = dir;
    return [{ result: `saved ${text ? `«${text}»` : 'the window'} as «${f.split('/').at(-1)}» in «${dir}»${a.send ? ', ' + send(a.send) : ''}${told}` }, 0];
  }
  async go(text) {
    const t = text.trim(), web = !/\s/.test(t) && !/^(?!https?:)[a-z-]+:(?!\d)/i.test(t) && (/^https?:\/\//.test(t) || /^(localhost|127\.)/.test(t) || /\./.test(t));
    if (!web) return [{ error: 'not a web address. To search the web open https://www.google.com/search?q=words' }, 0];
    const url = /^https?:/.test(t) ? t : (/^(localhost|127\.)/.test(t) ? 'http://' : 'https://') + t;
    const page = this.blank ? this.page : await this.ctx.newPage(); this.watch(page); this.blank = false;
    if (new URL(url).hostname !== 'localhost') await page.setContent(`<title>${url}</title><h1>${new URL(url).hostname}</h1>`); else await page.goto(url.replace(/localhost:\d+/, `localhost:${env.PORT}`)).catch(() => {});
    return [{ result: `opened ${url} in Safari` }, 2];
  }
  async keys(c) {
    const page = this.page;
    if (c === 'cmd+r') await page.reload(); else if (c === 'cmd+[' || c === 'cmd+left') await page.goBack(); else if (c === 'cmd+]') await page.goForward();
    else if (c === 'cmd+t' || c === 'cmd+n') { await page.evaluate(() => Lab.put('hidden', true)); this.blank = true; } else if (c === 'cmd+l') { this.blank = true; this.away = true; }
    else if (c === 'cmd+w') { if (this.blank) this.blank = false; else { const np = await this.ctx.newPage(); this.watch(np); this.blank = true; await page.close(); } }
    else if (/^cmd\+[=+-]$|^cmd\+shift\+=$/.test(c)) await page.setViewportSize({ width: WIDE + (/-/.test(c) ? 220 : -180), height: HIGH });
    else {
      const K = { cmd: 'Meta', ctrl: 'Control', alt: 'Alt', option: 'Alt', shift: 'Shift', return: 'Enter', enter: 'Enter', escape: 'Escape', esc: 'Escape', tab: 'Tab', space: 'Space', left: 'ArrowLeft', right: 'ArrowRight', up: 'ArrowUp', down: 'ArrowDown', home: 'Home', end: 'End', pageup: 'PageUp', pagedown: 'PageDown', delete: 'Backspace', backspace: 'Backspace' };
      try { await page.keyboard.press(c.split('+').map(k => K[k] || k).join('+')); } catch { return [{ error: `unknown key ${c}` }, 0]; }
      return [{ result: `pressed ${c}` }, c === 'return' || c === 'enter' ? 2 : 1];
    }
    return [{ result: `pressed ${c}` }, 2];
  }
}

// ---------------------------------------------------------------- the brains

/// generateContent, tried again while the server is busy; `ms` = how long the answer took
async function generate(model, body, busy = () => {}) {
  for (let n = 1; ; n++) {
    const t0 = Date.now(), r = await fetch(`${HOST}/v1beta/models/${model}:generateContent`, { method: 'POST', headers: { 'Content-Type': 'application/json', ...(SCRIPTED ? {} : { 'x-goog-api-key': KEY }) }, body: JSON.stringify(body) }).catch(e => ({ ok: false, status: 0, json: async () => ({ error: { message: String(e) } }) }));
    const o = await r.json().catch(() => ({})); if (r.ok) return { ...o, ms: Date.now() - t0 };
    if (n === 6 || r.status && r.status !== 429 && r.status < 500) throw new Error(`${r.status} ${o.error?.message || ''}`.slice(0, 300));
    busy(); await pause(1500 * n);
  }
}
const wrote = o => (o.candidates?.[0]?.content?.parts || []).filter(p => p.text && !p.thought).map(p => p.text).join('');

class Brain {
  usage = { in: 0, cached: 0, out: 0, heard: 0, spoken: 0, guessed: 0 }; eyes = { looks: 0, ms: 0, in: 0, out: 0 }; ms = 0; turns = 0; again = 0; slowest = 0;
  took(d) { this.ms += d; this.turns++; this.slowest = Math.max(this.slowest, d); }
  count(u) {
    if (!u) return; const sum = l => (l || []).reduce((n, d) => n + (d.tokenCount || 0), 0), sound = l => sum((l || []).filter(d => d.modality === 'AUDIO')), n = this.usage;
    const read = sum(u.promptTokensDetails) || u.promptTokenCount || 0;      // the list by kind is billed; Live's total is up to three times as high
    n.in += read; n.cached += Math.min(read, u.cachedContentTokenCount || 0); n.out += (u.candidatesTokenCount || u.responseTokenCount || 0) + (u.thoughtsTokenCount || 0);
    n.heard += sound(u.promptTokensDetails); n.spoken += sound(u.responseTokensDetails);      // sound costs more than text
  }
  /// After a question the next word is the user's.
  async rest(responses) { this.answer(responses); }
  async settle() {}
  /// Eyes.look: the Live engine gets words instead of the picture
  async see({ result, picture }, question, sheet) {
    const o = await generate(env.BRAIN_EYES || 'gemini-3.5-flash-lite', { systemInstruction: { parts: [{ text: P.eyes }] },
      contents: [{ role: 'user', parts: [{ inlineData: { mimeType: 'image/jpeg', data: picture }, mediaResolution: { level: 'media_resolution_low' } }, { text: `${result}\nQUESTION: ${question}` }] }],
      generationConfig: { responseMimeType: 'application/json', responseSchema: P.eyesAnswer, thinkingConfig: { thinkingLevel: env.BRAIN_EYES_THINKING || 'low' } } }), u = o.usageMetadata || {}, e = this.eyes;
    e.looks++; e.ms += o.ms; e.in += u.promptTokenCount || 0; e.out += (u.candidatesTokenCount || 0) + (u.thoughtsTokenCount || 0);
    let say; try { say = JSON.parse(wrote(o)); } catch { return { error: "the picture couldn't be read: go by the text of the screen" }; }
    return { result, seen: /\p{L}/u.test(say.seen) ? say.seen : `it says ${say.seen}`, at: !sheet && say.point?.length === 2 ? { x: say.point[1], y: say.point[0] } : null };
  }
}

class Flash extends Brain {      // FlashSession: generateContent, always a function call
  contents = []; pending = []; heard = '';
  text(t) { this.pending.push({ text: t }); }
  context(t) { this.text(t); }
  /// As in the app: the screen and the sound go off together, once the user has stopped talking
  async speak(text, screen) {
    const pcm = Buffer.concat([Buffer.alloc(12800), await speech(text), Buffer.alloc(19200)]), h = Buffer.alloc(44); this.heard = ''; if (screen) this.text(screen);
    h.write('RIFF'); h.writeUInt32LE(36 + pcm.length, 4); h.write('WAVEfmt ', 8); h.writeUInt32LE(16, 16); h.writeUInt32LE(0x10001, 20); h.writeUInt32LE(16000, 24); h.writeUInt32LE(32000, 28); h.writeUInt32LE(0x100002, 32); h.write('data', 36); h.writeUInt32LE(pcm.length, 40);
    this.pending.push({ text: "The user's spoken request is in this audio:" }, { inlineData: { mimeType: 'audio/wav', data: Buffer.concat([h, pcm]).toString('base64') } });
  }
  answer(responses) { this.contents.push({ role: 'user', parts: responses.map(({ call, response: { picture, ...response } }) => ({ functionResponse: { ...(call.id ? { id: call.id } : {}), name: call.name, response, ...(picture ? { parts: [{ inlineData: { mimeType: 'image/jpeg', data: picture }, mediaResolution: { level: `media_resolution_${env.BRAIN_PICTURE || 'low'}` } }] } : {}) } })) }); }
  async next() {
    if (this.pending.length) { this.contents.push({ role: 'user', parts: this.pending }); this.pending = []; }
    const body = { systemInstruction: { parts: [{ text: P.system + P.flashNote }] }, contents: this.contents, tools: P.flashTools.map(g => ({ functionDeclarations: g.functionDeclarations.map(({ behavior, ...d }) => d) })),
      toolConfig: { functionCallingConfig: { mode: 'ANY' } }, generationConfig: { thinkingConfig: { thinkingLevel: env.BRAIN_THINKING || 'low' } } };
    const o = await generate(MODEL, body, () => this.again++), parts = o.candidates?.[0]?.content?.parts || [];
    this.took(o.ms); this.count(o.usageMetadata); this.contents.push({ role: 'model', parts });
    const calls = parts.filter(p => p.functionCall).map(p => ({ id: p.functionCall.id, name: p.functionCall.name, args: p.functionCall.args || {} })); this.heard ||= calls.map(c => c.args.heard).find(Boolean) || '';
    return { calls, said: wrote(o) };
  }
  close() {}
}

/// The words as 16 kHz speech, made once and then kept: people talk to Mousify, and the way it hears them is part of the test.
/// The voice reads out everything it gets, a wish about how to say it, too: so it gets nothing but the command.
async function speech(text) {
  if (SCRIPTED) return Buffer.from(Int16Array.from({ length: 16000 }, (_, i) => i % 80 < 40 ? 4000 : -4000).buffer);       // any sound will do
  mkdirSync(VOICE, { recursive: true }); const file = `${VOICE}/${createHash('sha1').update('only the words: ' + text).digest('hex').slice(0, 12)}.pcm`; if (existsSync(file)) return readFileSync(file);
  for (let n = 1; ; n++) {
    const o = await generate('gemini-3.8-flash-tts', { contents: [{ parts: [{ text }] }], generationConfig: { responseModalities: ['AUDIO'], speechConfig: { voiceConfig: { prebuiltVoiceConfig: { voiceName: 'Kore' } } } } });
    const d = o.candidates?.[0]?.content?.parts?.find(p => p.inlineData)?.inlineData; if (!d) throw new Error('no speech: ' + JSON.stringify(o).slice(0, 200));
    const b = Buffer.from(d.data, 'base64'), from = new Int16Array(b.buffer.slice(b.byteOffset, b.byteOffset + (b.length & ~1))), k = +(/rate=(\d+)/.exec(d.mimeType)?.[1] || 24000) / 16000;
    const to = Int16Array.from({ length: Math.floor((from.length - 1) / k) }, (_, i) => { const x = i * k, n = Math.floor(x); return from[n] + (from[n + 1] - from[n]) * (x - n); });
    if (to.length / 16000 < 3 + text.length / 6) { writeFileSync(file, Buffer.from(to.buffer)); return Buffer.from(to.buffer); }
    if (n === 3) throw new Error(`${Math.round(to.length / 16000)} s of speech for «${text}»: that is not only these words`);
  }
}

class Live extends Brain {       // LiveSession: one WebSocket per command
  queue = []; wake = null; heard = ''; owed = false;
  constructor() {
    super();
    this.open = new Promise((ok, no) => {
      const ws = this.ws = new WebSocket(`${HOST.replace('http', 'ws')}/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent`, { headers: { 'x-goog-api-key': KEY } });
      ws.binaryType = 'arraybuffer';
      ws.onopen = () => this.send({ setup: { model: 'models/' + MODEL, generationConfig: { responseModalities: ['AUDIO'], ...(env.BRAIN_THINKING ? { thinkingConfig: { thinkingLevel: env.BRAIN_THINKING.toUpperCase() } } : {}) }, systemInstruction: { parts: [{ text: P.system }] }, tools: P.tools, inputAudioTranscription: env.BRAIN_WORDS === '0' || !P.vocabulary ? {} : { customVocabulary: P.vocabulary }, outputAudioTranscription: {},
        realtimeInputConfig: { automaticActivityDetection: { silenceDurationMs: 850, prefixPaddingMs: 120 }, turnCoverage: 'TURN_INCLUDES_ONLY_ACTIVITY' }, contextWindowCompression: { triggerTokens: 20000, slidingWindow: { targetTokens: 8000 } } } });
      ws.onmessage = e => { const m = JSON.parse(typeof e.data === 'string' ? e.data : new TextDecoder().decode(e.data)); if (m.setupComplete) ok(); this.heard += m.serverContent?.inputTranscription?.text || '';
        if (m.toolCall || m.serverContent?.turnComplete || m.serverContent?.outputTranscription) { this.owed = true; this.queue.push(m); this.wake?.(); } if (m.usageMetadata) { this.owed = false; this.count(m.usageMetadata); } };
      ws.onclose = e => { this.queue.push({ closed: `${e.code} ${e.reason}` }); this.wake?.(); no(new Error(`${e.code} ${e.reason}`.slice(0, 300))); };
      ws.onerror = () => {};
    });
    this.open.catch(() => {});
  }
  send(o) { const text = JSON.stringify(o); if (o.clientContent || o.toolResponse) this.size += text.length / 3.3; if (this.ws.readyState === 1) this.ws.send(text); }
  /// A command that ends with answer or done closes its turn early, and then Live never says what it took. So it is reckoned along the way, and
  /// what Live does say takes its place: every answer is paid with all that was sent so far (322 and 222 are Google's own; measured in December 2026).
  size = 322 + P.system.length / 3.75 + JSON.stringify(P.tools).length / 6.3; sound = 222; bill = {};
  reckon(calls) {
    const wrote = JSON.stringify(calls).length / 3.3, add = { in: this.size + this.sound, heard: this.sound, out: wrote + 200, guessed: 1 }; this.size += wrote;
    for (const k in add) this.bill[k] = (this.bill[k] || 0) + add[k];
  }
  count(u) { super.count(u); this.bill = {}; }
  context(t) { this.send({ clientContent: { turns: [{ role: 'user', parts: [{ text: t }] }], turnComplete: false } }); }
  /// As in the app: the microphone stays on, and the screen follows as soon as a voice is heard.
  async speak(text, screen) {
    const a = await speech(text), quiet = Buffer.alloc(3200), mic = b => this.send({ realtimeInput: { audio: { data: b.toString('base64'), mimeType: 'audio/pcm;rate=16000' } } });
    await this.open; clearInterval(this.mic); this.heard = ''; this.sound += a.length / 32000 * 25;
    for (let i = -3; i * 3200 < a.length; i++) { mic(i < 0 ? quiet : a.subarray(i * 3200, i * 3200 + 3200)); if (i === 4 && screen) this.context(screen); await pause(95); }
    this.mic = setInterval(() => mic(quiet), 100);
  }
  parts = [];
  text(t) { this.parts.push({ text: t }); }
  answer(responses) { this.send({ toolResponse: { functionResponses: responses.map(({ call, response }) => ({ id: call.id, name: call.name, response })) } }); }
  async message(secs) {
    for (const end = Date.now() + secs * 1000; !this.queue.length;) { if (Date.now() > end) return { closed: `silent for ${secs} s` }; await Promise.race([new Promise(r => { this.wake = r; }), pause(end - Date.now() + 5)]); }
    return this.queue.shift();
  }
  async next() {
    await this.open; const t0 = Date.now(); let said = '';
    if (this.parts.length) { this.send({ clientContent: { turns: [{ role: 'user', parts: this.parts }], turnComplete: true } }); this.parts = []; }
    for (;;) {
      const m = await this.message(30); said += m.serverContent?.outputTranscription?.text || '';
      if (m.closed) throw new Error(m.closed);
      if (m.toolCall || m.serverContent?.turnComplete) {
        const calls = (m.toolCall?.functionCalls || []).map(c => ({ id: c.id, name: c.name, args: c.args || {} })); this.took(Date.now() - t0); if (calls.length) this.reckon(calls); return { calls, said };
      }
    }
  }
  async rest(responses) {
    this.answer(responses);
    for (let calls = 0; calls < 2;) {
      const m = await this.message(6); if (m.closed || m.serverContent?.turnComplete) return;
      if (m.toolCall) { calls++; this.answer(m.toolCall.functionCalls.map(call => ({ call, response: { error: "wait for the user's reply to your question before doing anything" } }))); }
    }
  }
  async settle() {
    for (let i = 0; this.owed && i < 5; i++) await pause(100);
    for (const k in this.bill) this.usage[k] += Math.round(this.bill[k]); this.bill = {};
  }
  close() { clearInterval(this.mic); this.ws.close(); }
}

// ---------------------------------------------------------------- Names.swift: does what was said fit several things?

const ARABIC = Object.fromEntries('بb پb تt ثt طt جj چj حh هh خk كk قk دd ضd ذd رr زz ظz سs صs شs غg گg فf ڤf لl مm نn وw يy'.split(' ').map(x => [x[0], x[1]]));
const LATIN = 'kh>k gh>g sh>s ch>s th>t dh>d ph>f ck>k ce>se ci>si cy>sy ge>je gi>ji gy>jy c>k q>k x>ks p>b v>f'.split(' ').map(x => x.split('>'));
const SMALL = new Set(('من عن كل بس هاد هادا هدا هاي هون هنيك هلق هلأ مين شو كم قديش كيف وين ليش مع عند عندي بدي بدك بدنا بدون تبع تبعي تبعو لسا لسه كمان كان يلي اللي انو إنو إلي إلو الي الو منو منها فيه فيها عليه عليها لهون غير بعد قبل اي ايه أيوه ايوه نعم لا تمام هذا هذه هذان هؤلاء ذلك تلك الذي التي الذين ماذا هل اين أين متى لماذا الى إلى على في قد ثم او أو ان أن إن هو هي هنا هناك اريد أريد لي ' +
  'the this that these those with from for and not all one two his her its our your please what which who when where how is are was in on of to it me my').split(' '));
const PICKS = new Set(('آخر اخر أول اول أولى اولى تاني التاني التانية تالت التالت الثاني الثانية الثالث الثالثة الأول الاول الأولى الاولى الأخير الاخير الأخيرة الاخيرة السابق السابقة التالي التالية أحدث احدث أقدم اقدم أرخص ارخص أغلى اغلى أكبر اكبر أصغر اصغر الجديد الجديدة القديم القديمة ' +
  'last first second third latest newest oldest recent cheapest biggest largest smallest next previous top').split(' '));
const DEEDS = new Set(('إلغاء الغاء حذف إزالة ازالة تعديل تغيير تحرير إضافة اضافة حفظ إرسال ارسال نسخ مشاركة طباعة فتح إغلاق اغلاق عرض تحميل تنزيل رفع بحث تأكيد حجز دفع شراء إنشاء انشاء تجديد إيقاف ايقاف تشغيل ' +
  'cancel delete remove edit change add save send copy share print open close view show hide download upload search confirm book pay buy create new rename move archive reply forward manage renew pause resume start stop').split(' '));
const MEANING = new Map(('email mail ايميل إيميل بريد|mobile phone cell موبايل موبيل جوال هاتف تلفون تليفون|message messages رسالة رسائل رسايل مسج|picture pictures photo photos image صورة صور|black أسود اسود سودا سوداء|white أبيض ابيض بيضا بيضاء|red أحمر احمر حمرا حمراء|blue أزرق ازرق زرقا زرقاء|green أخضر اخضر خضرا خضراء|yellow أصفر اصفر صفرا صفراء|grey gray رمادي رمادية|small صغير صغيرة زغير زغيرة|large big كبير كبيرة|monday mon اثنين إثنين اتنين تنين|tuesday tue ثلاثاء تلاتا ثلاثا|wednesday wed أربعاء اربعاء أربعا اربعا|thursday thu خميس|friday fri جمعة|saturday sat سبت|sunday sun أحد احد|january jan يناير|february feb فبراير شباط|march mar مارس آذار اذار|april apr أبريل ابريل نيسان|may مايو أيار ايار|june jun يونيو حزيران|july jul يوليو تموز|august aug أغسطس اغسطس آب|september sep سبتمبر أيلول ايلول|october oct أكتوبر اكتوبر|november nov نوفمبر|december dec ديسمبر').split('|').flatMap((g, i) => g.split(' ').map(w => [w, i])));
const PREFIXES = ['وال', 'بال', 'عال', 'هال', 'لل', 'ال', 'و', 'ل', 'ب', 'ع', 'ه'];
const meanings = text => new Set(text.toLowerCase().split(/\P{L}+/u).flatMap(w => [w, ...PREFIXES.filter(p => w.startsWith(p)).map(p => w.slice(p.length))]).map(w => MEANING.get(w)).filter(m => m !== undefined));
function sound(w) {
  w = w.toLowerCase().normalize('NFD').replace(/\p{M}/gu, ''); let s = '';
  if (/[\u0600-\u06ff]/.test(w)) w = [...w].map(c => ARABIC[c] || '').join(''); else for (const [a, b] of LATIN) w = w.replaceAll(a, b);
  [...w].forEach((c, i) => { if (!'aeiou'.includes(c) && (!i || !'wy'.includes(c)) && c !== s.at(-1)) s += c; });
  return s.length > 2 && s.endsWith('h') ? s.slice(0, -1) : s;
}
function sounds(text, spoken) {
  const all = new Set();
  for (const w of text.toLowerCase().split(/[^\p{L}\p{N}]+/u).filter(w => w && !(spoken && SMALL.has(w)))) {
    if (/^\p{N}+$/u.test(w)) { const n = [...w].map(c => c >= '٠' && c <= '٩' ? c.charCodeAt(0) - 0x660 : c).join('').replace(/^0+/, ''); if (n) all.add(n); continue; }
    const forms = [w]; for (const p of spoken ? PREFIXES : ['ال']) if (w.startsWith(p) && w.length > p.length + 2) forms.push(w.slice(p.length));
    for (const f of (spoken ? forms : forms.slice(-1)).map(sound)) if (f.length > 1) all.add(f);
  }
  return all;
}
/// Names.stems: «بالكود» is «كود», too; Names.alike: «15» or «15 March 2027» and «2027-03-15»
const stems = text => new Set(bare(text).split(/\P{L}+/u).filter(w => w && !SMALL.has(w)).flatMap(w => [w, ...PREFIXES.filter(p => w.startsWith(p) && w.length > p.length + 2).map(p => w.slice(p.length))]).filter(w => w.length > 2));
function alike(a, b) {
  const p = bare(a), q = bare(b); if (p === q || Math.min(p.length, q.length) > 2 && (p.includes(q) || q.includes(p))) return true;
  const x = [...sounds(a)], y = [...sounds(b)]; return !!x.length && !!y.length && (x.every(w => y.includes(w)) || y.every(w => x.includes(w))) || x.filter(w => /^\p{N}/u.test(w) && y.includes(w)).length > 1;
}
const numbers = text => [...sounds(text)].filter(w => /^\p{N}/u.test(w));
const onlyDeed = said => { const all = said.toLowerCase().split(/\P{L}+/u).filter(Boolean), told = all.filter(w => !SMALL.has(w)); return told.length === 1 && (ARABIC_TEXT.test(told[0]) ? !told[0].startsWith('ال') && /(ها|ه|و|هن|هم)$/.test(told[0]) : /^(it|this|that|them)$/.test(all.at(-1))); };
function rivals(chosen, others, said, twins) {
  const words = s => s.toLowerCase().split(/\P{L}+/u); if (words(said).some(w => PICKS.has(w)) || !twins && words(chosen).some(w => DEEDS.has(w))) return [];
  const s = sounds(said, true), own = sounds(chosen), hit = [...own].filter(w => s.has(w) || [...s].some(x => x.length > 3 && x.startsWith(w))), key = x => [...x].sort().join(), seen = new Set([key(own)]);
  if (!hit.length) return twins && onlyDeed(said) ? others.filter(o => !seen.has(key(sounds(o))) && seen.add(key(sounds(o)))) : [];
  const same = [...meanings(chosen)].filter(m => meanings(said).has(m));
  return others.filter(o => { const t = sounds(o); return hit.every(w => t.has(w)) && same.every(m => meanings(o).has(m)) && (![...own].every(w => t.has(w)) || [...t].some(w => !own.has(w) && s.has(w))) && !seen.has(key(t)) && seen.add(key(t)); });
}

// ---------------------------------------------------------------- the rules: Agent.swift

const ARABIC_TEXT = /[\u0600-\u06ff]/, CLOSES = /^(?!skip to)(close|dismiss|reject|decline|deny|no,? thanks|not now|later|skip|only necessary|necessary only|x|×|✕|✖|icon:close|icon:x|إغلاق|اغلاق|رفض|لا،? شكرا|ليس الآن|لاحقا|لاحقاً|تخطي|schließen|ablehnen|alle ablehnen|nur notwendige|nein danke|später)( |$)/i;
const CHANGING = new Set(['click', 'type_text', 'press_keys', 'drag', 'open_url', 'open_app', 'quit_app', 'screenshot', 'make_folder', 'put_files', 'send_files']);
const FILING = new Set(['screenshot', 'make_folder', 'put_files', 'send_files']);
function questionCue(s) {
  s = s.toLowerCase(); if (/[?؟]/.test(s)) return 'strong';
  if (['شوف إذا', 'شوف اذا', 'شوف ازا', 'شوف إزا', 'شوفلي إذا', 'شوفلي اذا', 'شوف لي إذا', 'شوف لي اذا', 'تأكد إذا', 'تأكد اذا', 'تأكدلي', 'تأكد من', 'تأكد مما', 'تحقق', 'تحقّق', 'اتأكد إذا', 'اتأكد اذا', 'check if', 'check whether', 'tell me', 'find out', 'let me know'].some(p => s.includes(p))) return 'strong';
  const w = s.split(/[\s\p{P}]+/u).filter(Boolean);
  if (w.some(x => ['هل', 'قديش', 'قدّيش', 'قلي', 'قللي', 'قوللي', 'خبرني', 'أخبرني', 'اخبرني', 'أخبريني'].includes(x))) return 'strong';
  if (w.some(x => ['شو', 'شنو', 'كم', 'مين', 'وين', 'ليش', 'ليه', 'فهمني', 'ماذا', 'أين', 'اين', 'متى', 'لماذا', 'كيف', 'أي', 'اشرح'].includes(x))) return 'weak';
  return ['is', 'are', 'was', 'were', 'does', 'did', 'what', "what's", 'whats', 'how', 'who', 'where', 'when', 'which', 'why'].includes(w[0]) ? 'weak' : '';
}

/// Speech.tongue: standard Arabic or the dialect
const STANDARD = 'simple Modern Standard Arabic', EITHER = new Set(['ما', 'هي', 'هو', 'اذا', 'الى', 'قد', 'عندي', 'بس', 'نزل']);
const FORMAL = new Set('هذا هذه ذلك تلك هؤلاء الذي التي الذين ماذا اين متى لماذا هل اريد اود ارغب نريد يمكنك يمكن ارجو رجاء سوف ليس ليست لدي لديك لدينا الان ايضا جميع حيث قم قومي اخبرني اغلق اوقف ابحث انشئ التقط ارسل اعرض اظهر اضف احذف انقل احفظ انتقل حدد لم لن كذلك اعطني اقرا'.split(' ').map(bare));
const SPOKEN = new Set('شو هاد هادا هاي هدول هداك هون هنيك هلق هلا بدي بدك بدنا يلي اللي وين ليش قديش مين كيفك مو مش مانو عم رح لح كمان هيك منيح لسا لسه ضيف ضيفها حط حطها سكر سكرها طفي ورجيني وريني فرجيني شوف شوفلي دورلي ابعت ابعتلي ابعتها خد خدلي صورلي اعملي اعمللي قلي خبرني جيب جيبلي هات شيل شيلها طلع فوت تبع تبعي ازا انو معي نقيلي اختارلي زبط يلا عالسلة عال تاني تانية تالت'.split(' ').map(bare));
const tongue = said => { if (!ARABIC_TEXT.test(said)) return ''; const w = [...new Set(bare(said).split(/\P{L}+/u))].filter(x => x && !EITHER.has(x)); return w.filter(x => FORMAL.has(x)).length > w.filter(x => SPOKEN.has(x)).length ? STANDARD : 'Syrian Arabic'; };

const corrects = said => /(^|[^ء-ي])(قصدي|قصدت|اقصد|كنت اعني|ليس(ت)? (هذا|هذه|هكذا|ذلك|تلك)|خطا|(مو|مش) (هيك|هاد|هادا|هاي|هي)|غلط)($|[^ء-ي])|\b(i meant?|not (that|this)|wrong)\b/.test(bare(said));
/// Agent.names: the names in the model's own words for a request
const COMMON = new Set('monday tuesday wednesday thursday friday saturday sunday january february march april may june july august september october november december arabic english syrian safari mac internet'.split(' '));
const namesIn = intent => intent.split(/\P{L}+/u).filter(Boolean).slice(1).filter(w => w.length > 2 && /^\p{Lu}/u.test(w) && w !== w.toUpperCase() && !COMMON.has(w.toLowerCase()));
/// Agent.misses: does it say that something can't be found?
const misses = text => /(^|[^ء-ي])((مو|مش|مانو|ماهو|غير) (موجود|ظاهر|مبين|هون)|ما (لقيت|عم لاقي|بلاقي|شايف|عم شوف|بشوف|شفت|مبين)|وين (?!بدك|حابب|بتحب|تحب|بتريد|تريد)|(لم|لا) (اجد|اعثر|ارى|يظهر|تظهر)|لا (يوجد|توجد)|ليس(ت)? (موجودا|موجودة|هنا)|(^|[.?!:،] *)اين (?!تريد|تود|تحب|ترغب|احفظ|اضع|انشئ|انقل))|\b(don't see|(can't|cannot|couldn't|could not) (see|find)|didn't find|not (found|visible|listed|here)|isn't (here|there|on))\b|(^|[.?!:,] *)where (?!do you want|would you like|should i (put|save|send|add|write))/.test(bare(text));
/// Agent.most: about a whole list; Agent.goesOn: and there is more of it
const most = said => /(^|[^ء-ي])(ال)?(ارخص|اغلى|اكبر|اصغر|اكتر|اكثر|اقل|اعلى|اسرع|احدث|اقدم|افضل|احسن|اطول|اقصر)($|[^ء-ي])|\b(cheapest|lowest|highest|most|least|biggest|largest|smallest|fastest|newest|oldest|best)\b/.test(bare(said));
const GOES_ON = /(^|[" ])(Next( page| results)?|(Show|Load|See|View) more( results| products)?|More results|(الصفحة )?التالية|التالي|(عرض|شوف|إظهار|تحميل) المزيد|Nächste( Seite)?|Mehr (anzeigen|laden)) ?[›»→>]?("|$)/m;
/// Agent.touches: buttons that do something to an item
const TOUCHES = /^(icon:)?((not )?(starred|important)|star|like|follow|subscribe|archive|delete|remove|trash|add to|buy|send|post|publish|block|report|mute|pin|flag|spam|mark as)\b|^(حذف|[أا]رشفة|[إا]رسال|[إا]ضافة|[أا]ضف|شراء|نشر|كتم|حظر|تثبيت|متابعة$|اشتراك$|[إا]عجاب|نجمة|تمييز)/i;
/// Agent.unopened: where on the page something may be that isn't on the screen
const unopened = m => m.items.filter(i => (/^(select|menu|combo)$/.test(i.role) || i.name.includes('[closed]') || /[▾▼⌄˅]$|search|بحث|ابحث/i.test(i.label)) && !i.name.includes('[disabled]')).map(i => `«${i.label}»`);
/// Browser.address, and Agent.travels: do the user's own words lead there?
function address(text) { const t = text.trim(); try { const u = new URL(/^https?:/i.test(t) ? t : (/^(localhost|127\.)/.test(t) ? 'http://' : 'https://') + t); return /\s/.test(t) || !/\.|^localhost$/.test(u.hostname) ? null : u; } catch { return null; } }
function travels(said, url) {
  const site = url.hostname.split('.').reduce((a, b) => b.length > a.length ? b : a, ''), words = sounds(said, true);
  return said.toLowerCase().includes(site) || [...sounds(site)].some(w => words.has(w)) || /[غجقك]و[غجقك]ل|[إا]نترن[يت]|(^|[^ء-ي])(ال)?نت($|[^ء-ي])|موقع|جيميل|\b(google|web|internet|online|website|site|gmail)\b/i.test(said);
}
/// Agent.wish: which way the user wants a switch
function wish(said) {
  const s = bare(said), has = (ar, en) => new RegExp(`(^|[^ء-ي])[وف]?(${ar})(لي|ها|ه|هن|و)?($|[^ء-ي])|\\b(${en})\\b`).test(s);
  const off = has('طفي|اطفي|اطفئ|عطل|عطلي|وقف|وقفي|اوقف|اوقفي|سكر|سكري|اغلق|اغلقي|(ب|ل)?(ايقاف|تعطيل|اطفاء|اغلاق)', '(turn|switch)\\b.*\\boff|disable|deactivate'), on = has('شغل|شغلي|فعل|فعلي|ضوي|(ب|ل)?(تشغيل|تفعيل)', '(turn|switch)\\b.*\\bon|enable|activate');
  return off === on ? null : off ? 'off' : 'on';
}
/// Agent.claims: does an answer say that something was done?
function claims(text) {
  const t = bare(text);
  return /(^|[^ء-ي])(?<!ما )(تم|تمت|ضفت|اضفت|حطيت|بعتت|بعت|ارسلت|لغيت|الغيت|فتحت|اخترت|نقيت|شلت|حذفت|مسحت|غيرت|فعلت|شغلت|وقفت|سكرت|طفيت|كتبت|عبيت|رتبت|نزلت|حفظت|رجعت|حجزت|دفعت|جهزت|اجلت|نقلت|نسخت|عدلت|بدلت|طبقت|ارشفت|انشات|اغلقت|اوقفت|ازلت|نشرت|التقطت|قمت)(لك|لو|لها|ها|و|هن)?($|[^ء-ي])/.test(t)
    || /^(done\b|(i |i've |i have )?(added|sent|deleted|removed|cancell?ed|opened|selected|chose|picked|turned|changed|saved|closed|played|paused|booked|paid)\b)/.test(t);
}

function changes(a, b) {
  if (a.url !== b.url) return 'another page is open now';
  const key = i => i.name.replace(/ in "[^"]*"/, ''), left = {}; for (const i of a.items) left[key(i)] = (left[key(i)] || 0) + 1;
  let fresh = b.items.filter(i => left[key(i)] > 0 ? (left[key(i)]--, false) : true), gone = a.items.filter(i => left[key(i)] > 0 ? (left[key(i)]--, true) : false); const said = [];
  if (fresh.length > 40 && fresh.length * 2 > b.items.length) return 'most of the screen is new';
  for (const i of [...fresh]) { const j = gone.findIndex(o => o.role === i.role && (o.uid === i.uid || Math.hypot(o.x - i.x, o.y - i.y) < 14 || (i.label && o.label === i.label))); if (j < 0) continue; const [o] = gone.splice(j, 1); fresh = fresh.filter(x => x !== i); if (said.length < 8) said.push(`${o.name} → ${i.name}`); }
  const list = l => l.slice(0, 8).map(i => i.name).join(', ') + (l.length > 8 ? `, … ${l.length} in all` : '');
  if (fresh.length) said.push('new: ' + list(fresh)); if (gone.length) said.push('gone: ' + list(gone));
  return said.join('; ');
}

/// Agent.stillFine: what makes sense in a turn after one of its calls has failed
const stillFine = ({ name, args }) => name === 'type_text' ? !args.submit && !args.finish && (args.label ?? args.id) !== undefined : !CHANGING.has(name) && !['answer', 'done'].includes(name);

class Agent {
  memory = [];
  constructor(world) { this.world = world; }

  async command(say, approve) {
    const w = this.world, t = { say, end: '', result: '', steps: 0, calls: [], guards: [], trail: [], intent: '', kind: '', target: '', done_when: '', cue: questionCue(say), refusals: 0, still: 0, typed: {}, pages: new Set(), acted: 0, pending: false, worked: false, warned: {}, stuck: false, request: say, shown: '', owed: [], turns: 0, resumed: new Set() };
    if (!this.brain) {
      this.brain = LIVE ? new Live() : new Flash(); this.sent = '';
      const note = this.memory.length && 'MEMORY (this conversation so far, oldest first; use it to understand what the user refers to):\n' + this.memory.map(m => '- ' + m).join('\n') + (w.disk?.topic ? `\nTOPIC FOLDER: ${w.disk.topic} (screenshots and files go there unless the user names another place)` : '');
      if (note) if (VOICE) { await this.brain.open; this.brain.context(note); } else this.brain.text(note);
    }
    w.seen = null; const m = await w.look(); t.pages.add(m.url); t.shown = m.text + m.glance; const arabic = ARABIC_TEXT.test(say);
    const b = this.brain, before = { ...b.usage, ms: b.ms, turns: b.turns, again: b.again }, looked = { ...b.eyes };
    if (VOICE) await b.speak(say, m.text === this.sent ? '' : `${m.text + m.glance}\n\n${P.first}`);
    else b.text((m.text === this.sent ? '(screen unchanged)' : m.text + m.glance) + `\n\n${P.first}\n\nCOMMAND (typed${arabic ? '' : ', in English: answer in English'}${tongue(say) === STANDARD ? `, in ${STANDARD}: answer in it` : ''}): ` + say);
    this.sent = m.text; const t0 = Date.now(); let nudged = false, idle = 0;
    while (!t.end) {
      const { calls, said } = await b.next(); t.aloud = said.trim(); if (said) t.trail.push(`(aloud) ${t.aloud}`);
      if (VOICE) { t.request = t.heard = b.heard.trim(); t.cue = questionCue(t.heard); }
      if (!calls.length) {
        if ((!t.steps || t.stuck) && !said && !nudged) { nudged = true; this.brain.text('(You ended your turn without calling any function, so the user saw nothing. Handle the request now with function calls: answer for a question, actions for a command, done if nothing is needed.)'); continue; }
        if (t.aloud && t.told && !/[?؟]$/.test(t.aloud) && !(t.kind === 'question' || t.cue === 'strong')) { t.end = 'done'; break; }      // the user knows already
        if (t.aloud) { t.end = /[?؟]$/.test(t.aloud) ? 'ask' : 'answer'; t.result = `you ${t.end}ed: ${t.aloud}`; t.guards.push('talked'); } else t.end = t.acted ? 'turn complete' : 'nothing';      // the app shows what was said
        break;
      }
      if (idle++ > 40) { t.end = 'limit'; break; }
      await this.handle(calls, t, approve);
    }
    t.secs = (Date.now() - t0) / 1000; await b.settle(); const since = (now, was) => Object.fromEntries(Object.keys(now).map(k => [k, now[k] - was[k]]));
    t.tokens = since(b.usage, before); t.eyes = since(b.eyes, looked);
    t.model = { ms: b.ms - before.ms, turns: b.turns - before.turns, again: b.again - before.again, slowest: b.slowest };
    if (t.end !== 'ask') { this.brain.close(); this.brain = null; }
    this.lastChanges = t.worked ? (t.did || []).filter(x => CHANGING.has(x.split(' ')[0]) && !x.startsWith('screenshot')) : [];
    await pause(250); const now = await w.look();
    this.memory.push(`user said: «${t.heard || say}»` + (t.intent ? `\n  understood: ${t.intent}` : '') + (t.did?.length ? `\n  did: ${t.did.slice(-8).join(' → ')}` : '') + `\n  result: ${t.result || t.end}\n  ended on: Safari — window «${now.title}»`);
    return t;
  }

  async handle(calls, t, approve) {
    const w = this.world, out = []; let settle = 0, skip = '', failed = false; t.turns++;
    for (const c of calls.slice(0, 12)) {
      const a = c.args, reply = r => out.push({ call: c, response: r }), short = Object.entries(a).filter(([k]) => !['intent', 'kind', 'done_when'].includes(k)).map(([k, v]) => `${k}=${String(v).slice(0, 60)}`).join(' ');
      if (!skip && failed && !stillFine(c)) skip = 'skipped: an earlier call in this turn failed. Put that right first, then make this call again, too.';
      if (skip) { this.owe(c, t); reply({ error: skip }); continue; }
      t.page = c.name === 'screenshot' && !w.blank ? await w.page.evaluate(() => __mousify.read()).catch(() => '') : t.page;
      t.calls.push(c.name); if (++t.steps > MAX_STEPS) { t.end = 'limit'; return; }
      for (const k of ['intent', 'kind', 'done_when']) if (!t[k] && a[k]) t[k] = String(a[k]).trim(); if (a.target) t.target = String(a.target);
      const question = t.kind === 'question' || t.cue === 'strong' || (t.cue === 'weak' && !t.kind);
      if (c.name === 'ask') t.page = w.blank ? '' : await w.page.evaluate(() => __mousify.read()).catch(() => '');
      const no = this.refuse(c, t, question);
      if (no) { t.guards.push(no[0]); t.trail.push(`${c.name} ${short} ⛔ ${no[0]}`); if (no[0].startsWith('first action')) this.owe(c, t); reply({ error: no[1] }); skip = 'skipped: an earlier call in this turn was refused. Fix that first, then make this call again, too.'; continue; }
      if (['answer', 'ask', 'done'].includes(c.name)) {
        const aloud = c.name === 'done' && question && t.aloud; t.end = aloud ? 'answer' : c.name;      // said instead of shown
        t.result = t.end === 'done' ? 'done' : `you ${t.end}ed: ${aloud || String(a.text || '').trim()}`; t.trail.push(`${c.name} ${a.text || ''}`);
        if (c.name === 'ask') { reply({ result: 'shown to the user. Wait for their reply: call no function until they answer.' }); await this.brain.rest(out); }
        return;
      }
      w.last = null; w.before = null; const was = w.map, objections = t.guards.length; let [r, s] = await w.act(c.name, a, k => k < 2 || (t.guards.push('approval'), approve), it => this.several(it, t), (p, q) => this.look(p, q)).catch(e => [{ error: String(e.message || e).split('\n')[0].slice(0, 160) }, 1]);
      if (LIVE && r.picture) {
        const { at, ...told } = await this.look(r, a.question || t.target), there = at && w.at(at, w.seen.area); r = told;
        if (there) r.element = `${w.map.items.indexOf(there) + 1} ${there.name}`; else if (at) r.point = `x=${at.x} y=${at.y}`;
      }
      if (r.error && CHANGING.has(c.name) && !t.guards.slice(objections).some(g => g.startsWith('already'))) { failed = true; if (/takes no text/.test(r.error)) this.owe(c, t, true); }
      if (!r.error) this.madeUp(c, t);
      if (!r.error && FILING.has(c.name)) t.worked = t.told = true;
      if (!r.error && s) { t.acted++; if (['open_url', 'open_app', 'quit_app'].includes(c.name)) t.worked = true; else if (CHANGING.has(c.name)) t.pending = true; }
      if (r.declined) { t.end = 'declined'; t.result = 'the user declined the action, task stopped'; t.trail.push(`${c.name} ${short} (declined)`); return; }
      if (question && r.page) r.hint = "If this text answers the user's question, call answer now. Don't navigate away (back, reload, menus).";
      if (c.name === 'type_text' && w.last) { const n = t.typed[w.last.uid] = (t.typed[w.last.uid] || 0) + 1; if (n >= 3) r.warning = `You have typed ${n} different values into this same field. Stop guessing: submit (Next/Enter) to see whether the value is accepted and read the message on screen, or ask the user.`; }
      t.trail.push(`${c.name} ${short} → ${(r.error ? 'ERROR ' + r.error : r.seen ? `${r.seen} ${r.point || r.element || ''}` : r.result || 'page').slice(0, 200)}`);
      t.shown += '\n' + [r.page, r.seen, r.words].filter(Boolean).join('\n');
      if (!r.error && !['read_page', 'wait', 'look'].includes(c.name)) (t.did ||= []).push(`${c.name} ${a.label || a.text || a.url || a.combo || a.direction || a.name || ''}`);
      settle = Math.max(settle, s);
      if (a.finish === true && !r.error) {
        let left;
        const why = question && t.refusals < 2 ? (t.refusals++, ['question', 'Not finished: the user asked a question. Look at the new screen (read_page if needed) and call answer.'])
          : s >= 2 ? ['page or app loading', 'Not finished: this step loads a page or opens an app. Look at the new screen first; then call answer (if the user must know something) or done.']
          : (left = this.leftOut(t)) ? ['left out', 'Not finished yet: ' + left]
          : (left = this.notTakenBack(t)) ? ['the wrong one', 'Not finished yet: ' + left]
          : w.last?.label === 'icon' ? ['an icon without a name', 'Not finished yet: that icon has no name. See what it did first.']
          : LIVE && t.acted > 1 ? ['several steps', 'Not finished yet: after several steps look at the new screen first. Then go on, or end with done.']
          : c.name === 'click' ? await this.after(was) : null;
        if (!why) { t.end = 'finish'; t.result = 'done: ' + r.result; return; }
        t.guards.push('finish ignored: ' + why[0]); r.note = why[1];
      }
      reply(r);
    }
    const end = out[out.length - 1].response, last = calls[out.length - 1];
    if (settle) {
      const old = w.map, m = await this.settled(settle, old, settle > 1 || !!w.last), clicked = last.name === 'click', still = clicked ? m.gist === old.gist : m.text === this.sent;
      const look = still ? await w.newLook() : null, icon = w.last?.label === 'icon' && w.seen && !w.seen.area && last.args.label;
      if (t.pending && (!still || look)) { t.worked = true; t.pending = false; }
      if (look) {
        end.look = 'it looks different now: see the picture'; if (!LIVE) { end.picture = look.jpeg; w.seen = look; }
        else end.look = 'it looks different now: ' + (await this.brain.see(await w.pair(w.before, look, w.last), 'What changed?', true)).seen;
        t.trail.push('   = ' + end.look);
      }
      if (m.text !== this.sent) {
        end.screen = m.text + m.glance; t.shown += '\n' + end.screen; this.sent = m.text; t.still = 0;
        if (still && !look && w.last) end.warning = 'about the click itself: ' + this.noEffect;
        const known = t.pages.size, asks = t.kind === 'question' || t.cue === 'strong' || (t.cue === 'weak' && !t.kind); if (m.url && t.pages.add(m.url).size > Math.max(known, 4) && asks) { end.warning = `This is page ${t.pages.size} for one question. Answer now with what you found, or say plainly that it isn't there.`; t.guards.push('many pages'); }
        else if (asks && t.steps > 9) { end.warning = `${t.steps} steps for one question are too many. Answer now with what you found, or say plainly that you couldn't find it.`; t.guards.push('many steps'); }
        const what = changes(old, m); if (what) { end.changed = what; t.trail.push('   = ' + what.slice(0, 200)); }
      } else {
        end.screen = 'unchanged'; t.still = look ? 0 : t.still + 1;
        if (t.still >= 2) { end.warning = `${t.still} actions in a row had no visible effect. Don't repeat them and don't wander (back, reload, side menus): answer with what you found so far, or ask the user.`; t.guards.push('no-effect warning'); }
        else if (last.name === 'type_text') end.warning = "nothing on the screen changed. Don't type it again: check the field first, and don't say that it's done unless it is.";
        else if (!look && w.last) end.warning = this.noEffect;
        else if (!look && w.before) end.warning = 'nothing changed, on the picture neither: there is nothing to click at that place. Look again.';
      }
      if (icon && (look || !still) && !/^icon/.test(icon)) await w.page.evaluate(x => (window.__learned ||= []).push(x), { x: w.last.x, y: w.last.y, name: icon.toLowerCase().slice(0, 24) }).catch(() => {});
    }
    const goal = numbers(`${t.intent} ${t.done_when}`), lost = numbers(t.request).some(n => !goal.includes(n)), missing = end.error ? [] : this.stillOwed(t);
    if (t.intent) end.task = `goal: ${t.intent}${t.done_when ? ' | done when: ' + t.done_when : ''}${lost ? ` | in the user's words: «${t.request}»` : ''}${missing.length ? ` | NOT DONE YET: ${missing.slice(0, 3).map(o => o.line).join(', ')}` : ''} | step ${t.steps}/${MAX_STEPS}${tongue(t.request) ? ' | answer in ' + tongue(t.request) : ''}`;
    t.stuck = !!end.error;
    this.brain.answer(out);
  }

  /// Agent.refuseFiling
  refuseFiling(c, t, once) {
    const a = c.args, files = /(^|[^ء-ي])[وف]?(ال|بال|لل|عال|هال|ب|ل)?(ملف|ملفات|مجلد|مجلدات|فولدر)($|[^ء-ي])|\b(files?|folders?)\b/.test(bare(t.request)), finder = c.name === 'open_app' && /^finder$/i.test(a.name || '');
    if ((finder || ['ask', 'answer'].includes(c.name) && misses(a.text || '')) && files && !t.calls.some(n => ['put_files', 'send_files', 'make_folder'].includes(n))) {
      const no = once('did not search the files', 'Files and folders of the Mac are not on this screen. put_files and send_files look for them by themselves, in Documents, on the Desktop and in Downloads: call one of them now with the name the user said. It tells you what is there when nothing fits. Only if the user doesn\'t mean files on this Mac, or only wants to see a folder, make the same call again.'); if (no) return no;
    }
    if (c.name === 'make_folder' && ARABIC_TEXT.test(t.request) && !ARABIC_TEXT.test(a.name || '') && !t.request.toLowerCase().includes(String(a.name || '').toLowerCase())) {
      const no = once('another name', `The user said the name in Arabic. Call it exactly as they said it, in Arabic letters («${t.request}»), not «${a.name}». Only if they want it in another language, make the same call again.`); if (no) return no;
    }
    if (c.name !== 'screenshot') return null;
    if (!/سكرين|شوت|لقط|صور|شاشة|screen|shot|captur|snap|picture|image/.test(bare(`${t.request} ${t.intent}`))) {
      const no = once('no screenshot asked for', "The user didn't ask for a screenshot, and it doesn't show you anything. Do what they asked for. Only if they do want one, make the same call again."); if (no) return no;
    }
    const m = this.world.map, on = m.items[a.id - 1], part = a.part || (on && /^(text|h)$/.test(on.role) ? on.label : ''), heading = on?.role === 'h' || m.items.some(i => i.role === 'h' && bare(i.label) === bare(part)) || bare(m.glance || '').includes(`h "${bare(part)}"`);
    if (!part || heading || !m.glance || t.calls.includes('read_page')) return null;
    const no = once('saw only a part', `The page is longer than the screen. Here is all of it. Which paragraph is about what the user asked for («${t.request}»)? Call screenshot again with part = the first words of that one. Only if it is the one you chose, make the same call again.\n${(t.page || '').slice(0, 9000)}`); if (no) t.shown += '\n' + t.page; return no;
  }

  refuse(c, t, question) {
    if (CHANGING.has(c.name) && !(t.intent && t.kind && t.done_when) && !t.askedFields) { t.askedFields = true; return ['first action without intent/kind/done_when', 'Before the first action of a request, say what you understood: fill intent, kind, target and done_when on this call (done_when = what must be true on screen, or what must be answered, at the end). Then call it again.']; }
    if (CHANGING.has(c.name) && c.name !== 'quit_app' && /unclear/i.test(t.target) && t.guards.filter(g => g.startsWith('unclear')).length < 2) return ['unclear target', "You marked the target as unclear. Don't act on a guess: call ask with the likely options you can see, by name. If you now know the exact item, put it in target and call again."];
    const once = (tag, message) => { if (t.warned[tag]) return null; t.warned[tag] = true; return [tag, message]; }, front = this.notice(c, t);
    const no = front ? once('closes the tab', `Something is open on the page itself: ${front}. When the user says to close «هالشباك», «هي» or «the window», they mean that: close it there, without agreeing to anything. Only if they mean the whole tab, make the same call again.`)
      : ['answer', 'ask'].includes(c.name) && ARABIC_TEXT.test(t.request) && c.args.text && !ARABIC_TEXT.test(c.args.text) && c.args.text.split(/\P{L}+/u).filter(x => x.length > 1).length > 2 ? once('wrong language', `The user speaks Arabic. Write it in ${tongue(t.request)} and call ${c.name} again.`) : null;
    if (no) return no;
    const filing = this.refuseFiling(c, t, once); if (filing) return filing;
    if (['ask', 'answer'].includes(c.name) && !t.acted && !t.calls.includes('read_page') && misses(c.args.text || '')) {
      const m = this.world.map, away = !!m.glance, shut = unopened(m);
      const look = (shut.length || away) && once('did not look', `You say that it isn't there, but you have not looked yet. It may be ${shut.length ? `behind ${shut.slice(0, 4).join(', ')}${away ? ' or ' : ''}` : ''}${away ? 'further down' : ''}. Open the likeliest of them, or call read_page. If it isn't there either, tell the user what you did find.`); if (look) return look;
    }
    const code = c.name === 'ask' && !t.acted && !t.calls.includes('read_page') && this.codeOnPage(c.args.text || '', t);
    const says = code && once('the page says it', `Before you ask: the page itself says «${code}». If that is what you need, use it. If not, make the same call again.`); if (says) return says;
    const to = c.name === 'open_url' && address(c.args.url || '');
    if (to) {
      const here = /^https?:/.test(this.world.map.url || '') && new URL(this.world.map.url).hostname;
      const shut = unopened(this.world.map), tries = t.guards.filter(g => g === 'leaves the page').length, most = question && LIVE ? 2 : 1;
      if (tries < most && !t.acted && (shut.length || !t.calls.includes('read_page')) && here && to.hostname !== here && !travels(t.request, to)) {
        const first = shut.length ? `open the likeliest of ${shut.slice(0, 4).join(', ')}, or call read_page` : 'call read_page';
        return ['leaves the page', `The user is looking at a page of ${here} and most likely means something on it. Look here first: ${first}. Names may be written a little differently here.${tries + 1 < most ? '' : ' Only if their words have nothing to do with this site, make the same call again.'}`];
      }
      if (t.warned['opened ' + to]) { const again = !t.warned[`opened ${to} again`]; t.warned[`opened ${to} again`] = true; if (again) return ['same address again', "You opened this address already for this request, and it won't show more the second time. Read what is there (wait first if it is still loading), or say what you found. Only if you must go back to it, make the same call again."]; }
      t.warned['opened ' + to] = true;
      const place = to.hostname + to.pathname, before = to.search ? (t.searched ||= {})[place] || 0 : 0; if (to.search) t.searched[place] = before + 1;
      const more = before > 1 && once('another search', 'You searched there twice already for this request. Say what you found so far, or ask the user what exactly they mean. Only if the request really needs one more search, make the same call again.'); if (more) return more;
    }
    if (c.name === 'answer' && !t.worked && !t.cue && claims(c.args.text || '')) { const none = once('nothing was done', 'You say that you did it, but no click, key or typing of yours for this request has changed anything on the screen so far. Look at the screen: if it is done, make the same call again. If not, do it now, or say plainly that it isn\'t done.'); if (none) return none; }
    if (c.name === 'answer' && question && (t.acted || t.calls.includes('read_page'))) {
      const names = namesIn(t.intent), known = names.length ? sounds(`${t.shown}\n${c.args.text || ''}`) : null, shut = unopened(this.world.map);
      const other = names.length && names.every(n => !known.has(sound(n))) && once('about something else', `The user asked about ${names.join(' ')}, and that name was on none of the screens you looked at. If your answer is about something else, don't give it: look where it may be${shut.length ? ` (behind ${shut.slice(0, 4).join(', ')}?)` : ''}, or say that you don't see it and name what is there instead. Only if the answer is right all the same, make the same call again.`); if (other) return other;
    }
    const part = c.name === 'answer' && question && this.onlyPart(t); if (part) return ['only a part', part];
    const ends = ['answer', 'done'].includes(c.name), out = ends && this.leftOut(t); if (out) return ['left out', out];
    const left = ends && this.notTakenBack(t); if (left) return ['the wrong one', left];
    if (c.name === 'done' && question && t.steps > 1 && t.refusals < (t.kind === 'action' && t.worked ? 1 : 2)) { t.refusals++; return ['done on a question', `The user asked a question${t.intent ? ` (${t.intent})` : ''}. Don't end with done: call answer with what you found (say plainly if you could not find it or are not sure), or ask.`]; }
    return null;
  }
  /// «شو أرخص شي؟» is about the whole list, and what the model has read is only the first part of it.
  onlyPart(t) {
    const m = this.world.map; if (!most(t.request) || t.warned.part || /:\/\/(www\.)?(google|bing|duckduckgo|ecosia)\./.test(m.url || '') || t.trail.some(x => /^(click|type_text|open_url) .*(sort|ترتيب|رتب|فرز|next|more|التالي|المزيد)/i.test(x))) return null;
    const sort = m.items.find(i => /^(select|menu|combo|btn)$/.test(i.role) && /sort|ترتيب|رتب|فرز/i.test(i.label)), next = t.shown.match(GOES_ON);
    const rest = next ? `behind «${next[0].replace(/^[\s"]+|[\s"]+$/g, '')}»` : sort && m.below && !t.calls.includes('read_page') ? 'further down' : null; if (!rest) return null; t.warned.part = true;
    return `The list goes on ${rest}, and you have seen only the first part of it. For the cheapest, newest or most of all, put it in that order first (${sort ? `${m.items.indexOf(sort) + 1} ${sort.name}` : 'a sort list or button, a column title'}), or look at the rest, too. Only if it is the right one of all of them, make the same call again.`;
  }
  /// «طبّق كود الخصم», and the model wants to ask for the code: the line of the page that has one, and the user's own word for it
  codeOnPage(question, t) {
    const mine = stems(t.request), about = [...stems(question)].filter(w => mine.has(w));
    return about.length && t.page.split('\n').find(l => l.length < 200 && /\b([A-Z]{2,}[0-9]+|[0-9]+[A-Z]{2,}|[A-Z]{5,})[A-Z0-9]*\b/.test(l) && about.some(w => stems(l).has(w)));
  }
  /// Agent.step, owe, madeUp, stillOwed, leftOut: calls of the model's own plan that never ran
  step(c, it, t) {
    const a = c.args, said = k => typeof a[k] === 'string' ? a[k].trim() : '', label = said('label') || it?.label || '', place = said('near') || it?.place || '';
    const [verb, what] = { click: ['click', label], drag: ['drag', label], type_text: ['type', said('text')], press_keys: ['press', said('combo')], open_url: ['open', said('url')], open_app: ['open', said('name')], quit_app: ['quit', said('name')], screenshot: ['screenshot of', said('part') || 'the window'], make_folder: ['folder', said('name')], put_files: ['files into', said('folder')], send_files: ['send by', said('how')] }[c.name] || [];
    const into = verb === 'type' ? label : ''; return what ? { verb, what, into, place, turn: t.turns, line: `${verb === 'type' ? '' : verb + ' '}«${what.slice(0, 60)}»${into ? ` into «${into.slice(0, 60)}»` : ''}${place ? ` of «${place}»` : ''}` } : null;
  }
  owe(c, t, sure) { const s = this.step(c, this.world.map.items[c.args.id - 1], t); if (!s) return; t.owed = [...t.owed.filter(o => o.line !== s.line), s]; if (sure) t.resumed.add(t.turns); }
  madeUp(c, t) {
    const now = this.step(c, this.world.last, t); if (!now) return; const did = [now.what, now.into, ...(c.args.submit ? ['return', 'enter'] : [])].filter(Boolean);
    t.owed = t.owed.filter(o => !((!o.place || !now.place || alike(o.place, now.place)) && (did.some(d => alike(o.what, d)) || o.verb === 'type' && now.verb === 'type' && now.into && alike(o.into, now.into)) && t.resumed.add(o.turn)));
  }
  stillOwed(t) { const text = bare(this.world.map.text); t.owed = t.owed.filter(o => !(o.verb === 'type' && text.includes(bare(o.what)))); return t.owed.filter(o => t.resumed.has(o.turn)); }
  leftOut(t) {
    const missing = this.stillOwed(t); if (!t.acted || !missing.length || t.warned['left out']) return null; t.warned['left out'] = true;
    return `Part of your own plan never happened, because a call before it had failed: ${missing.slice(0, 4).map(o => o.line).join(', ')}. If the request needs it, do it now, and after it again what depends on it (a search, for example). If it doesn't, or if that is done by now, make the same call again.`;
  }
  /// Agent.eyes: a place on a wide page is looked at a second time, from closer up
  async look(p, question) {
    const first = await this.brain.see(p, question, !this.world.seen.area), near = first.at && await this.world.closer(first.at); if (!near) return first;
    const { at } = await this.brain.see(near[0], `${question} It was seen near the middle of this part: ${first.seen}. Where exactly is it?`); return { ...first, at: at ? near[1](at) : first.at };
  }
  /// «لا، قصدي البرو»: the wrong thing that was done for the request before has to go, too.
  notTakenBack(t) {
    if (!t.acted || !this.lastChanges?.length || !corrects(t.request) || t.warned['the wrong one']) return null; t.warned['the wrong one'] = true;
    return `The user took back what you did before (${this.lastChanges.slice(-3).join(', ')}). Does it still hold, like a wrong item in the cart or a switch? Then undo it now. If it is undone, or there is nothing to undo, make the same call again.`;
  }
  get noEffect() {
    return `nothing changed in the text of the screen${this.world.before ? ', and it looks the same as before' : ''}. If this button does something (like, mute, add, send, save), it most likely did, without showing it: never click it again, end the request. Only if it should have opened something (a menu, a list, a page), click it once more: the second click uses the real mouse.`;
  }
  /// What is open on the page when the call would close the whole tab.
  notice(c, t) {
    const m = this.world.map, said = t.request.toLowerCase();
    if (String(c.args.combo || '').toLowerCase().replace(/\s/g, '') !== 'cmd+w' && !(c.name === 'click' && /^close (window|tab)$/i.test(c.args.label || '')) || /tab|تاب|تبويب|page|صفحة|safari|سفاري|chrome|كروم|browser|متصفح/.test(said)) return null;
    return m.dialog ? `«${m.dialog}»` : m.items.find(i => /^(btn|link)$/.test(i.role) && CLOSES.test(i.label.trim()))?.name;
  }
  /// What else on the page fits the user's words as well as the item the model picked.
  several(it, t) {
    const way = it.role === 'check' && wish(t.request);
    if (way && it.name.includes(`[${way}]`) && !t.warned[it.name + it.place] && !/mute|silen|disturb|block|hide|airplane|agree|accept|confirm|understand|select|كتم|صامت|[إا]زعاج|حظر|[إا]خفاء|طيران|موافق|[أا]وافق|[أا]فهم|ت[أا]كيد|اختيار|تحديد/i.test(it.label)) {
      t.warned[it.name + it.place] = true; t.guards.push(`already ${way}`);
      return { error: `«${it.label}» is ${way} already: a click would turn it ${way === 'on' ? 'off' : 'on'}. Leave it and go on with the rest; if nothing is left to do, say that it was ${way} already. Only if a click really does what the user wants, make the same call again.` };
    }
    if (t.kind === 'question' && !['link', 'text', 'h'].includes(it.role) && TOUCHES.test(it.label) && !t.warned.asked) {
      t.warned.asked = true; t.guards.push('only a question');
      return { error: `The user only asked something, and «${it.label}» changes something. To read an item, click its title or its row. Only if they asked for this, too, make the same call again.` };
    }
    const m = this.world.map, name = i => i.place ? `${i.label} · ${i.place}` : i.label, plain = s => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const away = [...m.glance.matchAll(new RegExp(it.place ? `${it.role} "${plain(it.label)}"[^,]*? in "([^"]+)"` : `${it.role} "([^"]+)"`, 'g'))].map(x => it.place ? `${it.label} · ${x[1]}` : x[1]);
    const same = rivals(name(it), m.items.filter(i => i.role === it.role && (it.place ? i.label === it.label : !i.place)).map(name).concat(away), t.request, !!it.place);
    if (!same.length || it.role === 'link' && same.length > 3 || t.warned.several) { const part = it.place && this.onlyPart(t); if (part) t.guards.push('only a part'); return part ? { error: part } : null; }
    t.warned.several = true; t.guards.push('several fit');
    return { error: `Wait: what the user said also fits ${same.slice(0, 3).map(x => `«${x}»`).join(', ')}. Is «${name(it)}» the only one that fits everything they said (another word for it, a date, a price, first, last) or that MEMORY names? Then make the same call again. If not, don't pick one yourself: call ask and name them.` };
  }
  /// Agent.finishBlocked for a click: did it have an effect, and is that the end of it?
  async after(old) {
    let now; for (let i = 0; i < 7; i++) { await pause(100); now = await this.world.look(); if (now.gist !== old.gist) break; }
    this.world.map = old;                                                          // what the model knows is still the old one
    if (now.gist === old.gist) return await this.world.newLook() ? null : ['no effect', 'Not finished yet: ' + this.noEffect];
    if (now.dialog && !old.dialog) return ['a dialog opened', `Not finished: a dialog opened, «${now.dialog}». Look at it and go on.`];
    const menu = m => m.items.some(i => i.role === 'mitem'); return menu(now) && !menu(old) || this.world.last?.role === 'menu' && !/\[open\]/.test(this.world.last.name) ? ['a menu opened', 'Not finished: a menu opened. Look at it and go on.'] : null;
  }
  /// Agent.settledMap: until something has happened, nothing new is loading and the page holds still
  async settled(kind, old, patient) {
    await pause(kind > 1 ? 350 : 150); const t0 = Date.now(); let m = await this.world.look();
    for (;;) {
      const effect = m.gist !== old.gist, spins = m.busy && !old.busy, bare = kind > 1 && !!m.url && m.items.length < 3 && !this.world.alert;
      if (Date.now() - t0 > (!effect ? patient ? 2500 : 400 : spins || bare ? 5000 : kind > 1 ? 2000 : 1000)) return m;
      await pause(130); const next = await this.world.look(), still = next.text === m.text; m = next;
      if (effect && still && !spins && !bare) return m;
    }
  }
}

// ----------------------------------------------------------------

const browser = await chromium.launch(env.BRAIN_CHROME ? { channel: 'chrome' } : {});
let ctx, world;
for await (const line of createInterface({ input: process.stdin })) {
  const job = JSON.parse(line); let reply = { ok: true };
  if (job.goto) {
    await ctx?.close(); ctx = await browser.newContext({ viewport: { width: WIDE, height: HIGH } });
    await ctx.addInitScript(`window.__mousify = (${eyes})(${PICTURES}, ${GOES_ON});`); world = new World(ctx); world.watch(await ctx.newPage());
    if (job.disk?.length) world.disk = { files: job.disk, dirs: [...new Set(['Desktop', 'Documents', 'Downloads', ...job.disk.map(f => f.split('/').slice(0, -1).join('/'))])], shots: [], sent: '', kept: [], topic: '' };
    ctx.on('page', p => world.watch(p));
    await world.page.goto(BASE + job.goto).catch(e => { reply = { error: String(e) }; });
  } else {
    const agent = new Agent(world); reply = [];
    for (const say of job.say) try { reply.push(await agent.command(say, job.approve)); } catch (e) { reply.push({ say, end: 'error', result: String(e.message || e).slice(0, 300), steps: 0, calls: [], guards: [], trail: [], secs: 0, tokens: { in: 0, cached: 0, out: 0 } }); break; }
    agent.brain?.close(); if (reply.length && world.disk) reply.at(-1).disk = world.disk;
  }
  process.stdout.write(JSON.stringify(reply) + '\n');
}
await browser.close();
