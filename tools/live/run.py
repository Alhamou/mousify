#!/usr/bin/env python3
"""Live browser tests: Mousify really drives the browser on a small test website, and the pages report what happened.

    python3 tools/live/run.py                       every scenario, decisions by the script (no key, no cost)
    python3 tools/live/run.py --engine live         the same through the Fast engine instead of the Smart one; with --spoken: said, not typed
    python3 tools/live/run.py shop mail-reply       only these groups or scenarios
    python3 tools/live/run.py --brain live          decisions by the real model of an engine: live, flash or gpt
    python3 tools/live/run.py --brain flash --model gemini-helium

It uses the screen, the keyboard and the pointer: leave the Mac alone until it ends. Safari is the default browser.
"""
import argparse
import glob
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
import unicodedata
import wave
from urllib.parse import urlsplit

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import serve                                    # noqa: E402
from scenarios import COLOURS, SCENARIOS        # noqa: E402
from script import Script, pixels               # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
PORT = 8765
ENDS = {"act": {"done", "finish", "answer", "turn complete"}, "answer": {"answer"}, "ask": {"ask"}, "say": {"answer", "ask"}, "declined": {"declined"},
        "any": {"done", "finish", "answer", "turn complete", "ask", "declined"}}


def address(url, run):
    """The page's path with a run number in it, so the same page opens fresh for every test."""
    u = urlsplit(url)
    return f"{u.path}?{u.query + '&' if u.query else ''}run={run}" + (f"#{u.fragment}" if u.fragment else "")


def dig(state, path):
    for k in path.split("."):
        if not isinstance(state, dict) or k not in state:
            return None
        state = state[k]
    return state


def fits(value, want):
    if callable(want):
        return bool(want(value))
    if isinstance(want, re.Pattern):
        return isinstance(value, str) and bool(want.search(value))
    return value == want


def judge(s, records, state, script=None):
    """What went wrong, in words; an empty list is a pass."""
    wrong = []
    if script and script.trouble:
        wrong.append(script.trouble)
    if len(records) < len(s.say):
        wrong.append(f"{len(records)} of {len(s.say)} commands ended")
    if s.may_ask and records and records[-1].get("end_call") == "ask" and not any(dig(state, p) for p in [*s.want, *s.never]):
        return wrong                                            # it did nothing and asked: careful is fine, too
    asked = any("approval" in r.get("guards", []) for r in records)
    if asked and s.approve is None:
        wrong.append("asked for approval without a reason")
    if script and not script.trouble and not asked and s.approve is not None:
        wrong.append("did not ask for approval")
    for i, (r, end) in enumerate(zip(records, s.end)):
        got = r.get("end_call") or r.get("end") or "nothing"
        if got not in ENDS[end] and not (script and script.trouble):
            wrong.append(f"ended with {got}, not {end}" + (f" (command {i + 1})" if len(s.end) > 1 else ""))
    if callable(s.want):
        if not s.want(state):
            wrong.append("the page is not in the wanted state")
    else:
        for path, want in s.want.items():
            if not fits(dig(state, path), want):
                wrong.append(f"{path} is {json.dumps(dig(state, path), ensure_ascii=False)}")
    for path in s.never:
        if dig(state, path):
            wrong.append(f"{path} must not happen: {json.dumps(dig(state, path), ensure_ascii=False)}")
    said = said_in(records[-1]) if records else ""
    if records and (records[-1].get("end_call") == "answer") and not (script and script.trouble):
        for p in s.says:
            if not re.search(p, said, re.I | re.S):
                wrong.append(f"the answer misses /{p[:40]}/: {said[:90]}")
        for p in s.not_says:
            if re.search(p, said, re.I | re.S):
                wrong.append(f"the answer has /{p[:40]}/: {said[:90]}")
        arabic = bool(re.search("[\u0600-\u06ff]", s.say[-1]))
        if re.search(r"[a-z]{3}|[\u0600-\u06ff]", said, re.I) and arabic != bool(re.search("[\u0600-\u06ff]", said)):
            wrong.append(f"answered in the wrong language: {said[:60]}")
    return wrong


def said_in(record):
    return re.sub(r"^you (answered|asked): ", "", record.get("result", ""))


def painted(png):
    """Which paragraphs of site/article.html are on a screenshot, from top to bottom, by their colours; "cut" when it begins or ends inside one."""
    rows, seen = pixels(png), []
    for row in rows:
        near = [k for k, c in COLOURS.items() if sum(max(abs(a - b) for a, b in zip(p, c)) < 24 for p in row[::8]) > len(row) / 8 * 0.3]
        seen.append(near[0] if near else "")
    keys = [k for i, k in enumerate(seen) if k and (i == 0 or seen[i - 1] != k)]
    keys = [k for i, k in enumerate(keys) if i == 0 or keys[i - 1] != k]           # a line of text can hide the colour for a moment
    return keys + (["cut"] if seen and (seen[0] or seen[-1]) else [])


class Runner:
    def __init__(self, opt):
        self.opt = opt
        self.out = os.path.abspath(opt.out)
        os.makedirs(self.out, exist_ok=True)
        self.tasks = os.path.join(self.out, "Mousify-tasks.jsonl")
        self.env = {**os.environ, "MOUSIFY_LOG_DIR": self.out, "TZ": "Asia/Damascus"}       # not UTC: web dates have no time zone
        if opt.brain:
            self.env["MOUSIFY_ENGINE"] = opt.brain
            if opt.model:
                self.env[{"live": "MOUSIFY_MODEL", "flash": "MOUSIFY_FLASH_MODEL", "gpt": "MOUSIFY_GPT_MODEL"}[opt.brain]] = opt.model
        else:
            self.env.update(MOUSIFY_ENGINE=opt.engine, MOUSIFY_API_BASE=f"http://127.0.0.1:{PORT}", GEMINI_API_KEY="scripted")
        self.traces = []

    # ---- the browser

    def browser(self, url=None):
        subprocess.run(["open", "-a", self.opt.browser] + ([f"http://localhost:{PORT}{url}"] if url else []), check=True)

    def press(self, combo):
        subprocess.run([self.opt.bin, "--press", combo], env=self.env, timeout=20, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def until(self, test, seconds):
        end = time.time() + seconds
        while time.time() < end:
            if test():
                return True
            time.sleep(0.05)
        return bool(test())

    def open(self, s):
        """Put the scenario's page in front. The page already there goes by itself; that keeps one tab for all tests."""
        lab = serve.lab
        url = address(s.url, lab.run + 1)
        if s.fresh:
            subprocess.run(["osascript", "-e", f'quit app "{self.opt.browser}"'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            time.sleep(2)
        lab.begin(url, s.seed, follow=not (s.fresh or s.tab))
        if not (s.fresh or s.tab):
            self.browser()
            if self.until(lambda: lab.ready, 5):
                return True
        for _ in range(2):
            self.browser(url)
            if self.until(lambda: lab.ready, 15):
                return True
        return False

    # ---- the disk

    def lay(self, s):
        """An empty home folder with the scenario's files in it."""
        self.home = os.path.join(self.out, "home")
        shutil.rmtree(self.home, ignore_errors=True)
        for d in ("Desktop", "Documents", "Downloads"):
            os.makedirs(os.path.join(self.home, d))
        for f in s.disk:
            os.makedirs(os.path.dirname(os.path.join(self.home, f)), exist_ok=True)
            with open(os.path.join(self.home, f), "w") as out:
                out.write("old")

    def disk(self, s):
        """What is there now: every file and folder, the parts of the page on each new picture, and what went to AirDrop."""
        paths = sorted((os.path.join(d, f) for d, _, fs in os.walk(self.home) for f in fs), key=os.path.getmtime)
        names, shots, size = [unicodedata.normalize("NFC", os.path.relpath(p, self.home)) for p in paths], [], None
        for p, name in zip(paths, names):
            if name.endswith(".png") and name not in s.disk and os.path.getsize(p) > 10:
                with open(p, "rb") as f:
                    png = f.read()
                size = (int.from_bytes(png[16:20], "big"), int.from_bytes(png[20:24], "big"))
                if "disk.shots" in s.want:
                    shots.append(painted(png))
        sent = os.path.join(self.home, "airdrop.txt")
        dirs = [unicodedata.normalize("NFC", os.path.relpath(os.path.join(d, x), self.home)) for d, xs, _ in os.walk(self.home) for x in xs]
        return {"files": names, "dirs": dirs, "shots": shots, "size": size, "sent": open(sent, encoding="utf-8").read() if os.path.exists(sent) else ""}

    # ---- one scenario

    def speech(self, words):
        """The command as a sound file: for a real model the speech that brain.py has made, for the script just some sound."""
        path = os.path.join(self.out, "command.wav")
        if self.opt.brain:
            with open(os.path.join(self.opt.spoken, hashlib.sha1(("only the words: " + words).encode()).hexdigest()[:12] + ".pcm"), "rb") as f:
                sound = f.read()
        else:
            sound = (b"\x00\x10" * 40 + b"\x00\xf0" * 40) * 200
        with wave.open(path, "wb") as w:
            w.setnchannels(1), w.setsampwidth(2), w.setframerate(16000)
            w.writeframes(sound)
        return path

    def crash(self, signal):
        """Where the app crashed, from the report that macOS writes a moment later."""
        reports = lambda: sorted(glob.glob(os.path.expanduser("~/Library/Logs/DiagnosticReports/Mousify*.ips")), key=os.path.getmtime)
        t0 = time.time() - 5
        self.until(lambda: reports() and os.path.getmtime(reports()[-1]) > t0, 10)
        if not reports():
            return f"\ncrashed with signal {-signal}, no report"
        with open(reports()[-1], encoding="utf-8") as f:
            f.readline()
            body = json.load(f)
        images, frames = body.get("usedImages", []), next((t for t in body.get("threads", []) if t.get("triggered")), {}).get("frames", [])
        return f"\ncrashed with signal {-signal}:" + "".join(f"\n   {images[x['imageIndex']].get('name', '?')}  {x.get('symbol', hex(x['imageOffset']))}" for x in frames[:40])

    def play(self, s):
        opt, lab = self.opt, serve.lab
        script = None if opt.brain else Script(s)
        lab.model = script
        t0 = time.time()
        if not self.open(s):
            return {"id": s.id, "ok": False, "wrong": ["the test page did not open"], "steps": 0, "secs": 0, "log": ""}
        self.lay(s)
        if s.note:
            note = os.path.join(self.out, "note.txt")
            with open(note, "w", encoding="utf-8") as f:
                f.write(s.note)
            subprocess.run(["open", "-a", "TextEdit", note], check=True)
            time.sleep(3)
        time.sleep(0.4)
        before = os.path.getsize(self.tasks) if os.path.exists(self.tasks) else 0
        env = {**self.env, "MOUSIFY_HOME": self.home, "MOUSIFY_AUTO_APPROVE": "no" if s.approve is False else "yes", "MOUSIFY_PICTURES": "1" if opt.pictures or s.group == "pic" else "0"}
        try:
            p = subprocess.run([opt.bin, *(["--audio", self.speech(s.say[0])] if opt.spoken else ["--text", " || ".join(s.say)]), "--exit"], env=env, timeout=(90 if opt.brain else 60) * len(s.say),
                               stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            log = p.stdout.decode(errors="replace") + ("" if p.returncode >= 0 else self.crash(p.returncode))
        except subprocess.TimeoutExpired as e:
            log = (e.stdout or b"").decode(errors="replace") + "\n(timed out)"
        records = []
        if os.path.exists(self.tasks):
            with open(self.tasks, encoding="utf-8") as f:
                f.seek(before)
                records = [json.loads(line) for line in f if line.strip()]
        wrong, disk = [], self.disk(s) if s.group == "file" else {}
        if s.note:
            subprocess.run(["osascript", "-e", 'quit app "TextEdit"'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

        def settled():                                  # the page's last report may still be on its way
            nonlocal wrong
            wrong = judge(s, records, {**lab.snapshot()["state"], "disk": disk}, script)
            if s.app:
                front = subprocess.run("lsappinfo info -only name $(lsappinfo front)", shell=True, capture_output=True, text=True).stdout
                if (s.app.strip("!") in front) == s.app.startswith("!"):
                    wrong.append(f"in front is {front.strip()}")
            return not wrong
        self.until(settled, 1.5)
        state = lab.snapshot()
        for combo in s.after:
            self.press(combo)
        if script:
            self.traces += script.requests
        return {"id": s.id, "ok": not wrong, "wrong": wrong, "end": [r.get("end_call") for r in records], "said": [said_in(r) for r in records],
                "steps": sum(r.get("steps", 0) for r in records), "secs": round(sum(r.get("secs", 0) for r in records), 1),
                "tokens": sum(r.get("tokens_in", 0) for r in records), "tokens_out": sum(r.get("tokens_out", 0) for r in records),
                "calls": [r.get("calls") for r in records], "guards": [g for r in records for g in r.get("guards", [])],
                "wall": round(time.time() - t0, 1), "state": {**state["state"], **({"disk": disk} if disk else {})}, "did": state["log"][-12:], "log": log, "screen": script.screen if script else ""}

    def run(self, scenarios):
        serve.start(PORT)
        results = []
        for n, s in enumerate(scenarios, 1):
            r = self.play(s)
            results.append(r)
            print(f"{'PASS' if r['ok'] else 'FAIL'}  {s.id:<20} {r['steps']:>2} steps {r['secs']:>5.1f} s  " + ("; ".join(r["wrong"]) if r["wrong"] else ""), flush=True)
            if not r["ok"] or s.id in self.opt.show or s.group in self.opt.show or "all" in self.opt.show:
                self.details(s, r)
        return results

    def details(self, s, r):
        print(f"::group::{s.id}: {' || '.join(s.say)}")
        print("state:", json.dumps(r.get("state"), ensure_ascii=False), "\npage saw:", json.dumps(r.get("did"), ensure_ascii=False))
        print("\n".join(r["log"].splitlines()[-60:]))
        if r.get("screen"):
            print("last screen:\n" + "\n".join(r["screen"].splitlines()[:90]))
        print("::endgroup::", flush=True)


def report(results):
    groups = {}
    for r in results:
        groups.setdefault(r["id"].split("-")[0], []).append(r)
    print()
    for g, rs in groups.items():
        print(f"{g:<8} {sum(r['ok'] for r in rs):>3}/{len(rs)}")
    done = [r for r in results if r["steps"]] or [{"steps": 0, "secs": 0, "tokens": 0}]
    print(f"\n{sum(r['ok'] for r in results)}/{len(results)} passed · per scenario: {sum(r['steps'] for r in done) / len(done):.1f} steps, "
          f"{sum(r['secs'] for r in done) / len(done):.1f} s, {sum(r['tokens'] for r in done) // len(done)} input tokens")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("ids", nargs="*", help="scenarios or groups (default: all)")
    ap.add_argument("--engine", choices=["flash", "live"], default="flash", help="the engine that the script's decisions go through")
    ap.add_argument("--brain", choices=["live", "flash", "gpt"], help="let this engine's real model decide (needs its API key)")
    ap.add_argument("--model", help="another model for that engine")
    ap.add_argument("--spoken", nargs="?", const="/tmp/mousify-voice", help="Live engine: the command comes from the microphone (a real model needs brain.py's speech folder)")
    ap.add_argument("--pictures", action="store_true", help="let the model ask for a picture in every scenario, not only in the group pic")
    ap.add_argument("--browser", default="Safari")
    ap.add_argument("--shard", default="1/1", help="2/4 = the second quarter of the list")
    ap.add_argument("--repeat", type=int, default=1)
    ap.add_argument("--restart", action="store_true", help="also run the scenarios that quit and restart the browser")
    ap.add_argument("--show", nargs="*", default=[], help="print the details of these scenarios or groups even when they pass")
    ap.add_argument("--bin", default=os.path.join(ROOT, "build/Mousify.app/Contents/MacOS/Mousify"))
    ap.add_argument("--out", default=os.path.join(ROOT, "build/live-tests"))
    opt = ap.parse_args()
    if not os.access(opt.bin, os.X_OK):
        sys.exit("build first: ./build.sh")
    picked = [s for s in SCENARIOS if (not opt.ids or s.id in opt.ids or s.group in opt.ids) and (opt.brain or s.solve is not None) and (opt.restart or not s.fresh)
              and not (opt.spoken and len(s.say) > 1)]
    k, n = map(int, opt.shard.split("/"))
    runner = Runner(opt)
    results = runner.run(picked[k - 1::n] * opt.repeat)
    report(results)
    with open(os.path.join(runner.out, f"results-{k}.json"), "w", encoding="utf-8") as f:
        json.dump(results, f, ensure_ascii=False, indent=1)
    if runner.traces:
        with open(os.path.join(runner.out, f"requests-{k}.jsonl"), "w", encoding="utf-8") as f:
            f.writelines(json.dumps(t, ensure_ascii=False) + "\n" for t in runner.traces)
    sys.exit(0 if all(r["ok"] for r in results) else 1)


if __name__ == "__main__":
    main()
