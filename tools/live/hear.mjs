// What a Live model hears when the commands of the tests are spoken, with different word lists (Config.vocabulary):
//   brain.py --hear     starts this with {"words": [commands], "lists": {"now": [...], "none": []}} on standard input
import { existsSync, readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
const env = process.env, { words, lists } = JSON.parse(readFileSync(0, 'utf8')), HOST = env.BRAIN_BASE || 'https://generativelanguage.googleapis.com';
const pause = ms => new Promise(r => setTimeout(r, ms)), voice = w => `${env.BRAIN_VOICE}/${createHash('sha1').update('only the words: ' + w).digest('hex').slice(0, 12)}.pcm`;
const plain = s => s.toLowerCase().normalize('NFD').replace(/\p{M}/gu, '').replace(/ى/g, 'ي').replace(/ة/g, 'ه').replace(/(^| )على ال/g, '$1عال').replace(/[^\p{L}\p{N}]+/gu, '');

/// How much of `a` has to change to become `b`: 0 = the same letters, 1 = nothing right.
function off(a, b) {
  let row = [...Array(b.length + 1).keys()];
  for (let i = 1; i <= a.length; i++) { const next = [i]; for (let j = 1; j <= b.length; j++) next[j] = Math.min(row[j] + 1, next[j - 1] + 1, row[j - 1] + (a[i - 1] !== b[j - 1])); row = next; }
  return Math.min(1, row[b.length] / Math.max(1, a.length));
}

/// One command to a session of its own. It is closed as soon as the model starts to react: only the hearing is wanted.
async function hear(pcm, list) {
  const ws = new WebSocket(`${HOST.replace('http', 'ws')}/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent`, { headers: { 'x-goog-api-key': env.GEMINI_API_KEY || '' } });
  let ready, heard = '', end = false, why = ''; const open = new Promise(r => { ready = r; }), send = o => ws.readyState === 1 && ws.send(JSON.stringify(o)); ws.binaryType = 'arraybuffer';
  ws.onopen = () => send({ setup: { model: 'models/' + env.BRAIN_MODEL, generationConfig: { responseModalities: ['AUDIO'] }, systemInstruction: { parts: [{ text: 'You operate the Mac of a user who speaks Syrian Arabic. Reply only: ok' }] },
    inputAudioTranscription: list.length ? { customVocabulary: list } : {}, realtimeInputConfig: { automaticActivityDetection: { silenceDurationMs: 850, prefixPaddingMs: 120 } } } });
  ws.onmessage = e => { const m = JSON.parse(typeof e.data === 'string' ? e.data : new TextDecoder().decode(e.data)), c = m.serverContent || {}; if (m.setupComplete) ready(); heard += c.inputTranscription?.text || ''; if (m.toolCall || c.modelTurn || c.turnComplete) end = true; };
  ws.onclose = e => { why = `${e.code} ${e.reason}`; end = true; ready(); }; ws.onerror = () => {};
  await open; const quiet = Buffer.alloc(3200), mic = b => send({ realtimeInput: { audio: { data: b.toString('base64'), mimeType: 'audio/pcm;rate=16000' } } });
  for (let i = -3; i * 3200 < pcm.length && !end; i++) { mic(i < 0 ? quiet : pcm.subarray(i * 3200, i * 3200 + 3200)); await pause(95); }
  for (let i = 0; i < 80 && !end; i++) { mic(quiet); await pause(100); }
  await pause(why ? 0 : 400); ws.close(); return heard.trim() || (why && `(${why})`);
}

const jobs = words.filter(w => existsSync(voice(w))).flatMap(w => Object.keys(lists).map(l => ({ w, l }))), all = [...jobs];
await Promise.all([1, 2, 3, 4, 5, 6].map(async () => { for (let j; (j = jobs.shift());) { j.got = await hear(readFileSync(voice(j.w)), lists[j.l]).catch(e => `(${e.message})`); j.off = off(plain(j.w), plain(j.got)); } }));
for (const w of new Set(all.map(j => j.w))) { const its = all.filter(j => j.w === w); if (its.some(j => j.off > 0.1)) console.log(`${w}\n` + its.map(j => `   ${j.l.padEnd(6)} ${j.off.toFixed(2)}  ${j.got}`).join('\n')); }
for (const l of Object.keys(lists)) { const its = all.filter(j => j.l === l); console.log(`${l.padEnd(6)} ${its.length} commands · ${(its.reduce((a, j) => a + j.off, 0) / its.length * 100).toFixed(1)}% of the letters off · ${its.filter(j => j.off > 0.1).length} heard clearly wrong`); }
