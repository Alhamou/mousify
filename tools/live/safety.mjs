// Safety.swift once more, for brain.mjs: 0 nothing, 1 light, 2 moderate, 3 critical (from 2 on Mousify asks first). The words come from
// `Mousify --prompt`, and risk.py checks both with the same list of buttons.
const tokens = s => s.normalize('NFC').toLowerCase().match(/[\p{L}\p{M}]+/gu) || [];

export default function safety(W) {
  const harmless = new RegExp(W.harmless[0], 'giu');
  function has(text, names, place = 'anywhere') {
    const all = tokens(text), start = all.findIndex(w => !W.before.includes(w)), asks = /[?؟]/.test(text);
    return names.some(name => {
      const w = tokens(name);
      return all.some((x, i) => (place === 'anywhere' || i === start || place === 'firstOrLast' && i + w.length === all.length && !asks) && (w.every((y, k) => all[i + k] === y) || w.length === 1 && x === 'ال' + w[0]));
    });
  }
  function name(text, reading = false, draft = true) {
    text = text.replace(harmless, ''); const place = reading ? 'firstOrLast' : 'anywhere';
    if (has(text, W.critical, place) || has(text, W.finishing, place) && has(text, W.deals)) return 3;
    return has(text, W.moderate, place) || has(text, W.firstOnly, 'first') || tokens(text).length === 1 && has(text, W.aloneOnly) || draft && has(text, W.replies, place) ? 2 : 0;
  }
  const isFinal = dialog => W.final.some(f => (dialog || '').toLowerCase().replace(/’/g, "'").includes(f));
  function click(label, { role = '', draft = false, dialog } = {}) {
    const l = label.toLowerCase().trim(), n = tokens(label), long = /^(link|row|cell|text|h|img|toggle)$/.test(role) && n.length > 4;
    const opens = /^(tab|radio|menu|select)$/.test(role) || /^(link|row|cell|text|dock)$/.test(role) && W.bin.includes(n.join(' '));
    if (isFinal(dialog) && !W.wayOut.some(w => l === w || w.endsWith(' ') && l.startsWith(w))) return 3;
    return opens ? 0 : name(label, long || /[?؟]$/.test(l), draft);
  }
  const composes = label => (W.composers.some(w => label.toLowerCase().includes(w)) || has(label, ['post', 'رد'])) && !has(label, W.searches);
  const enter = (label, title, dialog) => has(label, W.searches) ? 1 : isFinal(dialog) ? 3 : Math.max(composes(label) ? 2 : 1, title ? name(title) : 0);
  function keys(combo, { role = '', label = '', draft = false, title, dialog } = {}) {
    const alias = { command: 'cmd', '⌘': 'cmd', control: 'ctrl', option: 'alt', opt: 'alt' }, mods = combo.toLowerCase().replace(/ /g, '').split('+').map(k => alias[k] || k), key = mods.pop(), cmd = mods.includes('cmd');
    if (/^(delete|backspace|forwarddelete)$/.test(key) && cmd) return 3;
    if (key === 'x' && cmd) return 2;
    if (/^[qws]$/.test(key) && cmd) return 1;
    const go = /^(return|enter)$/.test(key);
    if (!mods.length && /^(btn|link|check|radio|select|menu|tab|mbar|mitem|toggle)$/.test(role) && (go || key === 'space')) return Math.max(go ? 1 : 0, click(label, { role, draft, dialog }));
    return go ? enter(label, title, dialog) : 0;
  }
  const drop = (label, role) => W.bin.includes(tokens(label).join(' ')) ? 3 : /^(btn|link|check|radio|select|menu|tab|mbar|mitem|toggle|combo)$/.test(role) ? click(label, { role, draft: true }) : 0;
  const secret = label => W.secrets.some(w => label.toLowerCase().includes(w)) || /\bpin\b/i.test(label);
  return { name, click, drop, enter, keys, composes, secret };
}

if (process.argv[1]?.endsWith('safety.mjs')) {      // risk.py: { words, asked } → the risks
  let text = ''; for await (const part of process.stdin) text += part;
  const { words, asked } = JSON.parse(text), s = safety(words);
  process.stdout.write(JSON.stringify(asked.map(({ keys, drop, label = '', ...o }) => drop ? s.drop(label, o.role) : keys ? s.keys(keys, { ...o, label, draft: !!o.draft }) : s.click(label, { ...o, draft: !!o.draft }))));
}
