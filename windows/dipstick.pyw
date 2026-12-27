"""Dipstick: Claude plan usage in the Windows tray, with an optional desktop widget.

Compact: plan limits as bars. Click: expands to the full /usage detail.
Drag to move, right-click for menu. Reads the OAuth token Claude Code keeps in
~/.claude/.credentials.json (never refreshes or writes it).
"""
import json, os, threading, time, urllib.request, urllib.error
import tkinter as tk
from datetime import datetime, timezone

CRED = os.path.join(os.path.expanduser(os.environ.get("CLAUDE_CONFIG_DIR", "~/.claude")), ".credentials.json")
HERE = os.path.dirname(os.path.abspath(__file__))
STATE = os.path.join(HERE, "state.json")
CACHE = os.path.join(HERE, "cache.json")
URL = "https://api.anthropic.com/api/oauth/usage"
PROFILE_URL = "https://api.anthropic.com/api/oauth/profile"
POLL_S = 300

BG, PANEL, FG, DIM, TRACK = "#16161a", "#202026", "#e8e6e3", "#8a8a93", "#2c2c34"
SEV = {"normal": "#d97757", "warning": "#e0a43a", "critical": "#e0524a"}
FONT, MONO = "Segoe UI", "Consolas"
BASE = 280  # panel width in px at zoom 1; set from screen DPI at startup
ZOOM_DESK, ZOOM_POP = 1.35, 1.0  # default sizes; drag the corner grip to resize


def load_state():
    try:
        return json.load(open(STATE))
    except Exception:
        return {"x": None, "y": 40, "topmost": False, "expanded": False}


def save_state(s):
    try:
        json.dump(s, open(STATE, "w"))
    except Exception:
        pass


def fetch():
    c = json.load(open(CRED))["claudeAiOauth"]
    if c.get("expiresAt", 0) / 1000 < time.time():
        raise RuntimeError("Open Claude Code to sign in again.")
    req = urllib.request.Request(URL, headers={
        "Authorization": "Bearer " + c["accessToken"],
        "anthropic-beta": "oauth-2025-04-20",
        "User-Agent": "dipstick",
    })
    data = json.load(urllib.request.urlopen(req, timeout=20))
    data["_plan"] = plan_label(c)
    return data


_plan = {"t": 0, "label": None}


def plan_label(c):
    """Plan name from Anthropic (rechecked hourly); the saved login can be stale after a plan change."""
    if time.time() - _plan["t"] > 3600:
        try:
            req = urllib.request.Request(PROFILE_URL, headers={
                "Authorization": "Bearer " + c["accessToken"],
                "anthropic-beta": "oauth-2025-04-20",
                "User-Agent": "dipstick",
            })
            org = json.load(urllib.request.urlopen(req, timeout=20)).get("organization") or {}
            label = (org.get("plan_display_label") or "").replace(" plan", "")
            tier = org.get("rate_limit_tier") or ""
            mult = next((m for m in ("20x", "5x") if m in tier), "")
            _plan["label"] = f"{label} ({mult})" if label and mult else label or None
            _plan["t"] = time.time()
        except Exception:
            pass
    if _plan["label"]:
        return _plan["label"]
    tier = c.get("rateLimitTier") or ""
    return ((c.get("subscriptionType") or "").title() + " "
            + next((m for m in ("20x", "5x") if m in tier), "")).strip()


def _hm_format():
    """Follow the computer's 12 or 24-hour clock setting."""
    try:
        import winreg
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, r"Control Panel\International") as k:
            fmt = winreg.QueryValueEx(k, "sShortTime")[0]
        return "%H:%M" if "H" in fmt else "%I:%M %p"
    except OSError:
        return "%H:%M"


HM = _hm_format()


def hm(t):
    s = t.strftime(HM)
    return s[1:] if HM.startswith("%I") and s.startswith("0") else s


def parse_t(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00")) if s else None


def reset_text(s):
    t = parse_t(s)
    if not t:
        return ""
    secs = (t - datetime.now(timezone.utc)).total_seconds()
    if secs <= 0:
        return "resetting"
    d, r = divmod(int(secs), 86400)
    h, m = divmod(r // 60, 60)
    span = f"{d}d {h}h" if d else (f"{h}h {m}m" if h else f"{m}m")
    return f"resets in {span} · {t.astimezone().strftime('%a ') + hm(t.astimezone())}"


def limit_rows(d):
    """Normalize to [(label, pct, severity, resets_at, active)]."""
    rows = []
    fh = d.get("five_hour")
    if fh:
        rows.append(("Current session", fh.get("utilization_precise", fh.get("utilization", 0)),
                     None, fh.get("resets_at"), True))
    for L in d.get("limits") or []:
        kind = L.get("kind", "")
        if kind.startswith("session") or kind.startswith("five_hour"):
            if fh: continue
            label = "Current session"
        elif kind == "weekly_all":
            label = "Weekly · all models"
        else:
            sc = L.get("scope") or {}
            name = ((sc.get("model") or {}).get("display_name")
                    or (sc.get("surface") or {}).get("display_name")
                    or L.get("scope_key") or kind)
            label = f"Weekly · {name} only" if L.get("group") == "weekly" else name
        rows.append((label, L.get("percent_precise", L.get("percent", 0)),
                     L.get("severity"), L.get("resets_at"), L.get("is_active", True)))
    if not rows and d.get("seven_day"):
        s = d["seven_day"]
        rows.append(("Weekly · all models", s.get("utilization", 0), None, s.get("resets_at"), True))
    return rows


def sev_for(pct, sev, meter):
    if sev in SEV and sev != "normal":
        return SEV[sev]
    if pct >= meter.get("critical", 90): return SEV["critical"]
    if pct >= meter.get("warning", 75): return SEV["warning"]
    return SEV["normal"]


def work_area():
    import ctypes, ctypes.wintypes as wt
    r = wt.RECT()
    ctypes.windll.user32.SystemParametersInfoW(0x30, 0, ctypes.byref(r), 0)
    return r.left, r.top, r.right, r.bottom


def headline(d):
    """(pct, color, tooltip) for the tray icon: the highest active limit."""
    if not d:
        return None, DIM, "Dipstick: loading"
    meter = d.get("meter") or {}
    rows = [r for r in limit_rows(d) if r[4]]
    if not rows:
        return None, DIM, "Dipstick: no active limits"
    top = max(rows, key=lambda r: r[1])
    tip = "Dipstick · " + " · ".join(f"{r[0].replace('Weekly · ', 'wk ')} {r[1]:.0f}%" for r in rows)
    return top[1], sev_for(top[1], top[2], meter), tip[:127]


def tray_image(pct, color):
    """Number fills the whole icon; the background color shows severity, its fill level shows usage."""
    from PIL import Image, ImageDraw, ImageFont
    S = 64
    im = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    g = ImageDraw.Draw(im)
    g.rounded_rectangle((0, 0, S - 1, S - 1), radius=10, fill=BG)
    if pct is not None:
        h = int(S * min(100, pct) / 100)
        g.rounded_rectangle((0, S - max(h, 8), S - 1, S - 1), radius=10, fill=color)
    text = "-" if pct is None else f"{pct:.0f}"
    try:
        path = "segoeuib.ttf"
        size = 80
        while size > 10:  # largest size that fits the square
            f = ImageFont.truetype(path, size)
            l, t, r, btm = g.textbbox((0, 0), text, font=f, stroke_width=3)
            if r - l <= S - 2 and btm - t <= S - 2: break
            size -= 2
    except Exception:
        f = ImageFont.load_default()
    g.text((S / 2, S / 2), text, font=f, fill="#ffffff", anchor="mm", stroke_width=3, stroke_fill=BG)
    return im


def promote_tray_icon():
    """Keep this app's tray icon outside the ^ overflow (Windows 11 per-user setting)."""
    import sys, winreg
    base = r"Control Panel\NotifyIconSettings"
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, base) as k:
            for i in range(winreg.QueryInfoKey(k)[0]):
                name = winreg.EnumKey(k, i)
                with winreg.OpenKey(k, name, 0, winreg.KEY_READ | winreg.KEY_SET_VALUE) as sub:
                    try:
                        exe = winreg.QueryValueEx(sub, "ExecutablePath")[0]
                    except OSError:
                        continue
                    if os.path.normcase(exe) == os.path.normcase(sys.executable):
                        winreg.SetValueEx(sub, "IsPromoted", 0, winreg.REG_DWORD, 1)
    except OSError:
        pass


class Panel:
    """One window showing usage. desk=True: draggable desktop widget. desk=False: tray popup."""

    def __init__(self, app, win, desk):
        self.app, self.win, self.desk = app, win, desk
        win.overrideredirect(True)
        win.attributes("-toolwindow", True)
        win.attributes("-alpha", 0.97)
        win.configure(bg=BG, highlightthickness=1, highlightbackground=TRACK)
        self.key = "zoom_desk" if desk else "zoom_pop"
        self.zoom = app.st.get(self.key, ZOOM_DESK if desk else ZOOM_POP)
        self.body = tk.Frame(win, bg=BG)
        self.body.pack(fill="both")
        self._drag = self._rs = None
        self.grip = tk.Label(win, text="◢" if desk else "◤", bg=BG, fg=DIM,
                             cursor="size_nw_se", font=(FONT, 9))
        self.grip.bind("<ButtonPress-1>", self.rs_press)
        self.grip.bind("<B1-Motion>", self.rs_motion)
        self.grip.bind("<ButtonRelease-1>", self.rs_release)

    @property
    def W(self):
        return int(BASE * self.zoom)

    def z(self, n):
        return max(1, round(n * self.zoom))

    def rs_press(self, e):
        self._rs = (e.x_root, self.W)

    def rs_motion(self, e):
        if not self._rs: return
        x0, w0 = self._rs
        dx = e.x_root - x0
        zoom = max(0.75, min(3.0, (w0 + (dx if self.desk else -dx)) / BASE))
        if abs(zoom - self.zoom) >= 0.03:
            self.zoom = zoom
            self.render()
            if not self.desk: self.app.place_pop()

    def rs_release(self, e):
        self._rs = None
        self.app.st[self.key] = round(self.zoom, 2)
        save_state(self.app.st)

    @property
    def expanded(self):
        return True if not self.desk else self.app.st.get("expanded", False)

    def bind_all(self, w):
        w.bind("<ButtonPress-1>", self.press)
        w.bind("<B1-Motion>", self.motion)
        w.bind("<ButtonRelease-1>", self.release)
        w.bind("<Button-3>", lambda e: self.app.menu.tk_popup(e.x_root, e.y_root))
        for c in w.winfo_children():
            self.bind_all(c)

    def press(self, e):
        self._drag = (e.x_root, e.y_root, self.win.winfo_x(), self.win.winfo_y(), False)

    def motion(self, e):
        if not self.desk or not self._drag: return
        sx, sy, wx, wy, moved = self._drag
        dx, dy = e.x_root - sx, e.y_root - sy
        if moved or abs(dx) + abs(dy) > 4:
            self._drag = (sx, sy, wx, wy, True)
            self.win.geometry(f"+{wx + dx}+{wy + dy}")

    def release(self, e):
        st = self.app.st
        if self._drag and self._drag[4]:
            st["x"], st["y"] = self.win.winfo_x(), self.win.winfo_y()
        elif self.desk:
            st["expanded"] = not st.get("expanded")
            self.render()
        save_state(st)
        self._drag = None

    def lbl(self, parent, text, size=9, color=FG, bold=False, font=FONT, **kw):
        return tk.Label(parent, text=text, bg=parent["bg"], fg=color,
                        font=(font, round(size * self.zoom), "bold" if bold else "normal"), anchor="w", **kw)

    def bar(self, parent, pct, color, h=None):
        h = h or self.z(6)
        w = self.W - self.z(28)
        c = tk.Canvas(parent, width=w, height=h, bg=TRACK, highlightthickness=0, bd=0)
        c.create_rectangle(0, 0, max(0, min(100, pct)) / 100 * w, h, fill=color, width=0)
        return c

    def render(self):
        for c in self.body.winfo_children():
            c.destroy()
        a, exp = self.app, self.expanded
        d = a.data
        self.body.configure(padx=self.z(14), pady=self.z(12))
        self.grip.configure(font=(FONT, self.z(9)))
        if self.desk: self.grip.place(relx=1, rely=1, anchor="se")
        else: self.grip.place(x=0, y=0, anchor="nw")
        head = tk.Frame(self.body, bg=BG); head.pack(fill="x")
        self.lbl(head, "Dipstick", 10, bold=True).pack(side="left")
        if d: self.lbl(head, d.get("_plan", ""), 8, DIM).pack(side="right")
        if not d:
            self.lbl(self.body, a.err or "Loading…", 9, DIM, wraplength=self.W - self.z(28),
                     justify="left").pack(fill="x", pady=(self.z(8), 0))
            self.bind_all(self.body); return
        meter = d.get("meter") or {}
        rows = limit_rows(d)
        shown = rows if exp else [r for r in rows if r[4]] or rows[:1]
        for label, pct, sev, resets, active in shown:
            f = tk.Frame(self.body, bg=BG); f.pack(fill="x", pady=(self.z(10), 0))
            top = tk.Frame(f, bg=BG); top.pack(fill="x")
            self.lbl(top, label, 9, FG if active else DIM).pack(side="left")
            self.lbl(top, f"{pct:.0f}%", 10, FG, True, MONO).pack(side="right")
            self.bar(f, pct, sev_for(pct, sev, meter) if active else DIM).pack(fill="x", pady=(self.z(3), self.z(2)))
            if exp or label.startswith("Current"):
                self.lbl(f, reset_text(resets), 8, DIM).pack(fill="x")
        if not d.get("five_hour"):
            self.lbl(self.body, "No active 5-hour session", 8, DIM).pack(fill="x", pady=(self.z(6), 0))
        if exp:
            self.details(d)
        foot = tk.Frame(self.body, bg=BG); foot.pack(fill="x", pady=(self.z(10), 0))
        t = hm(a.last) if a.last else "--:--"
        self.lbl(foot, f"updated {t}" + ("  ·  " + a.err if a.err else ""), 7, DIM).pack(side="left")
        if self.desk:
            self.lbl(foot, "click to collapse" if exp else "click for details", 7, DIM).pack(side="right")
        self.bind_all(self.body)

    def section(self, title):
        tk.Frame(self.body, bg=TRACK, height=1).pack(fill="x", pady=(self.z(12), self.z(6)))
        self.lbl(self.body, title.upper(), 7, DIM, True).pack(fill="x")

    def details(self, d):
        bd = d.get("seven_day_breakdown")
        if bd and bd.get("rows"):
            self.section("This week by product")
            for r in bd["rows"]:
                f = tk.Frame(self.body, bg=BG); f.pack(fill="x", pady=1)
                self.lbl(f, r.get("display_name", r.get("key")), 9).pack(side="left")
                self.lbl(f, f"{r.get('percent_of_limit', 0)}% of limit", 9, DIM, font=MONO).pack(side="right")
            ws = parse_t(bd.get("window_started_at"))
            if ws:
                self.lbl(self.body, "window began " + ws.astimezone().strftime("%a %b %d ") + hm(ws.astimezone()),
                         8, DIM).pack(fill="x", pady=(self.z(2), 0))
        sp, ex = d.get("spend") or {}, d.get("extra_usage") or {}
        self.section("Extra usage")
        if sp.get("enabled") or ex.get("is_enabled"):
            used = sp.get("used") or {}
            amt = used.get("amount_minor", 0) / 10 ** used.get("exponent", 2)
            lim = sp.get("limit") or {}
            lim_s = f" of ${lim.get('amount_minor', 0) / 10 ** lim.get('exponent', 2):,.2f}" if lim else ""
            self.lbl(self.body, f"${amt:,.2f} spent{lim_s}", 9).pack(fill="x")
            if sp.get("percent") is not None:
                self.bar(self.body, sp["percent"], SEV.get(sp.get("severity"), SEV["normal"])).pack(fill="x", pady=3)
        else:
            self.lbl(self.body, "Off", 9, DIM).pack(fill="x")


class App:
    def __init__(self):
        import queue
        self.q = queue.Queue()
        self.st = load_state()
        self.st.setdefault("desktop", True)
        self.data, self.err, self.last, self.backoff = None, None, None, POLL_S
        try:
            c = json.load(open(CACHE))
            self.data, self.last = c["data"], datetime.fromtimestamp(c["t"])
        except Exception:
            pass
        try:
            import ctypes
            ctypes.windll.shcore.SetProcessDpiAwareness(2)
        except Exception:
            pass
        r = self.root = tk.Tk()
        r.withdraw()
        global BASE
        BASE = int(280 * r.winfo_fpixels("1i") / 96)
        self.menu = tk.Menu(r, tearoff=0, bg=PANEL, fg=FG, activebackground=SEV["normal"])
        self.menu.add_command(label="Refresh now", command=self.refresh)
        self.menu.add_command(label="Float on top", command=self.toggle_top)
        self.menu.add_command(label="Hide desktop widget", command=self.toggle_desktop)
        self.menu.add_separator()
        self.menu.add_command(label="Quit", command=self.quit)

        self.desk = Panel(self, tk.Toplevel(r), True)
        x = self.st.get("x")
        if x is None: x = r.winfo_screenwidth() - self.desk.W - 24
        self.desk.win.geometry(f"+{x}+{self.st.get('y', 40)}")
        self.desk.win.attributes("-topmost", self.st.get("topmost", False))
        if not self.st["desktop"]: self.desk.win.withdraw()

        self.pop = Panel(self, tk.Toplevel(r), False)
        self.pop.win.attributes("-topmost", True)
        self.pop.win.withdraw()
        self.pop.win.bind("<FocusOut>", lambda e: self.hide_pop())
        self.pop.win.bind("<Escape>", lambda e: self.hide_pop())
        self._pop_hidden_at = 0

        self.start_tray()
        self.render()
        age = time.time() - self.last.timestamp() if self.last else POLL_S
        r.after(int(max(0, POLL_S - age) * 1000) + 500, self.tick)
        r.after(100, self.pump)

    # ---------- tray (runs on its own thread; talks to Tk via queue) ----------
    def start_tray(self):
        import pystray
        M = pystray.MenuItem
        post = lambda f: (lambda icon, item: self.q.put(f))
        menu = pystray.Menu(
            M("Details", post(self.toggle_pop), default=True),
            M("Refresh now", post(self.refresh)),
            pystray.Menu.SEPARATOR,
            M("Show desktop widget", post(self.toggle_desktop), checked=lambda i: self.st["desktop"]),
            M("Desktop widget floats on top", post(self.toggle_top), checked=lambda i: self.st.get("topmost", False)),
            pystray.Menu.SEPARATOR,
            M("Quit", post(self.quit)),
        )
        pct, color, tip = headline(self.data)
        self.icon = pystray.Icon("dipstick", tray_image(pct, color), tip, menu)
        self.icon.run_detached()
        self.root.after(3000, promote_tray_icon)

    def pump(self):
        while not self.q.empty():
            self.q.get()()
        self.root.after(100, self.pump)

    def toggle_pop(self):
        w = self.pop.win
        if w.state() == "normal":
            self.hide_pop(); return
        if time.time() - self._pop_hidden_at < 0.4:  # click on tray just stole focus and closed it
            return
        self.pop.render()
        self.place_pop()
        w.deiconify(); w.lift(); w.focus_force()

    def place_pop(self):
        w = self.pop.win
        w.update_idletasks()
        L, T, R, B = work_area()
        w.geometry(f"+{R - w.winfo_reqwidth() - 12}+{max(T, B - w.winfo_reqheight() - 12)}")

    def hide_pop(self):
        if self.pop.win.state() == "normal":
            self.pop.win.withdraw()
            self._pop_hidden_at = time.time()

    def toggle_desktop(self):
        self.st["desktop"] = not self.st["desktop"]
        (self.desk.win.deiconify if self.st["desktop"] else self.desk.win.withdraw)()
        self.menu.entryconfig(2, label=("Hide" if self.st["desktop"] else "Show") + " desktop widget")
        save_state(self.st); self.icon.update_menu()

    def toggle_top(self):
        self.st["topmost"] = not self.st.get("topmost")
        self.desk.win.attributes("-topmost", self.st["topmost"])
        save_state(self.st); self.icon.update_menu()

    def quit(self):
        try: self.icon.stop()
        except Exception: pass
        self.root.destroy()

    # ---------- data ----------
    def refresh(self):
        def work():
            try:
                d, err = fetch(), None
            except urllib.error.HTTPError as e:
                d, err = None, "busy" if e.code == 429 else "Can't reach Claude. Trying again soon."
            except (FileNotFoundError, KeyError):
                d, err = None, "Sign in to Claude Code first."
            except RuntimeError as e:
                d, err = None, str(e)
            except Exception:
                d, err = None, "Can't reach Claude. Trying again soon."
            self.q.put(lambda: self.done(d, err))
        threading.Thread(target=work, daemon=True).start()

    def done(self, d, err):
        if d:
            self.data, self.last, self.backoff = d, datetime.now(), POLL_S
            try:
                json.dump({"t": time.time(), "data": d}, open(CACHE, "w"))
            except Exception:
                pass
        elif err == "busy":
            self.backoff = min(self.backoff * 2, 3600)
            err = f"Busy. Trying again in {self.backoff // 60} min."
        self.err = err
        self.render()

    def render(self):
        self.desk.render()
        if self.pop.win.state() == "normal":
            self.pop.render()
        pct, color, tip = headline(self.data)
        if self.err: tip = (tip + " · " + self.err)[:127]
        self.icon.icon, self.icon.title = tray_image(pct, color), tip

    def tick(self):
        self.refresh()
        self.root.after(1000, lambda: self.root.after(self.backoff * 1000, self.tick))


if __name__ == "__main__":
    App().root.mainloop()
