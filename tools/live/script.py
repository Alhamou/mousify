"""A model that always decides right: it plays a scenario's `solve` steps through one of Mousify's engines.

Mousify sends it the same requests a real model gets (serve.py), and it answers with the same function calls. It only
knows what Mousify tells it: an element that is not in the SCREEN text can't be clicked. So when a scenario fails here, the
eyes (ScreenMap) or the hands (Actions) are to blame, not the understanding.
"""
import base64
import json
import os
import re
import subprocess
import tempfile

LINE = re.compile(r'^(\d+) (\S+) "([^"]*)"(?: = "([^"]*)")?(?: in "([^"]*)")?((?: \[[^\]]*\])*)(?: @(-?\d+),(-?\d+))?$')
PASSIVE = {"text", "h", "img", "row", "cell"}


class Lost(Exception):
    """The next step can't be done with what is on screen."""


def pixels(jpeg):
    """A picture (JPEG or PNG) as rows of (r, g, b), without an imaging library: macOS turns it into a plain bitmap first."""
    with tempfile.TemporaryDirectory() as d:
        a, b = os.path.join(d, "a.jpg"), os.path.join(d, "b.bmp")
        with open(a, "wb") as f:
            f.write(jpeg)
        subprocess.run(["sips", "-s", "format", "bmp", a, "--out", b], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        with open(b, "rb") as f:
            raw = f.read()
    num = lambda at, n: int.from_bytes(raw[at:at + n], "little", signed=True)
    start, w, h, size = num(10, 4), num(18, 4), num(22, 4), num(28, 2) // 8
    line = (w * size + 3) // 4 * 4
    rows = [[tuple(raw[start + y * line + x * size + k] for k in (2, 1, 0)) for x in range(w)] for y in range(abs(h))]
    return rows if h < 0 else rows[::-1]


def norm(s): return re.sub(r"\s+", " ", s or "").strip().lower()


class Item:
    def __init__(self, m):
        self.id, self.role, self.label, self.value, self.place, self.state = int(m[1]), m[2], m[3], m[4] or "", m[5] or "", m[6]
        self.x, self.y = int(m[7] or 0), int(m[8] or 0)


class Script:
    def __init__(self, scenario):
        self.s = scenario
        self.players = {}                 # command number -> generator
        self.screen, self.page, self.items, self.away = "", "", [], ""
        self.picture, self.words = None, ""      # the last picture it was given, and what is written on it
        self.wanted = None                # what the eyes will be asked for: a patch of a colour
        self.trouble = None               # why the script could not go on
        self.requests = []                # (what the model saw, what it should do): replayed against real models
        self.tools = {}

    # ---- the conversation

    def __call__(self, body):
        if "tools" not in body:
            return self.eyes(body)
        self.tools = {f["name"]: f for g in body.get("tools", []) for f in g.get("functionDeclarations", [])}
        self.live = "generationConfig" not in body              # LiveSession, as serve.py hands it on
        number, given = self.read(body["contents"])
        self.given = given
        fresh = number not in self.players
        if fresh:
            self.players[number] = self.play(self.s.solve[min(number, len(self.s.solve) - 1)])
            self.told = False             # whether it has said what it understood
        try:
            name, args = next(self.players[number]) if fresh else self.players[number].send(given)
        except StopIteration:
            name, args = "done", {}
        calls = args if name == "together" else [(name, args)]
        if not self.told and name != "together":
            last, self.told = self.s.solve[min(number, len(self.s.solve) - 1)][-1]["do"], True
            calls = [(name, {**args, "intent": self.s.intent or self.s.say[number], "kind": "question" if last == "answer" else "action", "target": "as said", "done_when": "it is done", "heard": self.s.say[number]})]
        self.requests.append({"scenario": self.s.id, "contents": body["contents"], "expect": {"name": calls[-1][0], "args": calls[-1][1]}})
        size = len(json.dumps(body, ensure_ascii=False))
        return {"candidates": [{"content": {"role": "model", "parts": [{"functionCall": {"id": f"c{len(self.requests)}-{n}", "name": name, "args": args}} for n, (name, args) in enumerate(calls)]}}],
                "usageMetadata": {"promptTokenCount": size // 4, "candidatesTokenCount": 30}}

    def eyes(self, body):
        """The Live engine gets no pictures: it asks about them, and is told what is there and where."""
        picture, ask = body["contents"][0]["parts"]
        jpeg, again = base64.b64decode(picture["inlineData"]["data"]), "Where exactly" in ask["text"]       # a second look, at the part around the first point
        if not again:
            self.picture, self.words = jpeg, ask["text"].partition("\nwords:\n")[2]
        x, y = self.patch(*self.wanted, part=jpeg if again else None) if self.wanted and "Where" in ask["text"] else (750, 250)
        point = {} if again and not self.wanted else {"point": [y, x]}
        return {"candidates": [{"content": {"role": "model", "parts": [{"text": json.dumps({"seen": "what was asked", **point})}]}}],
                "usageMetadata": {"promptTokenCount": 500, "candidatesTokenCount": 20}}

    def read(self, contents):
        """Which command this is about, and the answer to our last call; keeps the newest screen."""
        spoken, given, voices, past, self.answers = "", {}, 0, 0, []
        for turn in contents:
            if any("functionResponse" in p for p in turn.get("parts", [])):
                self.answers = [p["functionResponse"].get("response", {}) for p in turn["parts"] if "functionResponse" in p]       # to a turn of several calls
            for part in turn.get("parts", []):
                text = part.get("text", "")
                voices += part.get("inlineData", {}).get("mimeType", "").startswith("audio/")
                if text.startswith("MEMORY"):
                    past = text.count("user said: «")
                if "SCREEN app=" in text:
                    self.look(text[text.index("SCREEN app="):].split("\n\nCOMMAND")[0])
                if "COMMAND (" in text:
                    spoken = text.rsplit("): ", 1)[-1].strip()
                if "functionResponse" in part:
                    given = part["functionResponse"].get("response", {})
                    for p in part["functionResponse"].get("parts", []):
                        self.picture = base64.b64decode(p["inlineData"]["data"])
        if str(given.get("screen", "")).startswith("SCREEN"):
            self.look(given["screen"])
        return (past + voices - 1 if voices else self.s.say.index(spoken) if spoken in self.s.say else 0), given

    def look(self, screen):
        self.screen = screen
        lines = screen.split("\n")[1:]
        self.items = [Item(m) for m in map(LINE.match, lines) if m]
        self.away = norm(" ".join(line for line in lines if line.startswith(("ABOVE", "BELOW"))))

    # ---- the steps

    def play(self, steps):
        try:
            for st in steps:
                yield from getattr(self, "do_" + st["do"])(st)
        except Lost as e:
            self.trouble = str(e)
            yield "answer", {"text": f"SCRIPT: {e}"}

    def call(self, name, args, refuse=False, sure=False):
        given = yield name, args
        if not refuse and not sure and "make the same call again" in given.get("error", ""):      # it is sure
            given = yield name, args
        if ("error" in given) != refuse:
            raise Lost(f"{name} {args.get('label', args.get('text', ''))}: {given.get('error', 'was not refused')}")
        return given

    def spot(self, on, near=None, role=None, n=1):
        """The element a careful person would pick, or None when it is not on screen."""
        if isinstance(on, int):                                 # the n-th icon without a name (after the text `near`)
            home = next((it.id for it in self.items if norm(near) in norm(it.label)), None) if near else 0
            bare = [it for it in self.items if it.label == "icon" and home is not None and it.id > home]
            return bare[on - 1] if len(bare) >= on else None
        want, best = norm(on), {}
        for it in self.items:
            label = norm(it.label)
            bare = re.sub(r"^icon:", "", re.sub(r" \[(on|off)\]$", "", label.split("=")[0]))
            rank = 0 if want in (label, bare) else 1 if label.startswith(want) else 2 if want in label else None
            if rank is not None and (role is None or it.role == role):
                best.setdefault((rank, it.role in PASSIVE), []).append(it)
        if not best:
            return None
        found = best[min(best)]
        if near:
            home = [it for it in self.items if norm(near) in norm(it.label)]
            inside = [it for it in found if norm(near) in norm(it.place)]
            if inside:
                return inside[0]
            for h in home:                                    # same row first, then the next one in reading order
                row = [it for it in found if abs(it.y - h.y) < 16] or [it for it in found if it.id > h.id and it.y - h.y < 120]
                if row:
                    return min(row, key=lambda it: (abs(it.x - h.x) if abs(it.y - h.y) < 16 else 0, it.id))
            return None
        return found[n - 1] if len(found) >= n else None

    def find(self, on, near=None, role=None, n=1):
        """Not in view: go to the text, wait for a late page, scroll on. That is what a person would try, too."""
        for way in ("scroll_to", "wait", "bottom", "scroll_to", "wait", "bottom", "scroll_to", None):
            it = self.spot(on, near, role, n)
            if it:
                return it
            if way == "scroll_to":
                yield "scroll_to", {"text": near or str(on)}
            elif way == "wait":
                yield "wait", {"seconds": 1.5}
            elif way == "bottom":
                yield "scroll", {"direction": "bottom"}
        raise Lost(f"not on screen: {on}" + (f" next to {near}" if near else ""))

    def knows(self, tool, word):
        return word in json.dumps(self.tools.get(tool, {}))

    def do_click(self, st):
        more, refuse = {k: True for k in ("double", "right", "finish") if st.get(k)}, bool(st.get("refuse"))
        known = not isinstance(st["on"], int) and norm(st["on"]) in self.away and norm(st.get("near")) in self.away
        if self.knows("click", "near") and known and not self.spot(st["on"], st.get("near"), st.get("role")):
            near = {"near": st["near"]} if st.get("near") else {}               # known to be further down: no need to scroll first
            yield from self.call("click", {"label": st["on"], **near, **more}, refuse)
            return
        it = yield from self.find(st["on"], st.get("near"), st.get("role"), st.get("n", 1))
        yield from self.call("click", {"id": it.id, "label": st.get("name") or it.label, **more}, refuse, bool(st.get("sure")))      # sure: nothing may hold it back

    def do_look(self, st):
        """A picture of everything without a name, or of the whole page; what is written on it must be readable, too."""
        self.picture, self.words, asking = None, "", "question" in self.tools["look"]["parameters"]["properties"]
        given = yield from self.call("look", {**({"page": True} if st["page"] else {}), **({"question": "what is there?"} if asking else {})})
        words = given.get("words", self.words)
        if not self.picture:
            raise Lost("look brought no picture")
        if asking and (given.get("seen") != "what was asked" or st["page"] and given.get("point") != "x=750 y=250" and "element" not in given):
            raise Lost(f"what the eyes said got lost: {given}")
        if st["reads"] and words and not re.search(st["reads"], words):
            raise Lost(f"the words on the picture miss /{st['reads']}/: {words[:200]}")

    def do_point(self, st):
        """Clicks the n-th patch of a colour on the picture, from left to right."""
        x, y = self.patch(st["colour"], st["n"])
        yield from self.call("click", {"x": x, "y": y, "label": st["name"]})

    def do_named(self, st):
        """The same by its name alone, where Mousify asks its eyes for the place."""
        if not self.live or not self.spot("photo", role="img"):         # Safari doesn't list a canvas without a name
            yield from self.do_look({"page": True, "reads": ""})
            yield from self.do_point(st)
            return
        it, self.wanted = (yield from self.find("photo", role="img")), (st["colour"], st["n"])
        yield from self.call("click", {"id": it.id, "label": st["name"]})
        self.wanted = None

    def patch(self, want, n, part=None):
        """Where the n-th patch of a colour is on the last picture, or the one nearest to the middle of a `part` of it, from 0 to 1000 across and down."""
        rows = pixels(part or self.picture)
        left = {(x, y) for y, row in enumerate(rows) for x, p in enumerate(row) if max(abs(a - b) for a, b in zip(p, want)) < 45}
        patches = []
        while left:
            todo, patch = [left.pop()], []
            while todo:
                x, y = todo.pop()
                patch.append((x, y))
                near = {(x + dx, y + dy) for dx in (-1, 0, 1) for dy in (-1, 0, 1)} & left
                left -= near
                todo += near
            if len(patch) >= 15:
                patches.append((sum(x for x, _ in patch) / len(patch), sum(y for _, y in patch) / len(patch)))
        if len(patches) < (1 if part else n):
            raise Lost(f"only {len(patches)} patches of that colour on the picture")
        x, y = min(patches, key=lambda p: abs(p[0] - len(rows[0]) / 2) + abs(p[1] - len(rows) / 2)) if part else sorted(patches)[n - 1]
        return round(1000 * x / len(rows[0])), round(1000 * y / len(rows))

    def do_fill(self, st):
        it = yield from self.find(st["on"], st.get("near"))
        yield from self.call("type_text", {"id": it.id, "label": it.label, "text": st["text"], **{k: True for k in ("submit", "replace") if st.get(k)}}, refuse=bool(st.get("refuse")))

    def do_type(self, st):
        yield from self.call("type_text", {"text": st["text"], **{k: True for k in ("submit", "replace") if st.get(k)}})

    def do_raw(self, st):
        yield from self.call(st["name"], st["args"], refuse=bool(st.get("refuse")))

    def do_together(self, st):
        """Several calls in one turn, as a model in a hurry makes them, and which of them Mousify must not carry out."""
        yield "together", [(c["name"], c["args"]) for c in st["calls"]]
        wrong = [c["args"].get("label", c["name"]) for c, given in zip(st["calls"], self.answers) if ("error" in given) != c["refuse"]]
        if wrong or len(self.answers) != len(st["calls"]):
            raise Lost(f"{wrong} went differently: {self.answers}")

    def do_choose(self, st):
        it = yield from self.find(st["on"])
        if self.knows("type_text", "select"):
            yield from self.call("type_text", {"id": it.id, "label": it.label, "text": st["text"]})
            return
        yield from self.call("click", {"id": it.id, "label": it.label})
        option = self.spot(st["text"], role="mitem") or self.spot(st["text"], role="text")
        if option:
            yield from self.call("click", {"id": option.id, "label": option.label})
        else:                                                   # the list is open but not on the map: type its first letters
            yield from self.call("type_text", {"text": st["text"]})
            yield from self.call("press_keys", {"combo": "return"})

    def do_slide(self, st):
        if not self.knows("type_text", "slider"):
            yield from self.play_old(st)
            return
        it = yield from self.find(st["on"])
        yield from self.call("type_text", {"id": it.id, "label": it.label, "text": st["text"]})

    def do_date(self, st):
        if not self.knows("type_text", "date"):
            yield from self.play_old(st)
            return
        it = yield from self.find(st["on"])
        yield from self.call("type_text", {"id": it.id, "label": it.label, "text": st["text"]})

    def play_old(self, st):
        for step in st["old"]:
            yield from getattr(self, "do_" + step["do"])(step)

    def do_hover(self, st):
        it = yield from self.find(st["on"])
        yield from self.call("hover" if "hover" in self.tools else "click", {"id": it.id, "label": it.label})
        yield from self.do_click({"on": st["item"]})

    def do_drag(self, st):
        if "drag" not in self.tools:
            raise Lost("Mousify can't drag")
        a = yield from self.find(st["on"])
        b = yield from self.find(st["to"])
        yield from self.call("drag", {"id": a.id, "label": a.label, "to_id": b.id, "to_label": b.label})

    def do_keys(self, st): yield from self.call("press_keys", {"combo": st["combo"]}, bool(st.get("refuse")))
    def do_scroll(self, st): yield from self.call("scroll", {"direction": st["where"]})
    def do_show(self, st): yield from self.call("scroll_to", {"text": st["text"]})
    def do_wait(self, st): yield from self.call("wait", {"seconds": st["seconds"]})
    def do_open_app(self, st): yield from self.call("open_app", {"name": st["name"]})
    def do_quit_app(self, st): yield from self.call("quit_app", {"name": st["name"]})
    def do_answer(self, st): yield "answer", {"text": st["text"]}               # refused or not: `says` tells
    def do_ask(self, st): yield "ask", {"text": st["text"]}                     # refused or not: how it ends tells
    def do_done(self, st): yield "done", {}

    def do_told(self, st):
        if st["text"] not in json.dumps(self.given, ensure_ascii=False):
            raise Lost(f"Mousify didn't say {st['text']}: {self.given.get('task')}")
        return
        yield

    def do_go(self, st):
        if "open_url" in self.tools:
            for _ in range(2 if st.get("hasty") and self.live else 1):       # the Live engine gets no way out the first time
                yield from self.call("open_url", {"url": st["url"]}, bool(st.get("refuse")))
            return
        yield from self.call("press_keys", {"combo": "cmd+l"})
        yield from self.call("type_text", {"text": st["url"], "submit": True})

    def do_see(self, st):
        for n in range(6):
            if norm(st["text"]) in norm(self.screen) or norm(st["text"]) in norm(self.page):
                return
            if n % 2 == 0:
                given = yield "read_page", {}
                self.page = given.get("page", "")
            else:
                yield "wait", {"seconds": 1.5}
        raise Lost(f"can't read “{st['text']}” on the page")
