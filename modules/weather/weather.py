"""Click-through seasonal decorations for an X11 session."""

import ctypes as ffi
from datetime import datetime
from http.client import HTTPException
import json
import math
import os
from pathlib import Path
import random
import socket
import sys
from threading import Thread
import time
from urllib.request import urlopen


# Kaliningrad city centre. Open-Meteo reports the direction wind comes from.
FORECAST = (
    "https://api.open-meteo.com/v1/forecast?latitude=54.71&longitude=20.51"
    "&current=weather_code,wind_speed_10m,wind_direction_10m&wind_speed_unit=ms"
)
COUNTS = {"snow": 42, "rain": 50, "leaves": 16, "seeds": 20, "fireflies": 18}


def forecast():
    with urlopen(FORECAST, timeout=8) as response:
        current = json.load(response)["current"]
    code = current["weather_code"]
    speed = current["wind_speed_10m"]
    direction = current["wind_direction_10m"]
    if not (0 <= code <= 99 and 0 <= speed <= 150 and 0 <= direction <= 360):
        raise ValueError("Invalid weather code or wind reading")
    return code, speed, -speed * math.sin(math.radians(direction))


def automatic(now, code, speed):
    if (now.month, now.day) >= (12, 15) or (now.month, now.day) <= (1, 14):
        return "snow", True, 1
    if code in (71, 73, 75, 77, 85, 86):
        return "snow", False, 2 if code in (75, 86) and speed >= 5 else 1
    if 51 <= code <= 67 or code in (80, 81, 82, 95, 96, 99):
        return "rain", False, 1
    if now.month in (12, 1, 2):
        return "snow", False, 1
    if now.month <= 5:
        return "seeds", False, 1
    if now.month <= 8:
        evening = now.hour >= 19 or now.hour < 5
        return "fireflies" if evening else "off", False, 1
    return "leaves", False, 1


class Weather:
    mode = "auto"
    garland = None
    level = 3
    reading = (0, 0, 0)

    def refresh(self):
        try:
            self.reading = forecast()
        except (
            OSError, HTTPException, ValueError, TypeError, KeyError
        ) as error:
            print(f"Using seasonal weather: {error}", file=sys.stderr)
            self.reading = (0, 0, 0)

    def command(self, name):
        if name == "auto":
            self.mode, self.garland, self.level = "auto", None, 3
        elif name == "off":
            self.mode, self.garland = "off", False
        elif name == "garland":
            self.garland = not self.scene(datetime.now())[1]
        elif name in ("more", "less"):
            step = 1 if name == "more" else -1
            self.level = min(6, max(1, self.level + step))
        elif name in COUNTS:
            self.mode = name
        else:
            raise ValueError(f"Unknown weather command: {name}")

    def scene(self, now):
        code, speed, wind = self.reading
        effect, lights, density = automatic(now, code, speed)
        if self.mode != "auto":
            effect, density = self.mode, 1
        if self.garland is not None:
            lights = self.garland
        count = 0 if effect == "off" else COUNTS[effect] * self.level // 3
        return effect, lights, count * density, min(12, max(-12, wind))


# XSetWindowAttributes from Xlib.h. Override redirect bypasses XMonad.
class Attributes(ffi.Structure):
    _fields_ = [
        ("pixmap", ffi.c_ulong), ("background", ffi.c_ulong),
        ("border_pixmap", ffi.c_ulong), ("border", ffi.c_ulong),
        ("bit_gravity", ffi.c_int), ("gravity", ffi.c_int),
        ("backing_store", ffi.c_int), ("planes", ffi.c_ulong),
        ("pixel", ffi.c_ulong), ("save_under", ffi.c_int),
        ("events", ffi.c_long), ("propagate", ffi.c_long),
        ("override_redirect", ffi.c_int), ("colormap", ffi.c_ulong),
        ("cursor", ffi.c_ulong),
    ]


class Screen:
    def __init__(self):
        self.xlib = ffi.CDLL(os.environ["WEATHER_X11"])
        self.shape = ffi.CDLL(os.environ["WEATHER_SHAPE"])
        self.xlib.XOpenDisplay.restype = ffi.c_void_p
        self.display = ffi.c_void_p(self.xlib.XOpenDisplay(None))
        if not self.display:
            raise RuntimeError("Cannot open X11 display")
        self.root = self.xlib.XDefaultRootWindow(self.display)
        self.bar = int(os.environ["WEATHER_BAR"])

    def geometry(self):
        root = ffi.c_ulong()
        fields = [ffi.c_int() for field in range(6)]
        self.xlib.XGetGeometry(
            self.display, self.root, ffi.byref(root),
            *(ffi.byref(field) for field in fields),
        )
        return fields[2].value, fields[3].value

    def create(self, effect, outline, color):
        window = self.xlib.XCreateSimpleWindow(
            self.display, self.root, -20, -20, 20, 20, 0, 0, color
        )
        attributes = Attributes(override_redirect=1)
        self.xlib.XChangeWindowAttributes(
            self.display, window, 1 << 9, ffi.byref(attributes)
        )
        self.xlib.XStoreName(self.display, window, effect.encode())
        # ShapeBounding defines the sprite. An empty ShapeInput passes clicks.
        rectangle = ffi.c_short * 4
        rows = (rectangle * len(outline))(*outline)
        combine = self.shape.XShapeCombineRectangles
        combine(self.display, window, 0, 0, 0, rows, len(rows), 0, 0)
        combine(self.display, window, 2, 0, 0, None, 0, 0, 0)
        self.xlib.XMapWindow(self.display, window)
        return window


def sprite(effect):
    if effect == "snow":
        size, color = random.choice([
            (2, 0x99AFBE), (3, 0xB7CEDB), (4, 0xD0E3EC), (7, 0xE0EFF7),
        ])
        if size == 7:
            star = [(3, 0, 1, 7), (0, 3, 7, 1)]
            for offset in range(1, 6):
                star.append((offset, offset, 1, 1))
                star.append((offset, 6 - offset, 1, 1))
            return star, color, 49
        return [(0, 0, size, size)], color, size * 10
    if effect == "rain":
        return [(0, 0, 1, 12)], 0x80ABC5, 340
    if effect == "leaves":
        leaf = [(0, 7, 1, 2), (1, 4, 4, 4), (2, 2, 5, 5), (4, 1, 4, 4)]
        return leaf, random.choice([0xDC8136, 0xB85632, 0xDBA437]), 53
    if effect == "seeds":
        return [(0, 0, 7, 1), (2, 1, 3, 1), (3, 2, 1, 5)], 0xD9DFCB, 22
    if effect == "fireflies":
        return [(1, 0, 3, 5), (0, 1, 5, 3)], 0xFFDD65, 0
    if effect == "garland":
        bulb = [(3, 0, 2, 3), (1, 3, 6, 7), (0, 4, 8, 5), (2, 10, 4, 1)]
        return bulb, random.choice([0xEF6063, 0x49CBA4, 0xFFC754, 0x6AAEEA]), 0
    raise ValueError(f"Unknown effect: {effect}")


class Particle:
    def __init__(self, screen, effect, width, height, index):
        outline, color, speed = sprite(effect)
        self.window = screen.create(effect, outline, color)
        self.color = color
        self.effect = effect
        self.speed = speed * random.uniform(0.85, 1.15)
        self.last_tick = -1
        self.phase = random.random() * math.tau
        self.left = (
            index * 60 + 26 if effect == "garland" else random.randrange(width)
        )
        self.top = random.randrange(height)

    def draw(self, screen, width, height, elapsed, drift, refresh):
        display = screen.display
        xlib = screen.xlib
        pulse = math.sin(elapsed * 1.4 + self.phase)
        if self.effect == "garland":
            column = self.left
            row = screen.bar + 3 * (1 + math.sin(column / 70))
        elif self.effect == "fireflies":
            column = self.left + 48 * math.sin(elapsed * 0.5 + self.phase)
            row = self.top + 35 * math.cos(elapsed * 0.7 + self.phase)
        else:
            sway = 0 if self.effect == "rain" else 25
            swing = math.sin(elapsed * 0.65 + self.phase)
            column = self.left + drift + sway * swing
            row = self.top + self.speed * elapsed
        if refresh:
            # New application windows can cover override-redirect windows.
            xlib.XRaiseWindow(display, self.window)
        if self.effect == "garland" and not refresh:
            if int(elapsed * 6) == self.last_tick:
                return
        if self.effect in ("garland", "fireflies"):
            self.last_tick = int(elapsed * 6)
            amplitude = 0.2 if self.effect == "garland" else 0.4
            brightness = 1 - amplitude * (1 - pulse)
            color = sum(
                int(((self.color >> shift) & 255) * brightness) << shift
                for shift in (0, 8, 16)
            )
            xlib.XSetWindowBackground(display, self.window, color)
            xlib.XClearWindow(display, self.window)
        xlib.XMoveWindow(
            display, self.window,
            round((column + 20) % (width + 20)) - 20,
            round((row + 20) % (height + 20)) - 20,
        )


def run(control):
    screen = Screen()
    weather = Weather()
    particles = []
    scene = None
    started = previous = time.monotonic()
    drift = next_check = next_forecast = 0
    power = Path(os.environ["WEATHER_AC"])
    while True:
        now = time.monotonic()
        refresh = now >= next_check
        if refresh:
            next_check = now + 1
            if time.time() >= next_forecast and weather.mode == "auto":
                next_forecast = time.time() + 1800
                Thread(target=weather.refresh, daemon=True).start()
            width, height = screen.geometry()
            on_battery = power.exists() and power.read_text().strip() == "0"
            effect, lights, count, wind = weather.scene(datetime.now())
            layout = effect, lights, count, width, height
            if layout != scene:
                for particle in particles:
                    screen.xlib.XDestroyWindow(screen.display, particle.window)
                effects = []
                if lights:
                    effects.extend(["garland"] * (width // 60))
                effects.extend([effect] * count)
                particles = [
                    Particle(screen, kind, width, height, index)
                    for index, kind in enumerate(effects)
                ]
                scene = layout
            screen.xlib.XSync(screen.display, True)
        elapsed = now - started
        breeze = 5 + 9 * wind + 8 * math.cos(elapsed * 0.19)
        drift += (now - previous) * breeze
        previous = now
        for particle in particles:
            particle.draw(screen, width, height, elapsed, drift, refresh)
        screen.xlib.XFlush(screen.display)
        fps = 12 if on_battery or not count else 25
        control.settimeout(1 / fps if particles else 1)
        try:
            command = control.recv(64).decode()
        except TimeoutError:
            continue
        weather.command(command)
        next_check = 0


if __name__ == "__main__":
    command, = sys.argv[1:]
    address = Path(os.environ["XDG_RUNTIME_DIR"]) / "desktop-weather.sock"
    with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as control:
        if command == "run":
            address.unlink(missing_ok=True)
            control.bind(str(address))
            run(control)
        elif command in (*COUNTS, "more", "less", "garland", "auto", "off"):
            control.sendto(command.encode(), str(address))
        else:
            raise SystemExit(f"Unknown weather command: {command}")
