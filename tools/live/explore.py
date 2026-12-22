"""TEMPORARY: what Mousify sees on real websites (time, size, icons without a name), with a small screenshot of each."""
import base64
import os
import re
import subprocess
import sys
import time
from urllib.parse import quote

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
BIN = os.path.join(ROOT, "build/Mousify.app/Contents/MacOS/Mousify")
APG = "https://www.w3.org/WAI/ARIA/apg/patterns/"
SITES = ["https://ar.wikipedia.org/wiki/" + quote("دمشق"), "https://www.youtube.com/results?search_query=" + quote("فيروز"), "https://www.youtube.com/watch?v=jNQXAC9IVRw",
         "https://github.com/alhamou/mousify", "https://www.amazon.com/s?k=desk+lamp", "https://www.ebay.com/sch/i.html?_nkw=desk+lamp", "https://www.aljazeera.net", "https://www.bbc.com/arabic",
         "https://duckduckgo.com/?q=weather+damascus", "https://www.booking.com/", "https://news.ycombinator.com", "https://www.openstreetmap.org/#map=13/33.5130/36.2920",
         "https://www.apple.com/shop/buy-mac/mac-mini", "https://www.ikea.com/de/de/cat/schreibtischlampen-10731/", "https://www.reddit.com/r/mac/", "https://www.imdb.com/chart/top/"]
WIDGETS = [APG + p for p in ("combobox/examples/combobox-select-only/", "combobox/examples/combobox-autocomplete-list/", "combobox/examples/combobox-datepicker/", "menu-button/examples/menu-button-actions/",
           "slider/examples/slider-color-viewer/", "slider-multithumb/examples/slider-multithumb/", "tabs/examples/tabs-manual/", "treeview/examples/treeview-1a/", "dialog-modal/examples/datepicker-dialog/",
           "listbox/examples/listbox-scrollable/", "switch/examples/switch/", "menubar/examples/menubar-editor/", "grid/examples/data-grids/")] + [
           "https://mui.com/material-ui/react-select/", "https://mui.com/material-ui/react-slider/", "https://mui.com/x/react-date-pickers/date-picker/", "https://ant.design/components/select",
           "https://www.radix-ui.com/primitives/docs/components/select", "https://www.radix-ui.com/primitives/docs/components/dropdown-menu", "https://ui.shadcn.com/docs/components/date-picker",
           "https://headlessui.com/react/listbox", "https://jqueryui.com/slider/", "https://jqueryui.com/sortable/", "https://jqueryui.com/datepicker/"]


def mousify(*args):
    t0 = time.time()
    p = subprocess.run([BIN, *args], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=60)
    return p.stdout.decode(errors="replace"), time.time() - t0


def shot(name):
    subprocess.run("screencapture -x -t jpg /tmp/s.jpg && sips -Z 900 -s formatOptions 35 /tmp/s.jpg --out /tmp/s2.jpg", shell=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    with open("/tmp/s2.jpg", "rb") as f:
        print("JPEG", name, base64.b64encode(f.read()).decode(), flush=True)


subprocess.run(["open", "-a", "Safari"])
time.sleep(4)
base = min(mousify("--map")[1] for _ in range(3))
print(f"starting the app and reading an empty window: {base:.2f} s")
for url in SITES + WIDGETS:
    name = re.sub(r"\W+", "-", url.split("//")[1])[:50]
    subprocess.run(["open", "-a", "Safari", url])
    time.sleep(7)
    try:
        text, secs = mousify("--map")
        again, more = mousify("--map")
        page, slow = mousify("--page")
    except subprocess.TimeoutExpired:
        print(f"##[group]{name}: TIMED OUT", "##[endgroup]", sep="\n", flush=True)
        continue
    lines = [x for x in again.splitlines() if not re.match(r'\d+ mbar ', x)]
    icons = len(re.findall(r'^\d+ \w+ "icon"', again, re.M))
    print(f"##[group]{name}: {len(lines)} lines, {len(again) // 4} tokens, map {secs - base:.1f} s then {more - base:.1f} s, page text {len(page)} chars in {slow - base:.1f} s, "
          f"{icons} icons without a name{', still loading' if 'still loading' in again.split(chr(10))[0] else ''}")
    print("\n".join(x[:200] for x in lines[:130]))
    shot(name)
    print("##[endgroup]", flush=True)
    subprocess.run([BIN, "--press", "cmd+w"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=20)
