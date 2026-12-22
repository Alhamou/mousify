"""TEMPORARY: how look-alike buttons on real websites are named, before and after (two builds read the same page)."""
import re
import subprocess
import sys
import time
from urllib.parse import quote

OLD, NEW = sys.argv[1:3]
SITES = ["https://www.ikea.com/de/de/cat/schreibtischlampen-10731/", "https://www.ikea.com/de/de/search/?q=lampe", "https://github.com/search?q=mouse&type=repositories", "https://www.goodreads.com/list/show/1.Best_Books_Ever",
         "https://soundcloud.com/discover", "https://www.etsy.com/search?q=lamp", "https://books.toscrape.com/", "https://automationexercise.com/products", "https://stackoverflow.com/questions", "https://www.youtube.com/watch?v=aqz-KE-bpKQ",
         "https://news.ycombinator.com/", "https://store.google.com/category/phones", "https://www.otto.de/suche/lampe/", "https://www.decathlon.de/search?Ntt=ball", "https://www.lidl.de/q/search?q=lampe", "https://webscraper.io/test-sites/e-commerce/allinone/computers/laptops"]
LINE = re.compile(r'(\d+) (\w+) "([^"]*)"(?: = "[^"]*")?(?: in "([^"]*)")?.* @(-?\d+),(-?\d+)')


def run(binary, *args):
    return subprocess.run([binary, *args], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=60).stdout.decode(errors="replace")


subprocess.run(["open", "-a", "Safari"])
time.sleep(4)
for url in SITES:
    name = re.sub(r"\W+", "-", url.split("//")[1])[:50]
    subprocess.run(["open", "-a", "Safari", url])
    time.sleep(7)
    try:
        old, new = ([m.groups() for m in map(LINE.match, run(b, "--map").splitlines()) if m] for b in (OLD, NEW))
    except subprocess.TimeoutExpired:
        print(f"== {name}: timed out", flush=True)
        continue
    was = {(r, l, x, y): p for _, r, l, p, x, y in old}
    named = [(i, it) for i, it in enumerate(new) if (it[3] or was.get((it[1], it[2], it[4], it[5]))) and it[2] != "close tab"]
    print(f"== {name}: {len(new)} items, {len(named)} with a place")
    for i, (_, role, label, place, x, y) in named[:16]:
        before = was.get((role, label, x, y), "?")
        around = " | ".join(f"{r} {l[:34]}" for _, r, l, *_ in new[max(0, i - 4):i])
        print(f"   {'  ' if before == place else '≠ '}{role} «{label[:30]}» in «{place or ''}»" + ("" if before == place else f"   before: «{before or ''}»") + f"      after: {around}")
    sys.stdout.flush()
    run(NEW, "--press", "cmd+w")
