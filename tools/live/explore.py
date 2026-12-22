"""TEMPORARY: how look-alike buttons on real websites are named, before and after (two builds read the same page)."""
import re
import subprocess
import sys
import time
from urllib.parse import quote

OLD, NEW = sys.argv[1:3]
SITES = ["https://www.youtube.com/results?search_query=" + quote("فيروز"), "https://www.youtube.com/watch?v=jNQXAC9IVRw", "https://www.ikea.com/de/de/cat/schreibtischlampen-10731/", "https://www.imdb.com/chart/top/",
         "https://github.com/search?q=mouse&type=repositories", "https://github.com/trending", "https://www.goodreads.com/list/show/1.Best_Books_Ever", "https://www.booking.com/searchresults.html?ss=Istanbul",
         "https://news.ycombinator.com", "https://www.otto.de/suche/lampe/", "https://www.decathlon.de/browse/c0-alle-sportarten-a-z/c1-laufen/_/N-1c6xb4v", "https://www.etsy.com/search?q=lamp", "https://www.producthunt.com/",
         "https://store.google.com/collection/accessories_wall", "https://www.apple.com/shop/mac/accessories", "https://www.aljazeera.net", "https://soundcloud.com/discover", "https://www.airbnb.com/s/Istanbul/homes",
         "https://www.noon.com/uae-en/search/?q=lamp", "https://www.zalando.de/schuhe/", "https://magento.softwaretestingboard.com/men/tops-men/jackets-men.html", "https://demo.opencart.com/", "https://www.saucedemo.com/v1/inventory.html"]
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
    named = [(i, it) for i, it in enumerate(new) if it[3] or was.get((it[1], it[2], it[4], it[5]))]
    print(f"== {name}: {len(new)} items, {len(named)} with a place")
    for i, (_, role, label, place, x, y) in named[:14]:
        before = was.get((role, label, x, y), "?")
        around = " | ".join(f"{r} {l[:34]}" for _, r, l, *_ in new[max(0, i - 4):i])
        print(f"   {'  ' if before == place else '≠ '}{role} «{label[:30]}» in «{place or ''}»" + ("" if before == place else f"   before: «{before or ''}»") + f"      after: {around}")
    sys.stdout.flush()
    run(NEW, "--press", "cmd+w")
