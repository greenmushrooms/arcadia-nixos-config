"""Couchboard screensaver: shows the board rendered by the couchboard service.

The service on prometheus renders the chosen layout (picked at
http://192.168.1.42:8790/) to a 1920x1080 PNG once a minute, with a slow pixel
orbit built in. This shows that image full screen and swaps in each new one.

Stale guard: every image carries X-Rendered-At. If the service is unreachable or
the newest image is older than STALE_AFTER, the board is hidden and a plain dim
clock drawn by Kodi takes over (moving each minute), so the TV never shows a
frozen time. The board comes back as soon as fresh renders do.
"""
import json
import os
import random
import sys
import time
import urllib.request
from datetime import datetime

import xbmc
import xbmcaddon
import xbmcgui
import xbmcvfs

URL = "http://192.168.1.42:8790/tv.png"
STALE_AFTER = 180  # seconds

ADDON = xbmcaddon.Addon()
BLACK = os.path.join(ADDON.getAddonInfo("path"), "resources", "black.png")
CACHE = xbmcvfs.translatePath(ADDON.getAddonInfo("profile"))


def fetch(slot):
    """Download the current render into one of two files.

    Returns its path, or None when the service is down or the render is stale.
    """
    path = os.path.join(CACHE, f"board-{slot}.png")
    try:
        with urllib.request.urlopen(URL, timeout=8) as r:
            rendered = float(r.headers.get("X-Rendered-At") or 0)
            body = r.read()
    except Exception as e:
        xbmc.log(f"couchboard: fetch failed: {e!r}", xbmc.LOGWARNING)
        return None
    if time.time() - rendered > STALE_AFTER:
        xbmc.log(f"couchboard: render is {int(time.time() - rendered)} s old", xbmc.LOGWARNING)
        return None
    with open(path, "wb") as f:
        f.write(body)
    return path


class Monitor(xbmc.Monitor):
    def __init__(self):
        super().__init__()
        self.done = False

    def onScreensaverDeactivated(self):
        self.done = True


class Fallback:
    """Dim clock + date, moved to a random spot each minute."""

    def __init__(self, win, w, h):
        self.w, self.h = w, h
        self.time = xbmcgui.ControlLabel(0, 0, 600, 160, "", "font_weather_currenttemp", "FF4A515E")
        self.date = xbmcgui.ControlLabel(0, 0, 600, 50, "", "font_title", "FF3A404A")
        win.addControl(self.time)
        win.addControl(self.date)
        self.show(False)

    def show(self, visible):
        self.time.setVisible(visible)
        self.date.setVisible(visible)

    def tick(self):
        now = datetime.now()
        x = random.randint(40, max(40, self.w - 640))
        y = random.randint(40, max(40, self.h - 260))
        self.time.setPosition(x, y)
        self.date.setPosition(x + 6, y + 150)
        self.time.setLabel(now.strftime("%H:%M"))
        self.date.setLabel(now.strftime("%a %b %d"))


ACTION_LEFT, ACTION_RIGHT, ACTION_UP, ACTION_DOWN = 1, 2, 3, 4
CLOSE_ACTIONS = {9, 10, 13, 92, 122}  # parent dir, previous menu, stop, back, ...


def post_json(path, body):
    req = urllib.request.Request(URL.rsplit("/", 1)[0] + path, data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=5) as r:
        return json.load(r)


def get_config():
    with urllib.request.urlopen(URL.rsplit("/", 1)[0] + "/config.json", timeout=5) as r:
        return json.load(r)


class Board(xbmcgui.WindowDialog):
    """The board as a normal window (Back on Home): Left/Right switch the layout,
    Back closes it. Unlike the screensaver, keys don't just wake it."""

    def __init__(self):
        super().__init__()
        w, h = self.getWidth(), self.getHeight()
        self.addControl(xbmcgui.ControlImage(0, 0, w, h, BLACK))
        self.board = xbmcgui.ControlImage(0, 0, w, h, "", aspectRatio=2)
        self.addControl(self.board)
        self.fallback = Fallback(self, w, h)
        self.label = xbmcgui.ControlLabel(w - 520, h - 80, 480, 50, "", "font_title", "AAFFFFFF", alignment=1)
        self.addControl(self.label)
        self.slot, self.shown_at, self.label_until = 0, 0.0, 0.0
        self.closed = False

    def refresh(self):
        self.slot ^= 1
        path = fetch(self.slot)
        if path:
            self.board.setImage(path, False)
            self.board.setVisible(True)
            self.fallback.show(False)
            self.shown_at = time.time()
        else:
            self.board.setVisible(False)
            self.fallback.tick()
            self.fallback.show(True)

    def step(self, delta):
        try:
            cfg = get_config()
            layouts = cfg["layouts"]
            new = layouts[(layouts.index(cfg["layout"]) + delta) % len(layouts)]
            self.label.setLabel(new.replace("-", " ").title())
            self.label_until = time.time() + 4
            post_json("/select", {"layout": new})
        except Exception as e:
            xbmc.log(f"couchboard: layout switch failed: {e!r}", xbmc.LOGWARNING)
            return
        # The service re-renders on /select; pick the new image up as soon as it lands.
        before = rendered_now()
        for _ in range(20):
            xbmc.sleep(250)
            if rendered_now() > before:
                break
        self.refresh()

    def onAction(self, action):
        a = action.getId()
        if a in CLOSE_ACTIONS:
            self.closed = True
            self.close()
        elif a in (ACTION_RIGHT, ACTION_DOWN):
            self.step(1)
        elif a in (ACTION_LEFT, ACTION_UP):
            self.step(-1)


ACTION_SELECT, ACTION_INFO, ACTION_CONTEXT_MENU = 7, 11, 117
REMOTE_KEYS = {ACTION_LEFT: "Left", ACTION_RIGHT: "Right", ACTION_UP: "Up", ACTION_DOWN: "Down",
               ACTION_SELECT: "Enter", ACTION_INFO: "Toggle", ACTION_CONTEXT_MENU: "Toggle"}


class Calendar(Board):
    """Home menu > Calendar: the Nest Hub's calendar page, driven by the remote.

    couchboard keeps that page open in a headless browser (POST /remote); each button is
    sent there and the reply comes once remote.png has been re-shot, so this window only
    forwards keys and shows the picture. Arrows move between days (and events in Week),
    OK opens a day or an event, Menu/Info switch Week/Month, Back closes a card and then
    the calendar. The TV screensaver's own layout is never touched."""

    def __init__(self):
        super().__init__()
        for f in os.listdir(CACHE):   # leftovers from an earlier visit
            if f.startswith("calendar-"):
                os.remove(os.path.join(CACHE, f))
        self.send({"open": True, "view": "month"})

    def send(self, body):
        try:
            state = post_json("/remote", body)
        except Exception as e:
            xbmc.log(f"couchboard: calendar {body} failed: {e!r}", xbmc.LOGWARNING)
            return {}
        # A new file name every time: Kodi caches textures by path, so re-using two names
        # (as the once-a-minute board does) showed a press or two late.
        self.slot += 1
        path = os.path.join(CACHE, f"calendar-{self.slot}.png")
        try:
            with urllib.request.urlopen(URL.rsplit("/", 1)[0] + "/remote.png", timeout=8) as r, open(path, "wb") as f:
                f.write(r.read())
            self.board.setImage(path, False)
            old = os.path.join(CACHE, f"calendar-{self.slot - 3}.png")
            if os.path.exists(old):
                os.remove(old)
            self.board.setVisible(True)
            self.fallback.show(False)
        except Exception as e:
            xbmc.log(f"couchboard: calendar image failed: {e!r}", xbmc.LOGWARNING)
        return state

    def refresh(self):   # once a minute from board_main: keep the clock and events current
        self.send({"key": "Noop"})

    def onAction(self, action):
        a = action.getId()
        if a in CLOSE_ACTIONS:
            state = self.send({"key": "Back"})
            if not state or state.get("exit"):   # nothing left to close, or the service is down
                self.closed = True
                self.close()
        elif a in REMOTE_KEYS:
            self.send({"key": REMOTE_KEYS[a]})

    def put_back(self):
        pass   # nothing to restore: the calendar has its own page


def rendered_now():
    try:
        with urllib.request.urlopen(URL, timeout=5) as r:
            return float(r.headers.get("X-Rendered-At") or 0)
    except Exception:
        return 0.0


def board_main(calendar=False):
    """Back on Home: go to what's playing, as before, otherwise open the board.
    calendar=True (Home menu > Calendar): open the pageable Month view instead."""
    if xbmc.Player().isPlaying() and not calendar:
        xbmc.executebuiltin("Action(FullScreen)")
        return
    os.makedirs(CACHE, exist_ok=True)
    monitor = xbmc.Monitor()
    xbmc.executebuiltin("InhibitScreensaver(true)")
    was_playing = xbmc.Player().isPlaying()   # Calendar can open over a paused show
    win = Calendar() if calendar else Board()
    try:
        if not calendar:
            win.refresh()
        win.show()
        minute = int(time.time() // 60)
        while not win.closed and not monitor.waitForAbort(0.5):
            if time.time() > win.label_until:
                win.label.setLabel("")
            if time.time() % 60 >= 3 and int(time.time() // 60) != minute:
                minute = int(time.time() // 60)
                win.refresh()
            if xbmc.Player().isPlaying() and not was_playing:   # something started (doorbell aside): get out of the way
                break
    finally:
        win.close()
        del win
        xbmc.executebuiltin("InhibitScreensaver(false)")


def main():
    os.makedirs(CACHE, exist_ok=True)
    monitor = Monitor()
    win = xbmcgui.WindowDialog()
    w, h = win.getWidth(), win.getHeight()
    win.addControl(xbmcgui.ControlImage(0, 0, w, h, BLACK))
    board = xbmcgui.ControlImage(0, 0, w, h, "", aspectRatio=2)  # 2 = keep aspect, fit
    win.addControl(board)
    fallback = Fallback(win, w, h)

    slot = 0

    def refresh():
        nonlocal slot
        slot ^= 1  # alternate files so Kodi never reads a half-written image
        path = fetch(slot)
        if path:
            board.setImage(path, False)
            board.setVisible(True)
            fallback.show(False)
        else:
            board.setVisible(False)
            fallback.tick()
            fallback.show(True)

    refresh()
    win.show()

    # Check once a second so a button press closes it right away; refresh a few
    # seconds after each minute turns (the service renders ~0.5 s past the minute).
    minute = int(time.time() // 60)
    while not monitor.done and not monitor.waitForAbort(1):
        if time.time() % 60 >= 3 and int(time.time() // 60) != minute:
            minute = int(time.time() // 60)
            refresh()

    win.close()
    del win


if __name__ == "__main__":
    if "calendar" in sys.argv[1:]:
        board_main(calendar=True)
    elif "board" in sys.argv[1:]:
        board_main()
    else:
        main()
