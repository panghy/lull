#!/usr/bin/env python3
"""Frame raw App Store captures with Lull's approved caption style (headless Chrome).

Usage:
  frame.py --kind iphone-6.9 --shot 1 --raw raw.png --out framed.png [--chrome PATH] [--allow-root DIR ...]
The raw must be a regular PNG file under an allowed root: ios/build/app-store-screenshots (app-store-screenshots.sh's output) unless
--allow-root names others. Symlinks are resolved before the check.
Kinds and output sizes:
  iphone-6.3  1206x2622   iphone-6.9  1320x2868   ipad-13  2752x2064 (landscape)   duo-outer  1398x2034
Shots: 1 Home, 2 Short nap, 3 Timeline (iPhone) / Quick log (iPad) / Ask Lull (Duo), 4 Stats, 5 History.
The raw must be the device's native capture (same pixel size as the output for that kind); any other size is refused.
The iPhone Duo's inner (unfolded, 2007x2853) screen is out of scope: the store set is the folded (outer) one (LUL-66).
"""
import argparse, os, shutil, subprocess, sys, tempfile, pathlib, struct

HERE = pathlib.Path(__file__).resolve().parent
FONTS = (HERE / "../../Lull/Resources/Fonts").resolve()
# Chrome runs with --no-sandbox, so it only ever loads our own page (built below, no script) with our fonts and one of our own raw
# captures: a regular PNG file under an allowed root (by default the capture script's output folder), after resolving symlinks.
DEFAULT_ROOTS = [(HERE / "../../build/app-store-screenshots").resolve()]
AI = "AI planning requires a paid plan."
CAPTIONS = {
    "iphone": {1: ("Know what comes next", "A flexible plan for naps and bedtime.", AI),
               2: ("Short nap? Adjust the day.", "Log what happened. Lull updates the plan.", AI),
               3: ("Free logs. One shared day.", "Track sleep, feeds and diapers with up to 6 caregivers.", "Manual logging and caregiver sync are free."),
               4: ("See the patterns", "Sleep, feeds and diapers by day, week and month.", "Stats are free."),
               5: ("Every day, kept", "Look back at any day and see who logged what.", "Full history is free.")},
    "ipad":   {1: ("Know what comes next", "A flexible plan for naps and bedtime.", AI),
               2: ("Log it in seconds", "Sleep, feeds and diapers in under 10 seconds.", AI),
               3: ("Ask about today", "Questions about naps, feeds and bedtime, answered in plain words.", "Ask Lull requires a paid plan."),
               4: ("See the patterns", "Sleep, feeds and diapers by day, week and month.", "Stats are free."),
               5: ("Every day, kept", "Look back at any day and see who logged what.", "Full history is free.")},
    "duo":    {1: ("Know what comes next", "A flexible plan for naps and bedtime.", AI),
               2: ("Short nap? Adjust the day.", "Log what happened. Lull updates the plan.", AI),
               3: ("Ask about today", "Questions about naps, feeds and bedtime, answered in plain words.", "Ask Lull requires a paid plan."),
               4: ("See the patterns", "Sleep, feeds and diapers by day, week and month.", "Stats are free."),
               5: ("Every day, kept", "Look back at any day and see who logged what.", "Full history is free.")},
}
KINDS = {"iphone-6.3": (1206, 2622, "iphone"), "iphone-6.9": (1320, 2868, "iphone"),
         "ipad-13": (2752, 2064, "ipad"), "duo-outer": (1398, 2034, "duo")}

def fonts():
    return (f"@font-face{{font-family:Fraunces;src:url({(FONTS/'Fraunces.ttf').as_uri()})}}"
            f"@font-face{{font-family:Inter;src:url({(FONTS/'Inter.ttf').as_uri()})}}"
            "html,body{margin:0} h1{font-family:Fraunces;font-weight:600;margin:0;text-wrap:balance}")

def html(kind, shot, raw):
    W, H, fam = KINDS[kind]; h, c, q = CAPTIONS[fam][shot]; img = pathlib.Path(raw).resolve().as_uri()
    if fam == "iphone":
        # laid out at 6.3" (1206 px); 6.9" is the same layout zoomed to 1320 px
        zoom = "" if kind == "iphone-6.3" else f"body{{zoom:{1320/1206:.6f}}}"
        pos = "-39px -1786px" if kind == "iphone-6.3" else "-34px -1849px"
        css = fonts() + zoom + f""".c{{width:1206px;height:2622px;position:relative;overflow:hidden;font-family:Inter;color:#FBF4EA;
 background:radial-gradient(120% 60% at 50% 0%,#5A3B1E 0%,#2A1E14 45%,#1C1510 100%)}}
.t{{position:absolute;top:150px;left:90px;right:90px;text-align:center}}
h1{{font-size:118px;line-height:1.04;letter-spacing:-1.5px}}
.cap{{font-size:50px;line-height:1.25;color:#E8DCCB;margin-top:34px;font-weight:500;text-wrap:balance}}
.q{{font-size:40px;color:#D4C3AC;margin-top:24px;font-weight:500}}
.s{{position:absolute;left:123px;top:700px;width:960px;border-radius:72px;overflow:hidden;box-shadow:0 0 0 3px rgba(255,236,210,.14),0 40px 120px rgba(0,0,0,.55)}}
.s img{{display:block;width:100%}}
.zoom{{position:absolute;left:40px;right:40px;top:2100px;height:272px;border-radius:44px;overflow:hidden;
 box-shadow:0 0 0 4px rgba(252,212,102,.55),0 30px 90px rgba(0,0,0,.7);background-image:url({img});background-size:1206px auto;background-position:{pos}}}"""
        zoomdiv = '<div class="zoom"></div>' if shot == 2 else ""
    elif fam == "ipad":
        css = fonts() + f""".c{{width:2752px;height:2064px;position:relative;overflow:hidden;font-family:Inter;color:#FBF4EA;
 background:radial-gradient(70% 90% at 0% 0%,#5A3B1E 0%,#2A1E14 50%,#1C1510 100%)}}
.t{{position:absolute;left:110px;top:0;bottom:0;width:560px;display:flex;flex-direction:column;justify-content:center}}
h1{{font-size:118px;line-height:1.04;letter-spacing:-2px}}
.cap{{font-size:50px;line-height:1.28;color:#E8DCCB;margin-top:44px;font-weight:500}}
.q{{font-size:42px;color:#D4C3AC;margin-top:30px;font-weight:500;line-height:1.25;text-wrap:balance}}
.s{{position:absolute;left:730px;top:50%;transform:translateY(-50%);width:1960px;height:1404px;border-radius:60px;overflow:hidden;box-shadow:0 0 0 3px rgba(255,236,210,.14),0 40px 120px rgba(0,0,0,.55)}}
.s img{{display:block;width:100%;margin-top:-52px}}"""
        zoomdiv = ""
    else:  # duo-outer
        css = fonts() + f""".c{{width:1398px;height:2034px;position:relative;overflow:hidden;font-family:Inter;color:#FBF4EA;
 background:radial-gradient(110% 55% at 0% 0%,#5A3B1E 0%,#2A1E14 48%,#1C1510 100%)}}
.t{{position:absolute;left:86px;top:110px;width:1060px;text-align:left}}
h1{{font-size:96px;line-height:1.04;letter-spacing:-1.5px}}
.cap{{font-size:42px;line-height:1.25;color:#E8DCCB;margin-top:26px;font-weight:500;text-wrap:balance}}
.q{{font-size:34px;color:#D4C3AC;margin-top:20px;font-weight:500}}
.s{{position:absolute;left:144px;top:460px;width:1110px;border-radius:72px;overflow:hidden;box-shadow:0 0 0 3px rgba(255,236,210,.14),0 40px 120px rgba(0,0,0,.55)}}
.s img{{display:block;width:100%}}
.zoom{{position:absolute;left:149px;top:1540px;width:1100px;height:300px;border-radius:44px;overflow:hidden;background-repeat:no-repeat;
 box-shadow:0 0 0 4px rgba(252,212,102,.55),0 30px 90px rgba(0,0,0,.7);background-image:url({img});background-size:1398px auto;background-position:-14px -1388px}}"""
        zoomdiv = '<div class="zoom"></div>' if shot == 2 else ""
    return (W, H, f'<html><head><meta charset="utf-8"><style>{css}</style></head><body><div class="c"><div class="t"><h1>{h}</h1>'
                  f'<div class="cap">{c}</div><div class="q">{q}</div></div><div class="s"><img src="{img}"></div>{zoomdiv}</div></body></html>')

def png_info(p):
    with open(p, "rb") as f: b = f.read(26)
    assert b[:8] == b"\x89PNG\r\n\x1a\n", "not a PNG"
    w, h, depth, ctype = struct.unpack(">IIBB", b[16:26]); return w, h, depth, ctype

def find_chrome(given):
    for c in [given, os.environ.get("CHROME"), "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
              shutil.which("google-chrome"), shutil.which("chromium"), shutil.which("chrome")]:
        if c and os.path.exists(c): return c
    sys.exit("headless Chrome not found: pass --chrome or set CHROME")

def checked_raw(raw, roots):
    """The raw's real path, if it is a regular PNG file inside one of the roots (symlinks resolved first); else exit."""
    real = pathlib.Path(os.path.realpath(raw))
    if not any(real.is_relative_to(pathlib.Path(os.path.realpath(r))) for r in roots):
        sys.exit(f"{raw}: outside the allowed roots ({', '.join(map(str, roots))}); pass --allow-root for another capture folder")
    if not real.is_file():
        sys.exit(f"{raw}: not a regular file")
    with open(real, "rb") as f:
        if f.read(8) != b"\x89PNG\r\n\x1a\n": sys.exit(f"{raw}: not a PNG")
    return str(real)

def frame(kind, shot, raw, out, chrome=None, roots=None):
    W, H, _ = KINDS[kind]
    raw = checked_raw(raw, roots or DEFAULT_ROOTS)
    rw, rh, _, _ = png_info(raw)
    if (rw, rh) != (W, H): sys.exit(f"{raw}: {rw}x{rh}, but a {kind} raw must be the native {W}x{H} capture")
    W, H, doc = html(kind, shot, raw)
    with tempfile.TemporaryDirectory() as d:
        page = pathlib.Path(d, "frame.html"); page.write_text(doc, encoding="utf-8")
        subprocess.run([find_chrome(chrome), "--headless=new", "--no-sandbox", "--disable-gpu", "--hide-scrollbars",
                        "--no-first-run", "--disable-background-networking", "--disable-component-update",
                        "--force-device-scale-factor=1", f"--window-size={W},{H}", f"--screenshot={os.path.abspath(out)}",
                        page.as_uri()], check=True, capture_output=True, timeout=120)
    w, h, _, ctype = png_info(out)
    if (w, h) != (W, H): sys.exit(f"{out}: {w}x{h}, expected {W}x{H}")
    if ctype != 2: sys.exit(f"{out}: PNG colour type {ctype}; App Store needs RGB with no alpha (type 2)")
    return out

if __name__ == "__main__":
    a = argparse.ArgumentParser(); a.add_argument("--kind", choices=KINDS, required=True)
    a.add_argument("--shot", type=int, choices=range(1, 6), required=True)
    a.add_argument("--raw", required=True); a.add_argument("--out", required=True); a.add_argument("--chrome")
    a.add_argument("--allow-root", action="append", default=[], help="a folder raws may come from (default: ios/build/app-store-screenshots)")
    x = a.parse_args(); print(frame(x.kind, x.shot, x.raw, x.out, x.chrome, x.allow_root or None))
