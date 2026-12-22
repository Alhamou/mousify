#!/usr/bin/env python3
"""Tests the understanding alone: the same scenarios, a real model, but the pages run in a hidden Chrome (brain.mjs).

    npm install --prefix /tmp/mousify-brain playwright-core         once; it uses the installed Google Chrome
    python3 tools/live/brain.py --model gemini-3.8-flash            every scenario, six at a time, about four minutes
    python3 tools/live/brain.py --model gemini-3.8-live orders ads  only these groups or scenarios
    python3 tools/live/brain.py --model gemini-3.8-live --voice     the commands are spoken, as people do it
    python3 tools/live/brain.py                                     the scripted model: checks the scenarios, costs nothing
    python3 tools/live/brain.py --model script-live                 the same over the Live API

Nothing on the screen moves, so you can keep working. It needs GEMINI_API_KEY and costs real tokens (printed at the end).
"""
import argparse
import json
import os
import queue
import re
import subprocess
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import serve                                                    # noqa: E402
from run import ROOT, address, judge, said_in                   # noqa: E402
from scenarios import SCENARIOS                                 # noqa: E402
from script import Script                                       # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
PRICES = {      # $ per million tokens: in, in from the cache, out (ai.google.dev, December 2026; gemini-3.8-flash doubles in January)
    "gemini-3.8-flash": (0.75, 0.075, 3.75), "gemini-helium": (1.5, 0.075, 7.5), "gemini-live-1": (0.75, 0.0375, 4.5),
    "gemini-3.8-live": (0.75, 0.75, 4.5), "gemini-4-live": (0.75, 0.75, 4.5), "gemini-3.5-flash-lite": (0.3, 0.03, 2.5)}
SOUND = (3.0, 12.0)                                             # what Live models hear and say


class Lane(threading.Thread):
    """One hidden browser with a test website of its own."""

    def __init__(self, n, opt, todo, results):
        super().__init__(daemon=True)
        self.opt, self.todo, self.results, self.port, self.lab = opt, todo, results, opt.port + n, serve.Lab()
        self.lab.model = opt.scripted                           # until the first scenario brings its script
        serve.start(self.port, self.lab)
        env = {**os.environ, "PORT": str(self.port), "BRAIN_PROMPT": opt.prompt, "BRAIN_MODEL": opt.model, "BRAIN_THINKING": opt.thinking or "", "BRAIN_EYES": opt.eyes or "",
               "NODE_PATH": os.pathsep.join(filter(None, [os.environ.get("NODE_PATH"), "/tmp/mousify-brain/node_modules"]))}
        if opt.voice:
            env["BRAIN_VOICE"] = opt.voice
        if opt.chrome:
            env["BRAIN_CHROME"] = "1"
        self.node = subprocess.Popen(["node", os.path.join(HERE, "brain.mjs")], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=env)

    def ask(self, job):
        self.node.stdin.write(json.dumps(job) + "\n")
        self.node.stdin.flush()
        line = self.node.stdout.readline()
        if not line:
            raise RuntimeError("the browser stopped")
        return json.loads(line)

    def run(self):
        while True:
            try:
                s = self.todo.get_nowait()
            except queue.Empty:
                self.node.stdin.close()
                return
            r = self.play(s)
            self.results.append(r)
            print(f"{'PASS' if r['ok'] else 'FAIL'}  {s.id:<20} {r['steps']:>2} steps {r['secs']:>5.1f} s  " + "; ".join(r["wrong"]), flush=True)

    def play(self, s):
        script = Script(s) if self.opt.scripted else None
        url = address(s.url, self.lab.run + 1)
        self.lab.begin(url, s.seed)
        self.lab.model = script
        self.ask({"goto": url, "disk": s.disk})
        end = time.time() + 10
        while not self.lab.ready and time.time() < end:
            time.sleep(0.03)
        records = self.ask({"say": s.say, "approve": s.approve is not False})
        for r in records:
            r["end_call"] = r["end"]
        state = lambda: {**self.lab.snapshot()["state"], "disk": records[-1].get("disk") if records else None}
        for _ in range(8):                                      # the page's last report may still be on its way
            wrong = judge(s, records, state(), script)
            if not wrong:
                break
            time.sleep(0.15)
        return {"id": s.id, "ok": not wrong, "wrong": wrong, "steps": sum(r["steps"] for r in records), "secs": sum(r["secs"] for r in records),
                "said": [said_in(r) for r in records], "state": state(), "records": records}


def report(results, opt):
    order = [s.id for s in SCENARIOS]
    results.sort(key=lambda r: order.index(r["id"]))
    for r in results:
        if r["ok"] and not opt.show:
            continue
        print(f"\n── {'PASS' if r['ok'] else 'FAIL'} {r['id']}: {'; '.join(r['wrong'])}")
        for c in r["records"]:
            print(f"   «{c['say']}»" + (f" heard as «{c['heard']}»" if "heard" in c else "") + f" → {c['end']}: {said_in(c)[:300]}")
            if c.get("intent"):
                print(f"      intent: {c['intent']} | {c['kind']} | target: {c['target']} | done when: {c['done_when']}")
            for line in c["trail"]:
                print("      " + line)
        print("   state:", json.dumps(r["state"], ensure_ascii=False)[:400])
    groups = {}
    for r in results:
        groups.setdefault(r["id"].split("-")[0], []).append(r["ok"])
    print("\n" + "  ".join(f"{g} {sum(v)}/{len(v)}" for g, v in groups.items()))
    n = max(1, len(results))
    tokens = {k: sum(c["tokens"].get(k, 0) for r in results for c in r["records"]) for k in ("in", "cached", "out", "heard", "spoken", "guessed")}
    price, eyes = PRICES.get(opt.model, (0, 0, 0)), {k: sum(c.get("eyes", {}).get(k, 0) for r in results for c in r["records"]) for k in ("looks", "ms", "in", "out")}
    cost = ((tokens["in"] - tokens["cached"]) * price[0] + tokens["cached"] * price[1] + tokens["out"] * price[2]) / 1e6
    if not opt.scripted:
        cost += (tokens["heard"] * (SOUND[0] - price[0]) + tokens["spoken"] * (SOUND[1] - price[2])) / 1e6
        look = PRICES.get(opt.eyes or "gemini-3.5-flash-lite", (0, 0, 0))
        eyes["cost"] = (eyes["in"] * look[0] + eyes["out"] * look[2]) / 1e6
        cost += eyes["cost"]
    model = [c["model"] for r in results for c in r["records"] if c.get("model")]
    turns, ms, again = (sum(m[k] for m in model) for k in ("turns", "ms", "again"))
    guards = {}
    for r in results:
        for c in r["records"]:
            for g in c["guards"]:
                guards[g] = guards.get(g, 0) + 1
    print(f"{opt.model}: {sum(r['ok'] for r in results)}/{len(results)} passed · per scenario {sum(r['steps'] for r in results) / n:.1f} steps, "
          f"{sum(r['secs'] for r in results) / n:.1f} s · tokens in {tokens['in']:,} (cached {tokens['cached']:,}), out {tokens['out']:,} ≈ ${cost:.2f}")
    if tokens["guessed"] and not opt.scripted:
        print(f"(reckoned for {tokens['guessed']} of {turns} answers: Live doesn't tell what a command took that ends with answer or done)")
    if turns:
        print(f"the model: {ms / turns / 1000:.1f} s per answer, the slowest {max(m['slowest'] for m in model) / 1000:.1f} s, {again} tries again because it was busy")
    if eyes["looks"] and "cost" in eyes:
        print(f"the eyes: {eyes['looks']} looks, {eyes['ms'] / eyes['looks'] / 1000:.1f} s and ${eyes['cost'] / eyes['looks']:.4f} each")
    if guards:
        print("guards:", ", ".join(f"{k} ×{v}" for k, v in sorted(guards.items(), key=lambda x: -x[1])))


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("ids", nargs="*", help="scenarios or groups (default: all)")
    ap.add_argument("--model", default="script", help="a Gemini model: *live* models over the Live API, the others over generateContent")
    ap.add_argument("--eyes", help="Live models: what looks at the pictures for them (default: gemini-3.5-flash-lite)")
    ap.add_argument("--thinking", help="thinking level (default: low for generateContent, none for Live)")
    ap.add_argument("--jobs", type=int, default=6)
    ap.add_argument("--repeat", type=int, default=1)
    ap.add_argument("--port", type=int, default=8800)
    ap.add_argument("--chrome", action="store_true", help="the installed Google Chrome instead of Playwright's own browser")
    ap.add_argument("--show", action="store_true", help="print the steps of the passed ones, too")
    ap.add_argument("--bin", default=os.path.join(ROOT, "build/Mousify.app/Contents/MacOS/Mousify"))
    ap.add_argument("--prompt", help="a saved `Mousify --prompt` instead of asking the app")
    ap.add_argument("--voice", nargs="?", const="/tmp/mousify-voice", help="say the commands instead of typing them; the speech is made once and kept in this folder")
    ap.add_argument("--hear", nargs="?", const="now,names,none", metavar="LISTS", help="only: what the Live model hears, with and without Mousify's word list (uses the speech that --voice has made)")
    ap.add_argument("--pictures", action="store_true", help="let it look at the page as a picture, too")
    ap.add_argument("--out", help="write the results to this file")
    opt = ap.parse_args()
    opt.scripted = opt.model.startswith("script")
    if not opt.prompt:
        opt.prompt = f"/tmp/mousify-prompt-{os.getpid()}.json"
        with open(opt.prompt, "wb") as f:
            f.write(subprocess.run([opt.bin, "--prompt"], env={**os.environ, "MOUSIFY_PICTURES": "1" if opt.pictures else "0", "MOUSIFY_ENGINE": "live" if "live" in opt.model else "flash"},
                                   stdout=subprocess.PIPE, check=True).stdout)
    if opt.hear:
        with open(opt.prompt, encoding="utf-8") as f:
            now = json.load(f).get("vocabulary") or []
        lists = {"now": now, "names": [w for w in now if re.search("[A-Za-z]", w) or w in ("كروم", "سفاري", "فيسبوك", "يوتيوب", "واتساب", "جيميل")], "none": []}
        lists = {k: lists[k] for k in opt.hear.split(",")}
        words = list(dict.fromkeys(w for s in SCENARIOS if not opt.ids or s.id in opt.ids or s.group in opt.ids for w in s.say))
        sys.exit(subprocess.run(["node", os.path.join(HERE, "hear.mjs")], input=json.dumps({"words": words, "lists": lists}).encode(),
                                env={**os.environ, "BRAIN_MODEL": opt.model, "BRAIN_VOICE": opt.voice or "/tmp/mousify-voice"}).returncode)
    todo, results = queue.Queue(), []
    for s in [s for s in SCENARIOS if (not opt.ids or s.id in opt.ids or s.group in opt.ids) and not s.app and not s.note and (not opt.scripted or s.solve is not None)] * opt.repeat:
        todo.put(s)
    lanes = [Lane(n, opt, todo, results) for n in range(min(opt.jobs, todo.qsize()))]
    for t in lanes:
        t.start()
    for t in lanes:
        t.join()
    report(results, opt)
    if opt.out:
        with open(opt.out, "w", encoding="utf-8") as f:
            json.dump(results, f, ensure_ascii=False, indent=1)
    sys.exit(0 if results and all(r["ok"] for r in results) else 1)


if __name__ == "__main__":
    main()
