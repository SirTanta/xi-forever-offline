"""(2026-12-12) WORLD and RULES in the crystal menu look.

The Home page's current picture stays behind the page, faint, and follows the Home rotation. Six categories on the left
(glass slabs, a highlight that glides to the one picked, a light that opens from its centre), the settings on a see-through
sheet on the right: small quiet ON / OFF toggles, shader-style sliders for numbers, sliding choices. Every colour comes from
the theme worn (launcher_widgets' colour names), so a live theme change redraws it in the new theme.

Nothing about the settings themselves changes: every control is the launcher's own Tk variable (launcher_settings.SETTINGS
through launcher_pages.variable_of), the world cards and populations go through the usual WorldPage's own code (made here,
never shown), and the auction house and AI model buttons call that same page. Pictures are drawn with Pillow (no numpy).

install() (from launcher_gui's crystal_menus) puts these pages in place of launcher_pages.WorldPage and RulesPage, adds
the Options page (launcher_crystal_options) and gives the top bar's active button a light that opens from its centre."""
import math
import os
import random
import tkinter as tk
import tkinter.font as tkfont

import launcher_core as core
import launcher_pages as pages
import launcher_settings as st
import launcher_widgets as w

try:
    from PIL import Image, ImageChops, ImageDraw, ImageTk
except ImportError:                     # without Pillow the usual World page stays (install() does nothing)
    Image = None

# the categories on the left, and which of the page's sections go in each: every section exactly once
CATEGORIES = [
    ("World", "Pick the kind of world and how many people live in it.", ["@world"]),
    ("Town life", "Background adventurers in towns, outposts and out in the field.", ["Town crowds", "Field parties"]),
    ("Bot players", "Real characters with no game window: they level, craft, sell and party.", ["Bot players"]),
    ("Market & conquest", "The auction house simulator and the nations' fight for the regions.", ["Auction house", "Conquest"]),
    ("Chat & AI", "Who talks, and whether the AI writes the lines.", ["AI chat"]),
    ("Seasonal events", "The year's festivals, on their own dates or all year.", ["Seasonal events"]),
]
SPLIT = {"Bot players": "How they behave"}
FADE_STEPS = 10                                    # pictures in the background's crossfade       # a long section: its switches get their own heading
NUMBERS = (st.RATE, st.PERCENT, st.NUMBER, st.COUNT)
SWITCHES = (st.FLAG, st.SWITCH)
FPS = 60                # (2026-12-12, the user: "it feels like it's running at 15 fps ... could it run at 60") frames a second


# ---------------------------------------------------------------- a steady clock
# Windows wakes a waiting program only every ~16 ms by default, so Tk's after(16) lands at 16 or 31 ms at random: the
# motion stutters. While a crystal page animates, the timer is asked for 1 ms steps (timeBeginPeriod), and given back
# when nothing animates (timeEndPeriod). Each frame is planned for its own moment, not "33 ms after the last one ended".
_HIRES = {"count": 0}


def hires(on):
    try:
        import ctypes
        if on:
            if _HIRES["count"] == 0:
                ctypes.windll.winmm.timeBeginPeriod(1)
            _HIRES["count"] += 1
        elif _HIRES["count"] > 0:
            _HIRES["count"] -= 1
            if _HIRES["count"] == 0:
                ctypes.windll.winmm.timeEndPeriod(1)
    except Exception:
        pass


class Clock:
    """Plans frames FPS times a second; after a stall it starts afresh instead of rushing to catch up."""

    def __init__(self):
        import time
        self.next = time.perf_counter()

    def delay(self):
        import time
        now = time.perf_counter()
        self.next += 1.0 / FPS
        if self.next < now - 2.0 / FPS:
            self.next = now + 1.0 / FPS
        return max(1, int(round((self.next - now) * 1000)))


# ---------------------------------------------------------------- colours
def rgb(colour):
    colour = colour.lstrip("#")
    return tuple(int(colour[i:i + 2], 16) for i in (0, 2, 4))


def mix(a, b, t):
    """Colour a moved toward b by t (0..1), as #rrggbb."""
    ca, cb = rgb(a), rgb(b)
    return "#" + "".join(f"{int(round(x + (y - x) * t)):02x}" for x, y in zip(ca, cb))


def lum(colour):
    out = []
    for v in rgb(colour):
        v /= 255.0
        out.append(v / 12.92 if v <= 0.03928 else ((v + 0.055) / 1.055) ** 2.4)
    return 0.2126 * out[0] + 0.7152 * out[1] + 0.0722 * out[2]


class Palette:
    """The worn theme's colours, read from launcher_widgets when the page is made (a theme change makes the page again)."""

    def __init__(self):
        self.BG, self.PANEL, self.PANEL2, self.FG, self.DIM = w.BG, w.PANEL, w.PANEL2, w.FG, w.DIM
        self.BORDER, self.LINE, self.OFF = w.BORDER, w.LINE, getattr(w, "OFF", w.DIM)
        self.GOLD, self.LIT, self.GDIM = w.GOLD, getattr(w, "GOLD_LIT", w.GOLD), getattr(w, "GOLD_DIM", w.BORDER)
        self.GLOW = self.GOLD
        self.dark = lum(self.BG) < 0.35
        self.CORE = "#ffffff" if self.dark else self.GOLD          # the bright heart of a light
        g = lum(self.GOLD)
        self.ON = "#141008" if (g + 0.05) / 0.05 >= 1.05 / (g + 0.05) else "#ffffff"
        self.font = w.UI_FONT


# ---------------------------------------------------------------- pictures (Pillow)
def hgrad(width, height, a0, a1):
    """An 'L' mask going from a0 at the left to a1 at the right (0..255)."""
    line = Image.new("L", (max(1, width), 1))
    line.putdata([int(a0 + (a1 - a0) * x / max(1, width - 1)) for x in range(max(1, width))])
    return line.resize((max(1, width), max(1, height)))


def glass(size, colour, a0, a1, edge=None, edge_alpha=0, left_bar=None, bottom=None, chamfer=0):
    """A see-through panel: colour with alpha a0 at the left to a1 at the right, an optional 1-pixel edge, a bright bar at
    the left, a line at the bottom, chamfered corners (top left, bottom right)."""
    width, height = size
    image = Image.new("RGBA", (width, height), rgb(colour) + (0,))
    image.putalpha(hgrad(width, height, a0, a1))
    draw = ImageDraw.Draw(image)
    if edge is not None and edge_alpha:
        draw.rectangle((0, 0, width - 1, height - 1), outline=rgb(edge) + (edge_alpha,))
    if left_bar is not None:
        draw.rectangle((0, 0, 2, height - 1), fill=rgb(left_bar) + (235,))
    if bottom is not None:
        draw.line((0, height - 1, width - 1, height - 1), fill=rgb(bottom[0]) + (bottom[1],))
    if chamfer:
        mask = Image.new("L", (width, height), 255)
        cut = ImageDraw.Draw(mask)
        cut.polygon([(0, 0), (chamfer, 0), (0, chamfer)], fill=0)
        cut.polygon([(width, height), (width - chamfer - 1, height), (width, height - chamfer - 1)], fill=0)
        image.putalpha(ImageChops.multiply(image.getchannel("A"), mask))
    return image


def rounded(size, radius, fill, alpha=255, outline=None, outline_alpha=0, scale=4):
    """A smooth rounded rectangle (drawn 4x larger, then shrunk)."""
    width, height = size
    big = Image.new("RGBA", (width * scale, height * scale), (0, 0, 0, 0))
    draw = ImageDraw.Draw(big)
    box = (0, 0, width * scale - 1, height * scale - 1)
    draw.rounded_rectangle(box, radius * scale, fill=rgb(fill) + (alpha,),
                           outline=(rgb(outline) + (outline_alpha,)) if outline else None, width=scale if outline else 0)
    return big.resize((width, height), Image.LANCZOS)


def disc(diameter, fill, scale=4):
    big = Image.new("RGBA", (diameter * scale, diameter * scale), (0, 0, 0, 0))
    ImageDraw.Draw(big).ellipse((0, 0, diameter * scale - 1, diameter * scale - 1), fill=rgb(fill) + (255,))
    return big.resize((diameter, diameter), Image.LANCZOS)


LINE_SPEED = 3.2                                   # the ripple's speed; one full ripple takes LINE_PERIOD seconds
LINE_PERIOD = 2 * math.pi / LINE_SPEED
LINE_STEPS, INTRO_STEPS = 72, 24                   # pictures per ripple, pictures while it opens
_LINES = {}


def line_photo(master, width, height, pal, intro, t):
    """light_line as a Tk picture, made once for each step of the ripple and the opening, then reused (no work per frame)."""
    phase = int((t % LINE_PERIOD) / LINE_PERIOD * LINE_STEPS) % LINE_STEPS
    opened = INTRO_STEPS if intro >= 1.0 else int(intro * INTRO_STEPS)
    key = (id(master.tk), width, height, pal.GLOW, pal.CORE, opened, phase)     # Tk pictures belong to their window's Tcl
    photo = _LINES.get(key)
    if photo is None:
        if len(_LINES) > 4000:
            _LINES.clear()
        photo = _LINES[key] = ImageTk.PhotoImage(light_line(width, height, pal, opened / INTRO_STEPS,
                                                            phase / LINE_STEPS * LINE_PERIOD), master=master)
    return photo


def light_line(width, height, pal, intro, t):
    """A line of light that opens from the centre to both ends (intro 0..1) and keeps rippling outward (t, seconds)."""
    width, height = max(2, width), max(2, height)
    xs = []
    for x in range(width):
        d = abs(x / (width - 1) - 0.5) * 2.0
        reach = intro * 1.05
        m = 0.0 if d >= reach else (1.0 if d <= reach - 0.5 else (reach - d) / 0.5)
        m = m * m * (3 - 2 * m)
        wave = 0.72 + 0.28 * math.sin(d * 13.0 - t * LINE_SPEED)
        xs.append((m, wave, math.exp(-d * d * 7.0)))
    beam_col, core_col = rgb(pal.GLOW), rgb(pal.CORE)
    beam_row = Image.new("L", (width, 1))
    beam_row.putdata([int(255 * min(1.0, m * wv * 0.85)) for m, wv, _c in xs])
    core_row = Image.new("L", (width, 1))
    core_row.putdata([int(255 * min(1.0, m * (0.55 + 0.45 * wv) + c * 0.9 * intro)) for m, wv, c in xs])
    ys_beam, ys_thin = Image.new("L", (1, height)), Image.new("L", (1, height))
    ys_beam.putdata([int(255 * math.exp(-((2.0 * y / (height - 1) - 1.0) ** 2) * 9.0)) for y in range(height)])
    ys_thin.putdata([int(255 * math.exp(-((2.0 * y / (height - 1) - 1.0) ** 2) * 80.0)) for y in range(height)])
    beam = ImageChops.multiply(beam_row.resize((width, height)), ys_beam.resize((width, height)))
    thin = ImageChops.multiply(core_row.resize((width, height)), ys_thin.resize((width, height)))
    image = Image.new("RGBA", (width, height), beam_col + (0,))
    image.putalpha(beam)
    top = Image.new("RGBA", (width, height), core_col + (0,))
    top.putalpha(thin)
    return Image.alpha_composite(image, top)


class SliderArt:
    """The number slider, drawn like a shader: the track, the filled part flowing with light and a few sparks, a glowing
    knob at the value. The flowing light is one long picture made once; each frame shows a moving piece of it."""

    def __init__(self, width, height, pal):
        self.width, self.height, self.pal = width, height, pal
        self.pad = height // 2
        r = max(2, int(height * 0.14))
        mask = Image.new("L", (width * 4, height * 4), 0)
        ImageDraw.Draw(mask).rounded_rectangle((self.pad * 4 - r * 4, height * 2 - r * 4, (width - self.pad) * 4 + r * 4, height * 2 + r * 4), r * 4, fill=255)
        self.mask = mask.resize((width, height), Image.LANCZOS)
        self.empty = Image.new("RGBA", (width, height), rgb(pal.LINE) + (0,))
        self.empty.putalpha(self.mask)
        period = 74
        strip = Image.new("RGBA", (width + period, 1))
        lo, hi = rgb(pal.GDIM), rgb(pal.GLOW)
        pixels = []
        for x in range(width + period):
            f = 0.5 + 0.5 * math.sin(x * 2 * math.pi / period)
            k = 0.45 + 0.55 * f
            pixels.append(tuple(int(a + (b - a) * k) for a, b in zip(lo, hi)) + (255,))
        strip.putdata(pixels)
        self.strip = strip.resize((width + period, height))
        sparks = ImageDraw.Draw(self.strip)
        rnd = random.Random(7)
        for _ in range((width + period) // 9):
            x = rnd.randrange(0, width + period)
            sparks.point((x, height // 2), fill=rgb(pal.CORE) + (255,))
        self.period = period
        size = height
        halo = Image.new("L", (size, size))
        halo.putdata([int(255 * 0.7 * math.exp(-(((x - size / 2) ** 2 + (y - size / 2) ** 2) / (size * size * 0.06))))
                      for y in range(size) for x in range(size)])
        self.halo = Image.new("RGBA", (size, size), rgb(pal.GLOW) + (0,))
        self.halo.putalpha(halo)
        self.knob = disc(max(6, int(height * 0.5)), pal.CORE if pal.dark else pal.LIT)

    def photo(self, master, value, t, enabled):
        """frame() as a Tk picture, kept per value and flow step (the flow repeats every `period` pixels)."""
        offset = int(t * 38) % self.period if enabled else 0
        key = (id(master.tk), round(value, 3), offset, enabled)
        cache = self.__dict__.setdefault("photos", {})
        photo = cache.get(key)
        if photo is None:
            if len(cache) > 1500:
                cache.clear()
            image = self.frame(value, offset / 38.0)
            if not enabled:
                image.putalpha(image.getchannel("A").point(lambda v: v * 4 // 10))
            photo = cache[key] = ImageTk.PhotoImage(image, master=master)
        return photo

    def frame(self, value, t):
        width, height = self.width, self.height
        x = int(self.pad + (width - 2 * self.pad) * max(0.0, min(1.0, value)))
        offset = int(t * 38) % self.period
        flow = self.strip.crop((self.period - offset, 0, self.period - offset + width, height))
        fill_mask = self.mask.copy()
        ImageDraw.Draw(fill_mask).rectangle((x, 0, width, height), fill=0)
        image = self.empty.copy()
        image.paste(flow, (0, 0), fill_mask)
        image.alpha_composite(self.halo, (x - self.halo.width // 2, 0))
        image.alpha_composite(self.knob, (x - self.knob.width // 2, (height - self.knob.height) // 2))
        return image


# ---------------------------------------------------------------- the page
class CrystalPage(tk.Frame):
    """OPTIONS-style WORLD page in the crystal look. A Canvas with the Home picture behind; the settings sheet is a second
    Canvas that draws the same piece of that picture behind its own content, so its panels are see-through too."""
    SLAB_H, SLAB_GAP, ROW_H = 38, 2, 40
    TITLE, LOGIC = "", None                          # LOGIC: the usual page class, set by install()

    def __init__(self, parent, app):
        super().__init__(parent, bg=w.BG)
        self.app, self.tab = app, app.rates_tab
        self.pal = pal = Palette()
        self.player = pages.player_install(app)
        self.logic = self.LOGIC(self, app) if self.LOGIC is not None else None    # the usual page, made but never shown
        self.slab_h, self.disabled, self.rates = self.SLAB_H, set(), {}
        self.cat, self.hover, self.photos, self.cache = 0, None, {}, {}
        self.t0 = self.now = 0.0
        self.anim = []                                   # light lines and sliders to draw each frame
        self.bg_name = None
        self.bg_image = None
        self.fade = None
        self.f = {size: tkfont.Font(root=self, family=pal.font, size=size) for size in (9, 10, 11)}
        self.f_bold = tkfont.Font(root=self, family=pal.font, size=9, weight="bold")
        self.f_title = tkfont.Font(root=self, family=pal.font, size=19)
        self.bg_checked = 0.0
        self.categories = self.make_categories()
        self.cv = tk.Canvas(self, bg=pal.BG, highlightthickness=0, bd=0)
        self.cv.pack(fill="both", expand=True)
        self.sheet = tk.Canvas(self.cv, bg=pal.BG, highlightthickness=0, bd=0)
        self.sheet_window = self.cv.create_window(0, 0, window=self.sheet, anchor="nw")
        self.cv.bind("<Configure>", lambda e: self.layout())
        # (2026-12-12, a Linux tester: the wheel did nothing) Windows and macOS send <MouseWheel>; Linux (X11) sends the
        # wheel as mouse buttons 4 (up) and 5 (down)
        for wheel in ("<MouseWheel>", "<Button-4>", "<Button-5>"):
            self.sheet.bind(wheel, self.wheel)
            self.cv.bind(wheel, self.cv_wheel)         # (2026-12-13, a Steam Deck player) the wheel anywhere on the page
        # (2026-12-13, Steam Deck: no scroll bar, touch drag did nothing) a press and drag on the sheet scrolls it, as a finger
        # on a touch screen expects (a slider being dragged still moves its slider); a scroll bar at the sheet's right
        self.touch = None
        self.cat_first, self.cat_room = 0, 1
        # (2026-12-13, Albe: a controller on a TV) keys scroll the settings: Page Up / Page Down, the up and down arrows,
        # Home and End; Tab and Shift+Tab go to the next and previous category. Not while typing in a box.
        for key in ("<Prior>", "<Next>", "<Up>", "<Down>", "<Home>", "<End>", "<Tab>", "<Shift-Tab>", "<ISO_Left_Tab>"):
            try:
                app.bind(key, self.key_scroll, add="+")
            except tk.TclError:
                pass
        self.sheet.bind("<ButtonPress-1>", self.touch_start, add="+")
        self.sheet.bind("<B1-Motion>", self.drag_to)
        self.sheet.bind("<ButtonRelease-1>", self.drag_end)
        self.drag, self.dirty = None, False
        self.sheet.bind("<Leave>", lambda e: (self.set_hover(None), self.hide_tip(back_to_category=True)))
        self.sheet.bind("<Motion>", self.tip_motion)
        self.watch()
        self.bind("<Map>", lambda e: self.start())
        self.bind("<Destroy>", lambda e: self.stop_ticking() if e.widget is self else None)
        self.size = (0, 0)
        self.ticking = False

    # ----- every Tk variable the settings use: redraw the sheet when one changes (from here or anywhere else) -----
    def watch(self):
        seen = list(self.tab.vars.values())
        for value in vars(self.tab).values():
            if isinstance(value, tk.Variable) and value not in seen:
                seen.append(value)
        self._pending = None
        for var in seen:
            var.trace_add("write", self.changed)

    def changed(self, *_a):
        if getattr(self, "drag", None) is not None:    # a slider being dragged: redrawn once it is let go
            self.dirty = True
            return
        if self._pending is None:
            try:
                self._pending = self.after_idle(self.redraw_sheet)
            except tk.TclError:
                pass

    # ----- pictures for Tk (kept, or Tk drops them) -----
    def photo(self, key, make, master=None):
        if key not in self.photos:
            self.photos[key] = ImageTk.PhotoImage(make(), master=master or self.cv)
        return self.photos[key]

    # ----- layout of the whole page -----
    def layout(self):
        width, height = self.cv.winfo_width(), self.cv.winfo_height()
        if width < 200 or height < 200 or (width, height) == self.size:
            return
        self.size = (width, height)
        self.photos.clear()
        self.L = {"left": 52, "top": 14, "right": width - 18, "bottom": height - 46}
        self.L["cats_x"], self.L["cats_y"], self.L["cats_w"] = 66, 30, min(260, int(width * 0.27))
        self.L["sheet_x"] = self.L["cats_x"] + self.L["cats_w"] + 24
        self.L["sheet_y"], self.L["sheet_w"], self.L["sheet_h"] = 30, width - self.L["sheet_x"] - 30, height - 30 - 60
        self.bg_name = None
        # (2026-12-13, Albe: a laptop on a TV, the menus too big to see) the categories fit as before; when they cannot,
        # even at 28 px, they keep a readable height and the list scrolls (wheel, its own bar, keys, a pick scrolls to it)
        room = self.L["bottom"] - 12 - self.L["cats_y"] - getattr(self, "CATS_FOOT", 0)
        fit = room // max(1, len(self.categories)) - self.SLAB_GAP
        self.slab_h = max(28, min(self.SLAB_H, fit)) if fit >= 28 else 34
        self.cat_room = max(1, (room + self.SLAB_GAP) // (self.slab_h + self.SLAB_GAP))
        self.cat_first = max(0, min(getattr(self, "cat_first", 0), len(self.categories) - self.cat_room))
        self.draw_frame()
        self.draw_background(force=True)
        self.redraw_sheet()

    def draw_frame(self):
        cv, pal, L = self.cv, self.pal, self.L
        cv.delete("chrome")
        x0, y0, x1, y1, c = L["left"], L["top"], L["right"], L["bottom"], 14
        edge = mix(pal.BG, pal.GLOW, 0.40)
        cv.create_line(x0 + c, y0, x1, y0, x1, y1 - c, x1 - c, y1, x0, y1, x0, y0 + c, x0 + c, y0, fill=edge, tags="chrome")
        for x, y in ((x0, y0 + 12), (x1, y0), (x1 - 12, y1), (x0, y1)):
            cv.create_oval(x - 4, y - 4, x + 4, y + 4, fill=mix(pal.BG, pal.GLOW, 0.35), outline="", tags="chrome")
            cv.create_oval(x - 2, y - 2, x + 2, y + 2, fill=pal.CORE, outline="", tags="chrome")
        title = cv.create_text(26, y0 + 8, text=self.TITLE, angle=90, anchor="e", fill=mix(pal.FG, pal.BG, 0.12),
                               font=(pal.font, 24), tags="chrome")
        box = cv.bbox(title)
        if box and box[2] - box[0] > 50:   # (2026-12-15) large text: the side title kept inside the window's edge
            cv.itemconfigure(title, font=(pal.font, max(12, int(24 * 48 / (box[2] - box[0])))))
            box = cv.bbox(title)
        if box:
            cv.move(title, 26 - (box[0] + box[2]) / 2, (y0 + 16) - box[1])
        # the categories
        cx, cy, cw = L["cats_x"], L["cats_y"], L["cats_w"]
        slab = self.photo(("slab", cw), lambda: glass((cw, self.slab_h), pal.PANEL, 200, 60, bottom=(pal.GLOW, 36)))
        for i, (name, _blurb, names) in enumerate(self.categories):
            y = self.cat_y(i)
            cv.create_image(cx, y, image=slab, anchor="nw", tags=("chrome", f"cat{i}"))
            cv.create_text(cx + 18, y + self.slab_h // 2, text=name, anchor="w", font=(pal.font, 11 if self.slab_h >= 34 else 10), tags=("chrome", f"cat{i}", f"catname{i}"))
            cv.create_text(cx + cw - 16, y + self.slab_h // 2, text=str(self.count(names)), anchor="e", font=(pal.font, 8),
                           tags=("chrome", f"cat{i}", f"catn{i}"))
            cv.tag_bind(f"cat{i}", "<Button-1>", lambda e, i=i: self.pick(i))
            cv.tag_bind(f"cat{i}", "<Enter>", lambda e, i=i: (self.cv.configure(cursor="hand2"), self.say(self.categories[i][1])))
            cv.tag_bind(f"cat{i}", "<Leave>", lambda e: self.cv.configure(cursor=""))
            if not self.cat_shown(i):
                cv.itemconfigure(f"cat{i}", state="hidden")
        hl = self.photo(("hl", cw), lambda: glass((cw, self.slab_h), pal.GLOW, 92, 0, left_bar=mix(pal.GLOW, pal.CORE, 0.25)))
        y = self.cat_y(self.cat)
        self.hl_y = y
        cv.create_image(cx, y, image=hl, anchor="nw", tags=("chrome", "hl"))
        self.hl_line = cv.create_image(cx, y + self.slab_h - 1, anchor="w", tags=("chrome", "hl"))
        if not self.cat_shown(self.cat):
            cv.itemconfigure("hl", state="hidden")
        self.mark_cats()
        self.draw_cat_bar()
        # the help line
        cv.create_line(0, L["bottom"] + 8, self.size[0], L["bottom"] + 8, fill=mix(pal.BG, pal.GLOW, 0.20), tags="chrome")
        self.help = cv.create_text(self.size[0] // 2, (L["bottom"] + 8 + self.size[1]) // 2, text=self.categories[self.cat][1],
                                   fill=mix(pal.FG, pal.BG, 0.12), font=(pal.font, 10), tags="chrome", width=self.size[0] - 120)
        self.cv.coords(self.sheet_window, L["sheet_x"], L["sheet_y"])
        self.sheet.configure(width=L["sheet_w"], height=L["sheet_h"])
        self.line_anim = {"kind": "line", "item": self.hl_line, "canvas": cv, "w": cw, "h": 12, "born": self.clock(), "x": cx}
        self.anim = [a for a in self.anim if a.get("kind") != "line" or a.get("canvas") is not cv] + [self.line_anim]

    def mark_cats(self):
        for i in range(len(self.categories)):
            on = i == self.cat
            self.cv.itemconfigure(f"catname{i}", fill=self.pal.FG if on else mix(self.pal.FG, self.pal.BG, 0.25))
            self.cv.itemconfigure(f"catn{i}", fill=self.pal.FG if on else self.pal.DIM)
        self.cv.tag_raise("hl")
        for i in range(len(self.categories)):
            self.cv.tag_raise(f"catname{i}")
            self.cv.tag_raise(f"catn{i}")

    def count(self, parts):
        n = 0
        for part in parts:
            if part == "@world":
                n += 2
            elif part == "@presets":
                n += len(pages.PRESET_CARDS) + 1
            elif isinstance(part, str):
                n += self.special_count(part)
            else:
                n += len(part["entries"]) + (1 if part.get("master") is not None else 0) + (1 if part.get("extra") else 0)
        return n

    def part(self, title, entries, note="", master=None, extra=None):
        """One group on the sheet: its title, a note under it, the switch for the whole feature, its settings (the
        numbers and choices first, then the switches, as the usual pages show them)."""
        entries = [e for e in entries if e["kind"] not in SWITCHES] + [e for e in entries if e["kind"] in SWITCHES]
        return {"title": title, "entries": entries, "note": note, "master": master, "extra": extra}

    def special_part(self, part, width):
        """A part of the sheet a page draws itself (the Options page: a real page, read live)."""

    def special_count(self, part):
        return 0

    def prepare_sheet(self):
        """Worked out before each drawing of the sheet (the Rules page: rows the server does not use right now)."""

    def entries(self, name):
        out = []
        for entry in self.sections.get(name, []):
            if entry["key"] == "bots_head_start" and getattr(self.tab, "head_start_done", False):
                continue
            out.append(entry)
        return [e for e in out if e["kind"] not in SWITCHES] + [e for e in out if e["kind"] in SWITCHES]

    def say(self, text):
        """The help line at the bottom. (2026-12-12, long texts were cut off) What fits in its strip shows there; a longer text
        shows in a glass panel that rises from the strip, tall enough for all of it, and goes once the mouse leaves what
        it is about."""
        text = text or ""
        try:
            self.cv.itemconfigure(self.help, text=text)
            box = self.cv.bbox(self.help)
        except (tk.TclError, AttributeError):
            return
        room = self.size[1] - (self.L["bottom"] + 8) - 2      # the strip's height: two lines, or one with large fonts
        if not text or not box or box[3] - box[1] <= room:
            self.hide_tip()
            return
        self.cv.itemconfigure(self.help, text="")
        self.show_tip(text, box[3] - box[1])

    def show_tip(self, text, text_h):
        pal, (width, height) = self.pal, self.size
        pw, ph = width - 80, text_h + 26
        x0, y0 = (width - pw) // 2, height - 6 - ph
        try:
            pointer = self.cv.winfo_pointery() - self.cv.winfo_rooty()
        except tk.TclError:
            pointer = -1
        if pointer >= y0 - 6:                       # the panel would land under the mouse: it shows at the top instead
            y0 = self.L["top"] + 8
        if self.bg_image is not None:
            base = self.bg_image.crop((x0, y0, x0 + pw, y0 + ph)).convert("RGBA")
        else:
            base = Image.new("RGBA", (pw, ph), rgb(pal.BG) + (255,))
        base.alpha_composite(glass((pw, ph), pal.PANEL, 240, 232, edge=pal.GLOW, edge_alpha=130, chamfer=10))
        tip = getattr(self, "tip", None)
        if tip is None or not tip.winfo_exists():
            tip = self.tip = tk.Canvas(self.cv, highlightthickness=0, bd=0, bg=pal.BG)
            for wheel in ("<MouseWheel>", "<Button-4>", "<Button-5>"):
                tip.bind(wheel, self.wheel)
        tip.configure(width=pw, height=ph)
        tip.delete("all")
        self.tip_photo = ImageTk.PhotoImage(base, master=tip)
        tip.create_image(0, 0, image=self.tip_photo, anchor="nw")
        tip.create_text(pw // 2, ph // 2, text=text, fill=pal.FG, font=(pal.font, 10), width=width - 120, justify="center")
        # what the text is about: the panel goes once the mouse leaves it
        self.tip_about = None
        try:
            for tag in self.sheet.gettags("current"):
                if tag != "content" and tag != "current":
                    self.tip_about = self.sheet.bbox(tag)
                    break
        except tk.TclError:
            pass
        tip.tk.call("raise", tip._w)              # (a Canvas's own lift() raises its items, not the widget)
        steps = [14, 8, 4, 1, 0] if y0 > self.L["top"] + 8 else [0]
        self.tip_job = getattr(self, "tip_job", 0) + 1
        job = self.tip_job

        def rise(i=0):
            if job != self.tip_job:
                return
            try:
                tip.place(x=x0, y=y0 + steps[i])
            except tk.TclError:
                return
            if i + 1 < len(steps):
                self.after(16, lambda: rise(i + 1))
        rise()

    def hide_tip(self, back_to_category=False):
        tip = getattr(self, "tip", None)
        self.tip_job = getattr(self, "tip_job", 0) + 1
        if tip is not None:
            try:
                if tip.winfo_manager():                   # placed (shown, or about to be: not only once it is drawn)
                    tip.place_forget()
                    if back_to_category:
                        self.cv.itemconfigure(self.help, text=self.categories[self.cat][1])
            except tk.TclError:
                pass

    def tip_motion(self, event):
        tip = getattr(self, "tip", None)
        try:
            if tip is None or not tip.winfo_manager():
                return
        except tk.TclError:
            return
        box, y = getattr(self, "tip_about", None), self.sheet.canvasy(event.y)
        if box is None or not (box[0] - 2 <= event.x <= box[2] + 2 and box[1] - 2 <= y <= box[3] + 2):
            self.hide_tip(back_to_category=True)

    # ----- the Home page's picture, faint, behind everything -----
    def home_picture(self):
        """The picture the Home page shows now (its rotation of assets\\press), as a file path, or None."""
        try:
            folder = os.path.join(pages.G.HERE, "assets", "press")
            names = pages.G.press_names(os.listdir(folder))
            if not names:
                return None
            return os.path.join(folder, names[getattr(self.app, "hero_index", 0) % len(names)])
        except Exception:
            return None

    def composed(self, path):
        """The picture covering the page, mixed into the background at 20%, with a veil that keeps the left side calm."""
        width, height = self.size
        key = (path, width, height)
        if key in self.cache:
            return self.cache[key]
        base = Image.new("RGB", (width, height), rgb(self.pal.BG))
        if path:
            try:
                pic = Image.open(path).convert("RGB")
                scale = max(width / pic.width, height / pic.height)
                pic = pic.resize((max(1, int(pic.width * scale)), max(1, int(pic.height * scale))), Image.LANCZOS)
                left, top = (pic.width - width) // 2, (pic.height - height) // 2
                pic = pic.crop((left, top, left + width, top + height))
                base = Image.blend(base, pic, 0.20)
            except Exception:
                pass
        veil = Image.new("RGB", (width, height), rgb(self.pal.BG))
        base = Image.composite(veil, base, hgrad(width, height, 160, 50))
        glow = Image.new("RGB", (width, height), rgb(self.pal.GLOW))
        spot = Image.new("L", (width // 8, height // 8))
        spot.putdata([int(34 * max(0.0, 1 - math.hypot(x / (width / 8) - 0.12, (y / (height / 8)) * 1.3))) for y in range(height // 8) for x in range(width // 8)])
        base = Image.composite(glow, base, spot.resize((width, height), Image.BILINEAR))
        self.cache = {k: v for k, v in self.cache.items() if k[1:] == (width, height)}
        self.cache[key] = base
        return base

    def draw_background(self, force=False):
        if not self.size[0]:
            return
        path = self.home_picture()
        if path == self.bg_name and not force:
            return
        self.bg_name = path
        if self.bg_image is None or force:
            self.show_background(self.composed(path))
            return
        # (2026-12-12, smoothness) the new picture and the steps between are made on a helper thread (Pillow does its work
        # outside Python's lock); the frames only show what is ready, one step every other frame
        import threading
        start, size, job = self.bg_image, self.size, {"ready": [], "done": False}
        self.fade = {"job": job, "shown": 0, "tick": 0}

        def work():
            try:
                end = self.composed(path)
                x, y, w_, h_ = self.L["sheet_x"], self.L["sheet_y"], self.L["sheet_w"], self.L["sheet_h"]
                for step in range(1, FADE_STEPS + 1):
                    image = end if step == FADE_STEPS else Image.blend(start, end, step / FADE_STEPS)
                    job["ready"].append((image, image.crop((x, y, x + w_, y + h_))))
            except Exception:
                pass
            job["done"] = True

        if size == self.size:
            threading.Thread(target=work, daemon=True).start()

    def fade_step(self):
        fade = self.fade
        if fade is None:
            return
        fade["tick"] += 1
        ready = fade["job"]["ready"]
        if fade["shown"] < len(ready) and fade["tick"] % 2 == 0:
            image, piece = ready[fade["shown"]]
            fade["shown"] += 1
            self.show_background(image, piece)
        if fade["job"]["done"] and fade["shown"] >= len(ready):
            self.fade = None

    def show_background(self, image, piece=None):
        """The background picture behind the page, and its piece behind the sheet. The Tk pictures are filled in place
        (paste) once they exist, which is quicker than making new ones and keeps the canvas items as they are."""
        self.bg_image = image
        x, y = self.L["sheet_x"], self.L["sheet_y"]
        if piece is None:
            piece = image.crop((x, y, x + self.L["sheet_w"], y + self.L["sheet_h"]))
        photo, held = self.photos.get("bg"), self.photos.get("sheet_bg")
        if photo is not None and held is not None and (photo.width(), photo.height()) == image.size and \
                (held.width(), held.height()) == piece.size and self.cv.find_withtag("bg"):
            photo.paste(image)
            held.paste(piece)
            return
        photo = ImageTk.PhotoImage(image, master=self.cv)
        self.photos["bg"] = photo
        self.cv.delete("bg")
        self.cv.create_image(0, 0, image=photo, anchor="nw", tags="bg")
        self.cv.tag_lower("bg")
        piece = ImageTk.PhotoImage(piece, master=self.sheet)
        self.photos["sheet_bg"] = piece
        self.sheet.delete("bg")
        self.sheet.create_image(0, self.sheet.canvasy(0), image=piece, anchor="nw", tags="bg")
        self.sheet.tag_lower("bg")

    # ----- picking a category: the highlight glides there and its light opens again -----
    def pick(self, index):
        if index == self.cat:
            return
        if not self.cat_shown(index):                  # (2026-12-13) a category scrolled out of the list: scroll to it first
            self.cat_first = max(0, min(index - self.cat_room // 2, len(self.categories) - self.cat_room))
            self.draw_frame()
        self.cat = index
        self.cv.itemconfigure("hl", state="normal")
        self.glide = {"from": self.hl_y, "to": self.cat_y(index), "born": self.clock()}
        self.line_anim["born"] = self.clock()
        self.mark_cats()
        self.say(self.categories[index][1])
        self.sheet.yview_moveto(0)
        self.redraw_sheet(enter=True)

    # ----- the sheet -----
    def redraw_sheet(self, enter=False):
        self._pending = None
        if not self.size[0]:
            return
        s, pal = self.sheet, self.pal
        s.delete("content")
        self.rows_art = {}
        self.anim = [a for a in self.anim if a.get("canvas") is not s]
        width = self.L["sheet_w"] - 12
        self.y = 0
        name, blurb, sections = self.categories[self.cat]
        s.create_text(0, 4, text=name, anchor="nw", fill=pal.FG, font=(pal.font, 19), tags="content")
        title_w = self.f_title.measure(name)
        self.y = 46
        if title_w + 16 + self.f[9].measure(blurb) <= self.L["sheet_w"]:
            s.create_text(title_w + 16, 18, text=blurb, anchor="w", fill=pal.DIM, font=(pal.font, 9), tags="content")
        else:   # (2026-12-15) a narrow window or large text: the words go under the title, on as many lines as they need
            item = s.create_text(0, 40, text=blurb, anchor="nw", fill=pal.DIM, font=(pal.font, 9), width=width, tags="content")
            self.y = max(46, s.bbox(item)[3] + 8)
        self.prepare_sheet()
        for part in sections:
            if part == "@world":
                self.world_part(width)
            elif part == "@presets":
                self.presets_part(width)
            elif isinstance(part, str):
                self.special_part(part, width)
            else:
                self.group(part, width)
        s.configure(scrollregion=(0, 0, width, self.y + 8))
        s.coords("bg", 0, s.canvasy(0))
        self.draw_bar()
        if enter:
            self.enter_items = s.find_withtag("content")
            self.enter_born = self.clock()
            for item in self.enter_items:
                s.move(item, 18, 0)
            self.enter_moved = 18

    def group(self, part, width):
        s, pal = self.sheet, self.pal
        master = part.get("master")
        on = master is None or w.is_on(master.get())
        self.y += 10
        bar = self.photo(("gtitle", width), lambda: glass((width, 30), pal.GLOW, 52, 0, bottom=(pal.GLOW, 82)), master=s)
        s.create_image(0, self.y, image=bar, anchor="nw", tags="content")
        s.create_text(12, self.y + 15, text=part["title"].upper(), anchor="w", fill=mix(pal.FG, pal.BG, 0.2), font=self.f_bold, tags="content")
        if master is not None:
            self.toggle(width - 8, self.y + 15, on, lambda m=master: self.flip(m), word=True)
        self.y += 32
        if part.get("note"):
            item = s.create_text(12, self.y + 3, text=part["note"], anchor="nw", fill=pal.DIM, font=self.f[9], width=width - 24, tags="content")
            self.y = s.bbox(item)[3] + 6
        if part.get("extra") == "ah":
            self.button_row(width, "Removes everything the simulator listed. Listings from you and bot players stay.",
                            "Clear the auction house...", self.logic.clear_auction_house, on)
        if part.get("extra") == "perks":
            self.perks_row(width, on)
        if part.get("extra") == "model" and hasattr(self.tab, "ai_model"):
            self.model_row(width, on)
        for entry in part["entries"]:
            self.row(entry, width, on)

    def row_base(self, width, key, tip, enabled):
        s, pal = self.sheet, self.pal
        y = self.y + 3
        normal = self.photo(("row", width), lambda: glass((width, self.ROW_H), pal.PANEL, 205, 128, edge=pal.FG, edge_alpha=16), master=s)
        lit = self.photo(("rowlit", width), lambda: glass((width, self.ROW_H), mix(pal.PANEL, pal.GLOW, 0.22), 225, 150, edge=pal.GLOW, edge_alpha=140), master=s)
        tag = f"row:{key}"
        item = s.create_image(0, y, image=lit if self.hover == key else normal, anchor="nw", tags=("content", tag))
        if enabled:
            s.tag_bind(tag, "<Enter>", lambda e: (self.set_hover(key), self.say(tip)))
        self.rows_art = getattr(self, "rows_art", {})
        self.rows_art[key] = (item, normal, lit)
        self.y = y + self.ROW_H
        return y, tag

    def set_hover(self, key):
        if key == self.hover:
            return
        for k in (self.hover, key):
            art = getattr(self, "rows_art", {}).get(k)
            if art:
                try:
                    self.sheet.itemconfigure(art[0], image=art[2] if k == key else art[1])
                except tk.TclError:
                    pass
        self.hover = key

    def label(self, x, y, text, enabled, tag):
        colour = self.pal.FG if enabled else mix(self.pal.FG, self.pal.BG, 0.6)
        return self.sheet.create_text(x, y, text=text, anchor="w", fill=colour, font=self.f[10], tags=("content", tag))

    def row(self, entry, width, enabled):
        s, pal = self.sheet, self.pal
        unused = entry["key"] in self.disabled
        enabled = enabled and not unused
        var = pages.variable_of(self.tab, entry)
        y, tag = self.row_base(width, entry["key"], entry["tip"] or entry["note"] or entry["label"], enabled)
        mid = y + self.ROW_H // 2
        self.label(14, mid, entry["label"] or "When they run", enabled, tag)
        if entry.get("dev"):
            s.create_text(14 + self.f[10].measure(entry["label"]) + 10, mid, text="DEV", anchor="w", fill=pal.OFF, font=(pal.font, 7, "bold"), tags=("content", tag))
        right = width - 12
        kind = entry["kind"]
        if kind in SWITCHES:
            command = getattr(self.tab, entry["command"]) if entry.get("command") else None
            self.toggle(right, mid, w.is_on(var.get()), lambda: self.flip(var, command), enabled=enabled, tag=tag)
        elif kind == st.CHOICE:
            self.choice(right, mid, var, entry["options"], enabled, tag)
        elif kind in NUMBERS:
            self.slider(right, mid, var, entry, enabled, tag)
        notes = [(entry["note"], pal.DIM)] if entry["note"] else []
        if unused:
            notes.append((getattr(st, "LEVEL3_UNUSED_NOTE", ""), pal.GOLD))
        if entry["key"] == "buff_range" and str(var.get()) == "extended":
            notes.append((getattr(st, "BUFF_RANGE_WARNING", ""), pal.GOLD))
        for words, colour in notes:
            if words:
                item = s.create_text(14, self.y + 2, text=words, anchor="nw", fill=colour, font=self.f[9], width=width - 28, tags="content")
                self.y = s.bbox(item)[3] + 2

    # ----- the controls -----
    def toggle(self, right, mid, on, command, enabled=True, tag="content", word=True):
        """A small quiet switch: the word (ON in the theme's colour, OFF dim) beside a slim track whose knob sits left or right."""
        s, pal = self.sheet, self.pal
        tw, th = 36, 18
        track = self.photo(("tg", on, enabled), lambda: self.toggle_art(on, enabled, tw, th), master=s)
        x = right - tw
        items = [s.create_image(x, mid - th // 2, image=track, anchor="nw", tags=("content", tag))]
        if word:
            colour = (pal.GLOW if on else pal.DIM) if enabled else mix(pal.DIM, pal.BG, 0.5)
            items.append(s.create_text(x - 9, mid, text="ON" if on else "OFF", anchor="e", fill=colour, font=(pal.font, 8, "bold"), tags=("content", tag)))
        if enabled:
            for item in items:
                s.tag_bind(item, "<Button-1>", lambda e: command())
                s.tag_bind(item, "<Enter>", lambda e: s.configure(cursor="hand2"))
                s.tag_bind(item, "<Leave>", lambda e: s.configure(cursor=""))

    def toggle_art(self, on, enabled, tw, th):
        pal = self.pal
        if on:
            image = rounded((tw, th), th // 2, pal.GLOW, 235 if enabled else 110)
            knob = disc(th - 6, pal.ON)
            image.alpha_composite(knob, (tw - th + 3, 3))
        else:
            image = rounded((tw, th), th // 2, pal.BG, 170, outline=pal.FG, outline_alpha=70 if enabled else 35)
            knob = disc(th - 6, mix(pal.FG, pal.OFF, 0.3) if enabled else mix(pal.OFF, pal.BG, 0.4))
            image.alpha_composite(knob, (3, 3))
        return image

    def flip(self, var, command=None):
        new = not w.is_on(var.get())
        var.set(("1" if new else "0") if isinstance(var, tk.StringVar) else new)
        if command is not None:
            try:
                command()
            except Exception:
                pass

    def choice(self, right, mid, var, options, enabled, tag):
        s, pal = self.sheet, self.pal
        now = var.get()
        widths = [self.f_bold.measure(text) + 24 for _value, text in options]
        total = sum(widths) + 6
        x = right - total
        h = 26
        box = self.photo(("seg", total), lambda: rounded((total, h), h // 2, pal.BG, 170, outline=pal.FG, outline_alpha=55), master=s)
        s.create_image(x, mid - h // 2, image=box, anchor="nw", tags=("content", tag))
        cx = x + 3
        for (value, text), wd in zip(options, widths):
            on = str(value) == str(now)
            if on:
                pill = self.photo(("pill", wd, enabled), lambda wd=wd: rounded((wd, h - 6), (h - 6) // 2, pal.GLOW, 235 if enabled else 110), master=s)
                s.create_image(cx, mid - (h - 6) // 2, image=pill, anchor="nw", tags=("content", tag))
            colour = (pal.ON if on else pal.DIM) if enabled else mix(pal.DIM, pal.BG, 0.4)
            item = s.create_text(cx + wd // 2, mid, text=text, fill=colour, font=self.f_bold, tags=("content", tag))
            if enabled:
                s.tag_bind(item, "<Button-1>", lambda e, v=value: var.set(v))
                s.tag_bind(item, "<Enter>", lambda e: s.configure(cursor="hand2"))
                s.tag_bind(item, "<Leave>", lambda e: s.configure(cursor=""))
            cx += wd

    def slider(self, right, mid, var, entry, enabled, tag):
        s, pal = self.sheet, self.pal
        kind = entry["kind"]
        if kind == "plain":                              # (OPTIONS) a number with its own range, not a server setting
            lo, hi, step, integer = entry["lo"], entry["hi"], entry["step"], entry.get("integer", True)
        elif kind == st.COUNT:
            lo, hi, step, integer = entry["lo"], entry["hi"], entry["step"], True
        else:
            _id, _f, _k, _l, _d, lo, hi, _t = pages.rate_field(entry["key"])
            step, integer = entry.get("step", 1 if kind == st.NUMBER else 0.25), kind == st.NUMBER
        try:
            value = float(var.get())
        except (TypeError, ValueError):
            value = float(lo)
        sw, sh = 190, 26
        num_w = 46
        x = right - num_w - 10 - sw
        unit = entry.get("unit", "%" if kind == st.PERCENT else "x" if kind == st.RATE else "")
        special = {str(k): v for k, v in (entry.get("special") or {}).items()}
        curve = 2.0 if kind != st.COUNT and (hi - lo) / (step or 1) > 120 else 1.0
        shown_text = lambda v: special.get(w.number_text(v, integer), w.number_text(v, integer) + unit)
        number = s.create_text(right, mid, text=shown_text(value), anchor="e",
                      fill=pal.FG if enabled else pal.DIM, font=(pal.font, 11, "bold"), tags=("content", tag))
        item = s.create_image(x, mid - sh // 2, anchor="nw", tags=("content", tag))
        span = float(hi - lo) or 1.0
        art = self.slider_art(sw, sh)
        place = max(0.0, min(1.0, (value - lo) / span)) ** (1.0 / curve)
        anim = {"kind": "slider", "canvas": s, "item": item, "art": art, "value": place, "shown": place, "enabled": enabled}
        self.anim.append(anim)
        if not enabled:
            return
        # (2026-12-12, the user: "a real slider that I can move") pressing anywhere on it takes hold of it; the drag is
        # followed by the whole sheet (sheet_drag), so it keeps going even off the slider, and the sheet is not redrawn
        # under the mouse until the slider is let go
        meta = {"left": x + sh // 2, "length": float(sw - sh), "lo": lo, "hi": hi, "span": span, "step": step,
                "integer": integer, "var": var, "number": number, "unit": unit, "anim": anim, "curve": curve, "text": shown_text}
        s.tag_bind(item, "<Button-1>", lambda e: self.drag_start(meta, e))
        s.tag_bind(item, "<Enter>", lambda e: s.configure(cursor="hand2"))
        s.tag_bind(item, "<Leave>", lambda e: s.configure(cursor=""))

    def drag_start(self, meta, event):
        self.drag, self.dirty = meta, False
        self.drag_to(event)

    def drag_to(self, event):
        meta = getattr(self, "drag", None)
        if meta is None:
            self.touch_move(event)
            return
        frac = max(0.0, min(1.0, (self.sheet.canvasx(event.x) - meta["left"]) / meta["length"]))
        raw = meta["lo"] + (frac ** meta["curve"]) * meta["span"]
        snapped = round(raw / meta["step"]) * meta["step"] if meta["step"] else raw
        snapped = max(meta["lo"], min(meta["hi"], snapped))
        text = w.number_text(snapped, meta["integer"])
        if meta["var"].get() != text:
            meta["var"].set(text)
        try:                                       # what the setting really holds now (the launcher may keep it lower,
            real = float(meta["var"].get())        # e.g. bots online never above the roster size)
        except (TypeError, ValueError):
            real = snapped
        meta["anim"]["value"] = meta["anim"]["shown"] = max(0.0, min(1.0, (real - meta["lo"]) / meta["span"])) ** (1.0 / meta["curve"])
        try:
            self.sheet.itemconfigure(meta["number"], text=meta["text"](real))
        except tk.TclError:
            pass

    def drag_end(self, _event=None):
        self.touch = None
        if getattr(self, "drag", None) is None:
            return
        self.drag = None
        if self.dirty:
            self.dirty = False
            self.changed()

    def slider_art(self, sw, sh):
        key = ("slider", sw, sh)
        if key not in self.cache:
            self.cache[key] = SliderArt(sw, sh, self.pal)
        return self.cache[key]

    def button_row(self, width, words, text, command, enabled):
        s, pal = self.sheet, self.pal
        y, tag = self.row_base(width, "@button:" + text, words, enabled)
        mid = y + self.ROW_H // 2
        bw = self.f_bold.measure(text) + 30
        if 14 + self.f[10].measure(words) + 6 <= width - 12 - bw:
            self.label(14, mid, words, enabled, tag)
        else:   # (2026-12-15) a narrow window or large text: the words under the row, the button alone on it
            item = s.create_text(14, self.y + 2, text=words, anchor="nw", fill=pal.DIM, font=self.f[9], width=width - 28, tags="content")
            self.y = s.bbox(item)[3] + 2
        self.button(width - 12, mid, text, command, enabled, tag)

    def perks_row(self, width, enabled):
        """(2026-12-14) every squad perk on or off at once."""
        y, tag = self.row_base(width, "@perks", "Turns every squad perk below on, or off. Each can still be set on its own.", enabled)
        mid = y + self.ROW_H // 2
        self.label(14, mid, st.SQUAD_PERKS_ALL, enabled, tag)
        right = width - 12
        for text, on in (("All off", False), ("All on", True)):
            self.button(right, mid, text, lambda v=on: pages.set_squad_perks(self.tab, v), enabled, tag)
            right -= self.f_bold.measure(text) + 36

    def button(self, right, mid, text, command, enabled, tag):
        s, pal = self.sheet, self.pal
        bw = self.f_bold.measure(text) + 30
        art = self.photo(("btn", bw), lambda: glass((bw, 28), mix(pal.PANEL, pal.GLOW, 0.32), 240, 200, edge=pal.GLOW, edge_alpha=90, chamfer=7), master=s)
        items = [s.create_image(right - bw, mid - 14, image=art, anchor="nw", tags=("content", tag)),
                 s.create_text(right - bw // 2, mid, text=text, fill=pal.FG if enabled else pal.DIM, font=self.f_bold, tags=("content", tag))]
        if enabled:
            for item in items:
                s.tag_bind(item, "<Button-1>", lambda e: command())
                s.tag_bind(item, "<Enter>", lambda e: s.configure(cursor="hand2"))
                s.tag_bind(item, "<Leave>", lambda e: s.configure(cursor=""))

    def model_row(self, width, enabled):
        s, pal = self.sheet, self.pal
        y, tag = self.row_base(width, "@model", "The AI model the chat uses. Bigger models chat better but need more video memory.", enabled)
        mid = y + self.ROW_H // 2
        self.label(14, mid, "Model", enabled, tag)
        bw = self.f_bold.measure("Change") + 30
        self.button(width - 12, mid, "Change", self.logic.change_model, enabled, tag)
        s.create_text(width - 12 - bw - 14, mid, text=self.tab.ai_model.get(), anchor="e", fill=pal.FG, font=(pal.font, 10, "bold"), tags=("content", tag))
        note = getattr(self.tab, "ai_model_note", None)
        try:
            words = note.cget("text") if note is not None else ""
        except tk.TclError:
            words = ""
        if words:
            item = s.create_text(14, self.y + 2, text=words, anchor="nw", fill=pal.DIM, font=self.f[9], width=width - 28, tags="content")
            self.y = s.bbox(item)[3] + 2

    # ----- World: the world cards and the population -----
    def world_part(self, width):
        s, pal = self.sheet, self.pal
        world, population, rates = self.logic.now()
        gap = 10
        cw = (width - 2 * gap) // 3
        ch = 150
        y = self.y + 4
        for index, (key, (name, about)) in enumerate(core.WORLDS.items()):
            x = index * (cw + gap)
            on = key == world
            art = self.photo(("wc", cw, on), lambda on=on: glass((cw, ch), mix(pal.PANEL2, pal.GLOW, 0.30) if on else pal.PANEL2,
                                                               225 if on else 190, 150 if on else 110, edge=pal.GLOW if on else pal.FG,
                                                               edge_alpha=200 if on else 34, chamfer=12), master=s)
            tag = f"world:{key}"
            s.create_image(x, y, image=art, anchor="nw", tags=("content", tag))
            gem = [(x + cw - 20, y + 12), (x + cw - 13, y + 20), (x + cw - 20, y + 32), (x + cw - 27, y + 20)]
            s.create_polygon(gem, fill=pal.GLOW if on else pal.OFF, outline=pal.CORE if on else "", tags=("content", tag))
            s.create_text(x + 14, y + 16, text=name, anchor="w", fill=pal.FG, font=(pal.font, 11, "bold"), tags=("content", tag))
            s.create_text(x + 14, y + 34, text=pages.WORLD_CARDS.get(key, about), anchor="nw", fill=pal.DIM if not on else mix(pal.FG, pal.BG, 0.2),
                          font=self.f[9], width=cw - 28, tags=("content", tag))
            if on:
                line = s.create_image(x, y + ch - 2, anchor="w", tags=("content", tag))
                self.anim.append({"kind": "line", "canvas": s, "item": line, "w": cw, "h": 10, "born": self.clock(), "x": x})
            s.tag_bind(tag, "<Button-1>", lambda e, k=key: self.logic.pick_world(k) if k != self.logic.now()[0] else None)
            s.tag_bind(tag, "<Enter>", lambda e, a=pages.WORLD_CARDS.get(key, about): (s.configure(cursor="hand2"), self.say(a)))
            s.tag_bind(tag, "<Leave>", lambda e: s.configure(cursor=""))
        self.y = y + ch + 16
        mid = self.y + 14
        s.create_text(0, mid, text="Population", anchor="w", fill=pal.FG, font=(pal.font, 10, "bold"), tags="content")
        options = [(key, label) for key, (label, *_rest) in core.POPULATIONS.items()] + [("custom", "Custom")]
        holder = tk.StringVar(self, population)

        def pick_population(*_a):
            value = holder.get()
            if value != self.logic.now()[1]:
                self.logic.population.set(value)
                self.logic.pick_population()

        holder.trace_add("write", pick_population)
        self._population_var = holder
        widths = [self.f_bold.measure(text) + 24 for _v, text in options]
        right = 100 + sum(widths) + 6
        self.choice(right, mid, holder, options, True, "content")
        words = f"{rates['crowds_per_zone']} adventurers per town  ·  {rates['bots_online']} bot players online"
        if right + 14 + self.f[9].measure(words) <= self.L["sheet_w"]:
            s.create_text(right + 14, mid, text=words, anchor="w", fill=pal.DIM, font=self.f[9], tags="content")
            self.y = mid + 22
        else:   # (2026-12-15) a narrow window or large text: on the line under the choice
            item = s.create_text(100, mid + 20, text=words, anchor="nw", fill=pal.DIM, font=self.f[9], width=width - 100, tags="content")
            self.y = s.bbox(item)[3] + 8

    # ----- scrolling -----
    def wheel(self, event):
        """One notch of the wheel: three lines up or down. The direction comes from Linux's button 4 / 5, or from the
        sign of <MouseWheel>'s delta (120 a notch on Windows, smaller steps on touchpads and macOS)."""
        region = self.sheet.cget("scrollregion").split()
        if not region or float(region[3]) <= self.L["sheet_h"]:
            return "break"
        num, delta = getattr(event, "num", None), getattr(event, "delta", 0) or 0
        if num == 4 or delta > 0:
            step = -3
        elif num == 5 or delta < 0:
            step = 3
        else:
            return "break"
        self.sheet.yview_scroll(step, "units")
        self.after_scroll()
        return "break"

    # ----- (2026-12-13) the categories, when there are more than fit -----
    def cat_y(self, i):
        return self.L["cats_y"] + (i - getattr(self, "cat_first", 0)) * (self.slab_h + self.SLAB_GAP)

    def cat_shown(self, i):
        first = getattr(self, "cat_first", 0)
        return first <= i < first + getattr(self, "cat_room", len(self.categories))

    def cats_scroll(self, first):
        first = max(0, min(int(first), len(self.categories) - self.cat_room))
        if first != self.cat_first:
            self.cat_first = first
            self.draw_frame()
            self.draw_bar()

    def cv_wheel(self, event):
        """The wheel over the left side moves the categories when they scroll; anywhere else it scrolls the settings."""
        if len(self.categories) > self.cat_room and event.x < self.L["sheet_x"] - 4:
            num, delta = getattr(event, "num", None), getattr(event, "delta", 0) or 0
            step = -1 if (num == 4 or delta > 0) else 1 if (num == 5 or delta < 0) else 0
            self.cats_scroll(self.cat_first + step)
            return "break"
        return self.wheel(event)

    def draw_cat_bar(self):
        cv, pal, L = self.cv, self.pal, self.L
        cv.delete("cbar")
        n = len(self.categories)
        if n <= self.cat_room:
            return
        x = L["cats_x"] + L["cats_w"] + 10
        y0 = L["cats_y"]
        view = self.cat_room * (self.slab_h + self.SLAB_GAP) - self.SLAB_GAP
        size = max(28.0, view * self.cat_room / n)
        ty = y0 + (view - size) * self.cat_first / max(1, n - self.cat_room)
        cv.create_line(x, y0, x, y0 + view, fill=mix(pal.BG, pal.FG, 0.18), width=2, capstyle="round", tags=("chrome", "cbar"))
        cv.create_line(x, ty, x, ty + size, fill=mix(pal.FG, pal.GLOW, 0.55), width=8, capstyle="round", tags=("chrome", "cbar"))
        cv.create_rectangle(x - 12, y0, x + 12, y0 + view, fill="", outline="", tags=("chrome", "cbar"))
        self.cbar = {"y0": y0, "view": view, "size": size, "ty": ty, "grab": None}
        cv.tag_bind("cbar", "<ButtonPress-1>", self.cat_bar_press)
        cv.tag_bind("cbar", "<B1-Motion>", self.cat_bar_move)

    def cat_bar_press(self, event):
        bar = self.cbar
        if bar["ty"] <= event.y <= bar["ty"] + bar["size"]:
            bar["grab"], bar["from"] = event.y, self.cat_first
        else:
            self.cats_scroll(self.cat_first + (self.cat_room - 1 if event.y > bar["ty"] else 1 - self.cat_room))

    def cat_bar_move(self, event):
        bar = getattr(self, "cbar", None)
        if not bar or bar.get("grab") is None:
            return
        n = len(self.categories)
        per = (bar["view"] - bar["size"]) / max(1, n - self.cat_room)
        grab, start = bar["grab"], bar["from"]
        self.cats_scroll(start + round((event.y - grab) / max(1.0, per)))
        self.cbar.update(grab=grab, **{"from": start})

    def key_scroll(self, event):
        try:
            if not self.winfo_ismapped():
                return None
            focus = self.focus_get()
        except (tk.TclError, KeyError):
            focus = None
        if isinstance(focus, (tk.Entry, tk.Text)) or getattr(focus, "winfo_class", lambda: "")() in ("TEntry", "TCombobox"):
            return None
        key = event.keysym
        if key in ("Tab", "ISO_Left_Tab"):
            back = key == "ISO_Left_Tab" or bool(event.state & 0x1)
            self.pick((self.cat + (-1 if back else 1)) % len(self.categories))
            return "break"
        view, top = self.L["sheet_h"], self.sheet.canvasy(0)
        moves = {"Prior": -view * 0.9, "Next": view * 0.9, "Up": -60, "Down": 60}
        if key == "Home":
            self.scroll_top(0)
        elif key == "End":
            self.scroll_top(self.content_height())
        elif key in moves:
            self.scroll_top(top + moves[key])
        else:
            return None
        return "break"

    # ----- (2026-12-13) touch scrolling and the scroll bar -----
    def touch_start(self, event):
        if getattr(self, "drag", None) is None:
            self.touch = {"y": event.y_root, "top": self.sheet.canvasy(0), "moved": False}

    def touch_move(self, event):
        touch = getattr(self, "touch", None)
        if touch is None:
            return
        dy = event.y_root - touch["y"]
        if not touch["moved"] and abs(dy) < 8:            # a tap stays a tap
            return
        touch["moved"] = True
        self.scroll_top(touch["top"] - dy)

    def content_height(self):
        try:
            return float(self.sheet.cget("scrollregion").split()[3])
        except (IndexError, ValueError, tk.TclError):
            return 0.0

    def scroll_top(self, top):
        """Scrolls the sheet so that this pixel of its content is at the top."""
        total, view = self.content_height(), self.L["sheet_h"]
        if total <= view:
            return
        top = max(0.0, min(float(top), total - view))
        self.sheet.yview_moveto(top / total)
        self.after_scroll()

    def after_scroll(self):
        self.hide_tip(back_to_category=True)
        self.sheet.coords("bg", 0, self.sheet.canvasy(0))
        self.draw_bar()

    def draw_bar(self):
        """A slim bar at the sheet's right edge: where the view is in the page. Its handle can be dragged and a press on
        the track moves a page. Not shown when everything fits."""
        cv, pal, L = self.cv, self.pal, self.L
        try:
            total, view = self.content_height(), L["sheet_h"]
        except (AttributeError, KeyError):
            return
        if total <= view + 1:
            cv.delete("sbar")
            return
        x = L["sheet_x"] + L["sheet_w"] + 8
        y0, y1 = L["sheet_y"], L["sheet_y"] + view
        size = max(32.0, view * view / total)
        top = self.sheet.canvasy(0)
        ty = y0 + (view - size) * (top / max(1.0, total - view))
        if not cv.find_withtag("sbar"):
            cv.create_line(x, y0, x, y1, fill=mix(pal.BG, pal.FG, 0.18), width=2, capstyle="round", tags=("sbar", "sbar-track"))
            cv.create_line(x, ty, x, ty + size, fill=mix(pal.FG, pal.GLOW, 0.55), width=8, capstyle="round", tags=("sbar", "sbar-knob"))
            cv.create_rectangle(x - 12, y0, x + 12, y1, fill="", outline="", tags=("sbar", "sbar-hit"))
            cv.tag_bind("sbar", "<ButtonPress-1>", self.bar_press)
            cv.tag_bind("sbar", "<B1-Motion>", self.bar_move)
            cv.tag_bind("sbar", "<Enter>", lambda e: cv.configure(cursor="hand2"))
            cv.tag_bind("sbar", "<Leave>", lambda e: cv.configure(cursor=""))
        cv.coords("sbar-track", x, y0, x, y1)
        cv.coords("sbar-knob", x, ty, x, ty + size)
        cv.coords("sbar-hit", x - 12, y0, x + 12, y1)
        cv.tag_raise("sbar")
        held = getattr(self, "bar", None) or {}
        self.bar = {"y0": y0, "view": view, "size": size, "ty": ty, "total": total, "grab": held.get("grab"), "from": held.get("from")}

    def bar_press(self, event):
        bar = getattr(self, "bar", None)
        if not bar:
            return
        if bar["ty"] <= event.y <= bar["ty"] + bar["size"]:          # on the handle: it follows the pointer
            bar["grab"], bar["from"] = event.y, self.sheet.canvasy(0)
        else:                                                        # on the track: a page toward the press
            bar["grab"] = None
            step = bar["view"] * 0.9
            self.scroll_top(self.sheet.canvasy(0) + (step if event.y > bar["ty"] else -step))

    def bar_move(self, event):
        bar = getattr(self, "bar", None)
        if not bar or bar.get("grab") is None:
            return
        room = max(1.0, bar["view"] - bar["size"])
        self.scroll_top(bar["from"] + (event.y - bar["grab"]) * (bar["total"] - bar["view"]) / room)

    # ----- the frame clock: lights, sliders, the glide, the content sliding in, the background crossfade -----
    def clock(self):
        import time
        return time.perf_counter()

    def start(self):
        if not self.ticking:
            self.ticking = True
            self.timer = Clock()
            hires(True)
            self.tick()

    def stop_ticking(self):
        if self.ticking:
            self.ticking = False
            hires(False)

    def tick(self):
        try:
            if not self.winfo_exists() or not self.winfo_ismapped():
                self.stop_ticking()
                return
        except tk.TclError:
            self.stop_ticking()
            return
        now = self.clock()
        try:
            self.frame(now)
        except tk.TclError:
            pass
        self.after(self.timer.delay(), self.tick)

    def frame(self, now):
        pal = self.pal
        glide = getattr(self, "glide", None)
        if glide is not None:
            k = min(1.0, (now - glide["born"]) / 0.45)
            e = 1 - (1 - k) ** 3
            y = glide["from"] + (glide["to"] - glide["from"]) * e
            self.cv.move("hl", 0, y - self.hl_y)
            self.hl_y = y
            if k >= 1:
                self.glide = None
        if getattr(self, "enter_moved", 0) > 0:
            k = min(1.0, (now - self.enter_born) / 0.4)
            target = 18 * (1 - k) ** 3
            step = target - self.enter_moved
            for item in self.enter_items:
                self.sheet.move(item, step, 0)
            self.enter_moved = target if k < 1 else 0
            if k >= 1 and target:
                for item in self.enter_items:
                    self.sheet.move(item, -target, 0)
        for a in self.anim:
            if a["kind"] == "line":
                intro = min(1.0, (now - a["born"]) / 0.9)
                intro = 1 - (1 - intro) ** 3
                photo = line_photo(a["canvas"], a["w"], a["h"], pal, intro, now)
            elif a["kind"] == "slider":
                a["shown"] += (a["value"] - a["shown"]) * 0.25
                if abs(a["value"] - a["shown"]) < 0.0015:
                    a["shown"] = a["value"]
                photo = a["art"].photo(a["canvas"], a["shown"], now, a["enabled"])
            else:
                continue
            if photo is not a.get("photo"):              # only a new picture is handed to Tk
                a["photo"] = photo
                a["canvas"].itemconfigure(a["item"], image=photo)
        if now - self.bg_checked > 1.0:
            self.bg_checked = now
            if getattr(self.app, "hero_index", 0) != getattr(self, "hero_seen", None):
                self.hero_seen = getattr(self.app, "hero_index", 0)
                self.draw_background()                  # the Home page moved to its next picture
        self.fade_step()


class CrystalWorldPage(CrystalPage):
    """WORLD: the world cards and population first, then the page's sections in five categories."""
    TITLE = "World"

    def make_categories(self):
        self.sections = {name: entries for column in st.sections("world", self.player, pages.preview_flags(self.app))
                         for name, entries in column}
        out = []
        for name, blurb, names in CATEGORIES:
            parts = []
            for section in names:
                if section == "@world":
                    parts.append(section)
                    continue
                if section not in self.sections:
                    continue
                entries = self.entries(section)
                master = getattr(self.tab, st.MASTERS[section]) if section in st.MASTERS else None
                extra = {"Auction house": "ah", "AI chat": "model"}.get(section)
                note = st.SECTION_NOTES.get(section, "")
                if section in SPLIT:
                    parts.append(self.part(section, [e for e in entries if e["kind"] not in SWITCHES], note, master, extra))
                    parts.append(self.part(SPLIT[section], [e for e in entries if e["kind"] in SWITCHES]))
                else:
                    parts.append(self.part(section, entries, note, master, extra))
            out.append((name, blurb, parts))
        return out


# ---------------------------------------------------------------- RULES
# (2026-12-12, the user: "Categorize very logically. If it talks about NM or Notorious monsters, it goes together ... Make
# sure not to drop any rules") every rule of launcher_settings' Rules page, by key, in eleven categories; a rule added to
# the settings later and missing here still shows, under "More rules", so none can ever be lost.
_BATTLE_NOTE, _DAMAGE_NOTE = st.SECTION_NOTES.get("Battle", ""), st.SECTION_NOTES.get("Damage", "")
RULES = [
    ("Rule set", "Era Classic, Era+, Easy mode or your own: pick one, or save your own under a name.", ["@presets"]),
    ("Experience & merits", "How fast you level, what you lose on death, fame, points and merits.", [
        ("Experience", ["map.EXP_RATE", "main.EXP_RATE", "main.BOOK_EXP_RATE", "main.FOV_RETAIL_EXP", "map.EXP_LOSS_RATE",
                        "main.EXP_CHAIN_TIME_MULTIPLIER"]),
        ("Fame and points", ["main.FAME_RATE", "main.ASSAULT_POINT_RATE", "main.TABS_RATE"]),
        ("Merits", ["map.FULL_MERITS", "map.MERIT_CAPS_EXPANDED", "map.MAX_MERIT_POINTS"])]),
    ("Combat", "HP, MP and TP, the damage dealt and taken, party buffs and level sync.", [
        ("Battle", ["map.SUBJOB_RATIO", "map.PLAYER_HP_MULTIPLIER", "map.PLAYER_MP_MULTIPLIER", "map.MOB_HP_MULTIPLIER",
                    "map.MOB_MP_MULTIPLIER", "map.PLAYER_TP_MULTIPLIER", "map.MOB_TP_MULTIPLIER"], _BATTLE_NOTE),
        ("Damage", ["main.PLAYER_DAMAGE_TAKEN_MULTIPLIER", "main.WEAPON_SKILL_POWER", "main.ELEMENTAL_POWER", "main.DARK_POWER",
                    "main.DIVINE_POWER", "main.NINJUTSU_POWER", "main.BLUE_POWER"], _DAMAGE_NOTE),
        ("Party buffs", ["buff_range"]),
        ("Level sync", ["gear_scaling_sync"])]),
    ("Notorious monsters", "When notorious monsters and land kings appear, and how strong they are.", [
        ("Spawns and timers", ["main.NM_LOTTERY_CHANCE", "main.NM_LOTTERY_COOLDOWN", "main.NM_TIMED_RESPAWN", "main.NM_TIMER_MODE",
                               "main.LAND_KINGS_TIMED"]),
        ("Strength", ["map.NM_HP_MULTIPLIER", "map.NM_MP_MULTIPLIER"], _BATTLE_NOTE),
        ("Regular monsters", ["main.MOB_RESPAWN_RATE"])]),
    ("Loot & treasure", "Drops, gil, seals, caskets, chests and coffers.", [
        ("Drops", ["map.DROP_RATE_MULTIPLIER", "map.CRYSTAL_DROP_RATE", "main.SEAL_DROP_MINUTES", "main.TRADEABLE_DROPS"]),
        ("Gil", ["map.MOB_GIL_MULTIPLIER", "map.ALL_MOBS_GIL_BONUS", "main.GIL_RATE"]),
        ("Treasure", ["main.CASKET_DROP_RATE", "main.TREASURE_WAIT_MULTIPLIER", "main.CASKET_SHOW_CODE"])]),
    ("Market & shops", "The auction house, NPC prices and the guild shops.", [
        ("Auction house", ["main.AH_PRICE_RATE", "main.AH_OUT_OF_ERA", "map.AH_ANYWHERE", "dyna_currency_ah"]),
        ("Shops", ["main.NPC_SELL_RATE", "main.GUILD_SHOPS_ALWAYS_OPEN", "main.GUILD_SHOPS_ALWAYS_STOCKED"])]),
    ("Skills & crafting", "Combat and magic skill-ups, blue magic, crafting and the guilds.", [
        ("Skill-ups", ["map.SKILLUP_CHANCE_MULTIPLIER", "defense_skillups_always", "map.BLUE_LEARN_MULTIPLIER"]),
        ("Crafting", ["map.CRAFT_CHANCE_MULTIPLIER", "map.CRAFT_HQ_CHANCE_MULTIPLIER", "all_crafts", "main.GUILD_ALL_CONTRACTS"])]),
    ("Travel", "Getting around: warps, speed, mounts, Sneak and Invisible.", [
        ("Getting around", ["fast_travel", "main.JEUNO_OP_WARP", "map.BASE_SPEED", "main.SNEAK_INVIS_DURATION_MULTIPLIER", "mazurka_retail"]),
        ("Mounts", ["main.MOUNTS", "map.MOUNT_SPEED", "main.ZONE_AUTO_DISMOUNT"])]),
    ("Content & quests", "Expansions, quests, Dynamis, Field Support and your nation.", [
        ("Expansions", ["main.ENABLE_COP", "main.ENABLE_TOAU", "pankration"]),
        ("Quests", ["short_quest_waits", "main.NEW_CHARACTER_CUTSCENE", "main.AF_UPGRADE_MIDNIGHT"]),
        ("Dynamis", ["main.DYNAMIS_LOCKOUT"]),
        ("Field and nation", ["main.ENABLE_FIELD_SUPPORT", "main.CONQUEST_OWN_FIRST"])]),
    ("Bags & storage", "Inventory space, stacks, account storage and the moogles.", [
        ("Bags and storage", ["full_bags", "modern_stacks", "xitrove"]),
        ("Moogles", ["main.EPHEMERAL_MOOGLES", "main.ANCESTRY_MOOGLES"])]),
    ("Squad", "Calling your squad mates, their gear and how they behave.", [
        ("Calling", ["squad_call_cooldown", "main.SQUAD_FALLEN_RECALL", "main.SQUAD_MATES_RAISABLE"]),
        ("Gear and spells", ["squad_gear", "squad_keep_gear", "spell_scrolls"]),
        ("In the field", ["squad_aggro", "training_dummies", "main.QUIET_CHATTER"]),
        (st.SQUAD_PERKS_SECTION, ["squad_perk_" + name for name in (
            "supplies", "spells", "maxSkills", "keepLevel", "callBack", "fastRest", "noShare", "ownerMerits", "ownerProgress",
            "jobAnywhere", "levelLimit", "noAfflictor")], st.SECTION_NOTES[st.SQUAD_PERKS_SECTION])]),
    ("Hobbies", "Fishing, chocobos and the card game.", [
        ("Fishing", ["map.FISHING_SKILL_MULTIPLIER", "map.FISHING_MINIGAME"]),
        ("Chocobos", ["main.CHOCOBO_RAISING_PACE", "main.DIG_SKILL_RATE"]),
        ("Tetra Master", ["main.TM_CARD_DROP_RATE", "main.TM_CASKET_CARD_RATE", "main.TM_GIL_RATE", "main.TM_PRICE_RATE"])]),
]


class CrystalRulesPage(CrystalPage):
    """RULES: the rule sets and My builds first, then every rule in logical categories."""
    TITLE = "Rules"

    def make_categories(self):
        entries = [e for column in st.sections("rules", self.player, pages.preview_flags(self.app)) for _name, es in column for e in es]
        by_key = {e["key"]: e for e in entries}
        placed, out = set(), []
        for name, blurb, groups in RULES:
            parts = []
            for group in groups:
                if group == "@presets":
                    parts.append(group)
                    continue
                title, keys, note = (group + ("",))[:3]
                found = [by_key[k] for k in keys if k in by_key]
                placed.update(e["key"] for e in found)
                if found:
                    parts.append(self.part(title, found, note, extra="perks" if title == st.SQUAD_PERKS_SECTION else None))
            if parts:
                out.append((name, blurb, parts))
        rest = [e for e in entries if e["key"] not in placed]
        if rest:                                      # a rule added later: never lost
            out.append(("More rules", "Rules added since this page was laid out.", [self.part("More rules", rest)]))
        self.all_keys = {e["key"] for e in entries}
        return out

    def prepare_sheet(self):
        self.rates = self.tab.collect()
        level3 = bool(self.rates.get("xitrove")) and bool(self.rates.get("xitrove_squad_bags"))
        self.disabled = set(getattr(st, "LEVEL3_UNUSED", ())) if level3 else set()

    def presets_part(self, width):
        s, pal = self.sheet, self.pal
        item = s.create_text(0, self.y + 2, text="Iron, Steel, Silver and Randomized characters play by their mode's own rules: "
                             "these settings are for your other characters.", anchor="nw", fill=pal.GOLD, font=self.f[9],
                             width=width, tags="content")
        self.y = s.bbox(item)[3] + 10
        names = [name for name, _words in pages.PRESET_CARDS]
        now = st.preset_now(core, self.rates, names, self.player)
        gap = 10
        count = max(1, len(pages.PRESET_CARDS))
        cw, ch = (width - gap * (count - 1)) // count, 128
        y = self.y
        for index, (name, words) in enumerate(pages.PRESET_CARDS):
            x = index * (cw + gap)
            on = name == now
            art = self.photo(("preset", cw, on), lambda on=on: glass((cw, ch), mix(pal.PANEL2, pal.GLOW, 0.30) if on else pal.PANEL2,
                                                                    225 if on else 190, 150 if on else 110, edge=pal.GLOW if on else pal.FG,
                                                                    edge_alpha=200 if on else 34, chamfer=12), master=s)
            tag = f"preset:{index}"
            s.create_image(x, y, image=art, anchor="nw", tags=("content", tag))
            gem = [(x + cw - 20, y + 12), (x + cw - 13, y + 20), (x + cw - 20, y + 32), (x + cw - 27, y + 20)]
            s.create_polygon(gem, fill=pal.GLOW if on else pal.OFF, outline=pal.CORE if on else "", tags=("content", tag))
            s.create_text(x + 14, y + 16, text=name, anchor="w", fill=pal.FG, font=(pal.font, 11, "bold"), tags=("content", tag))
            s.create_text(x + 14, y + 34, text=words, anchor="nw", fill=mix(pal.FG, pal.BG, 0.2) if on else pal.DIM,
                          font=self.f[9], width=cw - 28, tags=("content", tag))
            if on:
                line = s.create_image(x, y + ch - 2, anchor="w", tags=("content", tag))
                self.anim.append({"kind": "line", "canvas": s, "item": line, "w": cw, "h": 10, "born": self.clock(), "x": x})
            s.tag_bind(tag, "<Button-1>", lambda e, n=name: self.logic.pick_preset(n))
            s.tag_bind(tag, "<Enter>", lambda e, t=words: (s.configure(cursor="hand2"), self.say(t)))
            s.tag_bind(tag, "<Leave>", lambda e: s.configure(cursor=""))
        self.y = y + ch + 8
        if now is None:
            s.create_text(0, self.y + 6, text="YOUR OWN RATES", anchor="w", fill=pal.GOLD, font=(pal.font, 8, "bold"), tags="content")
            self.y += 16
        # My builds: the rate profiles, as on the usual page (its own Load / Save as / Import / Export)
        self.group(self.part("My builds", [], "Your own settings saved under a name, to load later or share as .txt files."), width)
        y, tag = self.row_base(width, "@builds", "Pick a saved build, then Load it; or Save as to keep these settings under a name.", True)
        mid = y + self.ROW_H // 2
        old = getattr(self, "_combo", None)
        if old is not None:
            try:
                old.destroy()
            except tk.TclError:
                pass
        from tkinter import ttk
        combo = ttk.Combobox(s, values=core.list_profiles(pages.G.HERE), state="readonly", width=18)
        combo.set(self.tab.profile.get())
        self._combo = combo
        s.create_window(14, mid, window=combo, anchor="w", tags=("content", tag))
        right = width - 12
        for text, action in reversed((("Load", "load_profile"), ("Save as", "save_profile"), ("Import", "import_profile"), ("Export", "export_profile"))):
            bw = self.f_bold.measure(text) + 30
            self.button(right, mid, text, lambda a=action: self.build_action(a), True, tag)
            right -= bw + 6
        # the rules the newer pages do not show yet, if any, and the classic list with every one
        missing = st.missing_keys(self.rates)
        words = f"{len(missing)} newer setting(s) only on the classic list" if missing else "Every rule on one long list"
        y, tag = self.row_base(width, "@classic", words, True)
        mid = y + self.ROW_H // 2
        self.label(14, mid, words, True, tag)
        self.button(width - 12, mid, "Classic settings list", lambda: pages.show_classic(self.app), True, tag)

    def build_action(self, action):
        combo = getattr(self, "_combo", None)
        try:
            self.logic.profile.set(combo.get() if combo is not None else "")
            self.logic.profile_action(action)
        finally:
            self.changed()


# ---------------------------------------------------------------- the top bar: a light under the page shown
class NavLight(tk.Canvas):
    """In place of the 3-pixel gold line under the top bar's buttons: a light that opens from the centre and keeps
    rippling outward while its page is shown."""

    def __init__(self, line):
        super().__init__(line, height=10, bg=w.BG, highlightthickness=0, bd=0)
        self.pal = Palette()
        self.on, self.born, self.item, self.photo = False, 0.0, self.create_image(0, 5, anchor="w"), None
        self.bind("<Destroy>", lambda e: self.set(False) if e.widget is self else None)

    def set(self, on):
        import time
        if on and not self.on:
            self.born = time.perf_counter()
            self.timer = Clock()
            hires(True)
            self.on = True
            self.tick()
        elif not on and self.on:
            self.on = False
            hires(False)
            try:
                self.itemconfigure(self.item, image="")
            except tk.TclError:
                pass                                   # the window is going away

    def tick(self):
        import time
        try:
            if not self.on or not self.winfo_exists():
                return
            width = self.winfo_width()
            if width > 4 and self.winfo_ismapped():
                now = time.perf_counter()
                intro = min(1.0, (now - self.born) / 0.9)
                photo = line_photo(self, width, 10, self.pal, 1 - (1 - intro) ** 3, now)
                if photo is not self.photo:
                    self.photo = photo
                    self.itemconfigure(self.item, image=photo)
            self.after(self.timer.delay(), self.tick)
        except tk.TclError:
            pass


_INSTALLED = False


def install():
    """Puts the crystal WORLD, RULES, OPTIONS, SQUADS and SYSTEM pages and the top bar's light in place."""
    global _INSTALLED
    if Image is None or _INSTALLED:
        return
    _INSTALLED = True
    CrystalWorldPage.LOGIC, CrystalRulesPage.LOGIC = pages.WorldPage, pages.RulesPage
    pages.WorldPage, pages.RulesPage = CrystalWorldPage, CrystalRulesPage
    try:                                               # OPTIONS in the crystal look
        import launcher_crystal_options
        launcher_crystal_options.install()
    except Exception:
        import traceback
        traceback.print_exc()
    try:                                               # (2026-12-15) SQUADS in the crystal look
        import launcher_crystal_squad
        launcher_crystal_squad.install()
    except Exception:
        import traceback
        traceback.print_exc()
    try:                                               # (2026-12-15) SYSTEM in the crystal look
        import launcher_crystal_system
        launcher_crystal_system.install()
    except Exception:
        import traceback
        traceback.print_exc()

    usual_init = pages.NavButton.__init__

    def nav_init(self, button, line):
        usual_init(self, button, line)
        try:
            line.configure(height=10)
            self.light = NavLight(line)
            self.light.place(x=0, y=0, relwidth=1.0, height=10)
        except Exception:
            self.light = None

    def set_active(self, on):
        self.button.set_active(on)
        if getattr(self, "light", None) is not None:
            self.line.configure(bg=w.BG)
            self.light.set(on)
        else:
            self.line.configure(bg=w.GOLD if on else w.BG)

    pages.NavButton.__init__ = nav_init
    pages.NavButton.set_active = set_active
