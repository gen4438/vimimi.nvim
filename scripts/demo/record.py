#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.9"
# dependencies = ["pillow"]
# ///
"""Record the README demo: uv run scripts/demo/record.py [-o OUTPUT.gif]

Runs Neovim in an isolated tmux server, sends the keys in scenario(), and draws
each captured screen into a GIF with a caption, the pressed keys and the spoken words.
The speech is scripted: no microphone or recognizer is used, but the plugin handles
the text exactly as if whisper-stream had printed it.
Needs uv, tmux 3.6+, a Neovim that bundles the catppuccin colorscheme, and a
monospace TTF font (Hack Nerd Font Mono by default, see --font / --font-bold).
"""
import argparse
import os
import re
import shlex
import subprocess
import tempfile
import time
import unicodedata
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
COLS, ROWS = 64, 10
WORD_MS = 260  # how fast the speaker talks

NOTES = """# Standup

Yesterday:
"""
EXPECTED = """# Standup notes

Yesterday: I fixed the cache bug in the parser. It was slow on large files, so I added a test for that too.
Today: I will write the release notes.
"""


def scenario(r):
    """The demo itself. Numbers are how long each screen stays, in ms."""
    r.step("Dictate at the end of the line")
    r.press("G", 1000, show=False)
    r.type(",vv", 160)
    r.hold(900)
    r.ready()
    r.hold(700)
    # {said|heard}: the recognizer gets this word wrong
    r.talk("I fixed the {cache|cash} bug in the parser.")
    r.talk("It was slow on large files, so I added a test for that too.")
    r.hold(WORD_MS * 11)

    r.step("Fix a mistake while you keep talking")
    r.type("/cash", 170)
    r.press("Enter", 350)
    r.type("cw", 220)
    r.type("cache", 150)
    r.press("Escape", 500)

    r.step("Edit anywhere, the words stay in place")
    r.type("gg", 200)
    r.type("A", 250)
    r.type(" notes", 130)
    r.press("Escape", 300)
    r.finish_talking()
    r.hold(900)

    r.step("Move the dictation to a new line")
    r.press("G", 350)
    r.type(",vo", 180)
    r.hold(500)
    r.talk("Today: I will write the release notes.")
    r.finish_talking()
    r.hold(500)

    r.step("Stop")
    r.type(",vv", 180)
    r.hold(2800)
    r.press(":", 0, show=False)
    r.type("w", 0)
    r.press("Enter", 0)


class Recorder:
    SPECIAL = {"Enter": " <CR>", "Escape": " <Esc>"}

    def __init__(self, workdir):
        self.socket = f"vimimi-demo-{os.getpid()}"
        self.frames = []
        self.caption, self.keys = "", ""
        self.words, self.said, self.heard, self.clock = [], [], [], 0
        (workdir / "standup.md").write_text(NOTES)
        self.speech = workdir / "speech"
        self.speech.touch()
        env = [f"XDG_{n}_HOME={workdir}/xdg" for n in ("CONFIG", "DATA", "STATE", "CACHE")]
        env += [f"VIMIMI_ROOT={ROOT}", f"VIMIMI_SPEECH={self.speech}", "COLORTERM=truecolor"]
        command = shlex.join(["env", *env, "nvim", "-u", str(HERE / "init.lua"), "standup.md"])
        self.tmux("new-session", "-d", "-x", str(COLS), "-y", str(ROWS), "-c", str(workdir), command)
        self.tmux("set", "-g", "status", "off")
        self.tmux("set", "-sg", "escape-time", "0")
        self.tmux("resize-window", "-x", str(COLS), "-y", str(ROWS))
        time.sleep(1.5)

    # The speaker and the recognizer

    def recognize(self, output):
        with self.speech.open("a") as f:
            f.write(output)
        time.sleep(0.25)

    def ready(self):
        self.recognize("[Start speaking]\n")

    def talk(self, sentence):
        """Queue a sentence. Its words come out while the following keys are pressed."""
        words = re.findall(r"\{([^|]*)\|([^}]*)\}|(\S+)", sentence)
        self.words += [(said or both, heard or both) for said, heard, both in words]
        self.words.append(None)  # end of the sentence

    def next_word(self):
        word = self.words.pop(0)
        if not self.heard:
            self.said = []
        if word:
            self.said.append(word[0])
            self.heard.append(word[1])
        self.recognize("\033[2K\r " + " ".join(self.heard) + ("" if word else "\n"))
        if not word:
            self.heard = []

    def finish_talking(self):
        while self.words:
            self.hold(WORD_MS)
        self.said = []

    def tmux(self, *args, check=True):
        command = ["tmux", "-L", self.socket, "-f", "/dev/null", *args]
        return subprocess.run(command, stdout=subprocess.PIPE, text=True, check=check, timeout=10).stdout

    def close(self):
        self.tmux("kill-server", check=False)

    def step(self, caption):
        self.caption, self.keys = caption, ""

    def hold(self, ms):
        """Show the screen for `ms` while the speaker keeps talking."""
        while self.words and self.clock + ms >= WORD_MS:
            self.capture(WORD_MS - self.clock)
            ms -= WORD_MS - self.clock
            self.clock = 0
            self.next_word()
        self.capture(ms)
        self.clock = self.clock + ms if self.words else 0

    def capture(self, ms):
        screen = self.tmux("capture-pane", "-e", "-p", "-N")
        fmt = "#{cursor_x} #{cursor_y} #{cursor_flag} #{cursor_shape}"
        x, y, visible, shape = self.tmux("display-message", "-p", fmt).split()
        cursor = (int(x), int(y), shape) if visible == "1" else None
        if ms > 0:
            self.frames.append((ms, screen, cursor, self.caption, self.keys.strip(), " ".join(self.said)))

    def press(self, key, ms, label=None, show=True):
        if key in self.SPECIAL:
            self.tmux("send-keys", key)
        else:
            self.tmux("send-keys", "-l", key)
        if show:
            self.keys += label or self.SPECIAL.get(key, key)
        time.sleep(0.16)
        self.hold(ms)

    def type(self, text, ms):
        """Press each key of `text`, shown as one word in the key display."""
        for i, char in enumerate(text):
            self.press(char, ms, label=" " + char.strip() if i == 0 else char)


# Drawing ---------------------------------------------------------------------

BG, FG, CURSOR = (30, 30, 46), (205, 214, 244), (245, 224, 220)
BAR_BG, CAPTION_FG, KEY_BG, KEY_FG = (17, 17, 27), (166, 173, 200), (69, 71, 90), (249, 226, 175)
ANSI = [(69, 71, 90), (243, 139, 168), (166, 227, 161), (249, 226, 175),
        (137, 180, 250), (245, 194, 231), (148, 226, 213), (186, 194, 222)]
VOICE_BG, VOICE_FG = (250, 179, 135), (30, 30, 46)
CELL_H, PAD, BAR_H, VOICE_H = 34, 20, 64, 56
# Box drawing characters as lines to the (left, right, up, down)
BOX = {"─": "lr", "│": "ud", "┌": "rd", "╭": "rd", "┐": "ld", "╮": "ld", "└": "ru", "╰": "ru",
       "┘": "lu", "╯": "lu", "├": "rud", "┤": "lud", "┬": "lrd", "┴": "lru", "┼": "lrud"}
PLAIN = {"fg": None, "bg": None, "bold": False, "reverse": False, "underline": False}


def color256(n):
    if n < 16:
        return ANSI[n % 8]
    if n < 232:
        n -= 16
        return tuple(0 if v == 0 else 55 + 40 * v for v in (n // 36, n // 6 % 6, n % 6))
    return (8 + 10 * (n - 232),) * 3


def apply_sgr(style, params):
    codes, i = (params or "0").split(";"), 0
    while i < len(codes):
        sub = codes[i].split(":")
        c = int(sub[0] or 0)
        if c == 0:
            style = dict(PLAIN)
        elif c in (1, 22):
            style["bold"] = c == 1
        elif c in (4, 24):
            style["underline"] = c == 4 and sub[1:] != ["0"]
        elif c in (7, 27):
            style["reverse"] = c == 7
        elif c in (38, 48, 58):
            if codes[i + 1] == "2":
                color = tuple(map(int, codes[i + 2:i + 5]))
                i += 4
            else:
                color = color256(int(codes[i + 2]))
                i += 2
            if c != 58:  # underline color is ignored
                style["fg" if c == 38 else "bg"] = color
        elif c == 39:
            style["fg"] = None
        elif c == 49:
            style["bg"] = None
        elif 30 <= c <= 37 or 90 <= c <= 97:
            style["fg"] = ANSI[c % 10]
        elif 40 <= c <= 47:
            style["bg"] = ANSI[c % 10]
        i += 1
    return style


def parse(screen):
    """Turn `tmux capture-pane -e` output into rows of (character, style)."""
    style, rows = dict(PLAIN), []
    for line in screen.split("\n")[:ROWS]:
        row = []
        for m in re.finditer(r"\x1b\[([\d;:]*)m|\x1b\][^\x1b]*\x1b\\|\x1b[()]?.|(.)", line):
            if m.group(2) is not None:
                row.append((m.group(2), dict(style)))
                if unicodedata.east_asian_width(m.group(2)) in "WF":
                    row.append(("", dict(style)))
            elif m.group(1) is not None:
                style = apply_sgr(style, m.group(1))
        rows.append(row)
    return rows


class Renderer:
    def __init__(self, font, bold, size=26):
        self.regular = ImageFont.truetype(font, size)
        self.bold = ImageFont.truetype(bold, size)
        self.small = ImageFont.truetype(font, 22)
        self.small_bold = ImageFont.truetype(bold, 20)
        self.cell_w = round(self.regular.getlength("M"))
        self.text_dy = (CELL_H - sum(self.regular.getmetrics())) // 2

    def draw(self, frame):
        _, screen, cursor, caption, keys, said = frame
        size = (COLS * self.cell_w + 2 * PAD, ROWS * CELL_H + 2 * PAD + VOICE_H + BAR_H)
        image = Image.new("RGB", size, BG)
        d = ImageDraw.Draw(image)
        for y, row in enumerate(parse(screen)):
            for x, (char, style) in enumerate(row[:COLS]):
                shape = cursor[2] if cursor and cursor[:2] == (x, y) else None
                self.draw_cell(d, PAD + x * self.cell_w, PAD + y * CELL_H, char, style, shape)
        self.draw_voice(d, size, said)
        self.draw_bar(d, size, caption, keys)
        return image

    def draw_cell(self, d, x, y, char, style, cursor):
        fg, bg = style["fg"] or FG, style["bg"] or BG
        if style["reverse"]:
            fg, bg = bg, fg
        if cursor and cursor != "bar":
            fg, bg = BG, CURSOR
        right, bottom = x + self.cell_w - 1, y + CELL_H - 1
        mx, my = x + self.cell_w // 2, y + CELL_H // 2
        d.rectangle((x, y, right, bottom), fill=bg)
        if char in BOX:
            ends = {"l": (x, my), "r": (right, my), "u": (mx, y), "d": (mx, bottom)}
            for side in BOX[char]:
                # Pillow wants the smaller coordinate first for a consistent 2px line
                d.line(sorted([(mx, my), ends[side]]), fill=fg, width=2)
        elif char.strip():
            d.text((x, y + self.text_dy), char, font=self.bold if style["bold"] else self.regular, fill=fg)
        if style["underline"]:
            d.line((x, bottom - 2, right, bottom - 2), fill=fg)
        if cursor == "bar":
            d.rectangle((x, y + 2, x + 2, bottom - 2), fill=CURSOR)

    def draw_voice(self, d, size, said):
        """What the speaker is saying, as a speech label with the latest words."""
        top = size[1] - BAR_H - VOICE_H
        middle, left = top + VOICE_H // 2, PAD + 92
        d.rectangle((0, top, size[0], top + VOICE_H), fill=BAR_BG)
        d.rounded_rectangle((PAD, top + 10, PAD + 76, top + VOICE_H - 10), 8, fill=VOICE_BG if said else KEY_BG)
        d.text((PAD + 38, middle), "VOICE", font=self.small_bold, fill=VOICE_FG if said else CAPTION_FG, anchor="mm")
        while self.small.getlength(said) > size[0] - PAD - left:
            said = "…" + said.lstrip("…").split(" ", 1)[1]
        d.text((left, middle), said, font=self.small, fill=FG, anchor="lm")

    def draw_bar(self, d, size, caption, keys):
        top, right = size[1] - BAR_H, size[0] - PAD
        middle = top + BAR_H // 2
        d.rectangle((0, top, *size), fill=BAR_BG)
        d.text((PAD, middle), caption, font=self.small, fill=CAPTION_FG, anchor="lm")
        if keys:
            left = right - self.small.getlength(keys) - 24
            d.rounded_rectangle((left, top + 12, right, size[1] - 12), 8, fill=KEY_BG)
            d.text((right - 12, middle), keys, font=self.small, fill=KEY_FG, anchor="rm")


def shared_palette(images):
    """The 256 colors covering the largest area in any single frame.

    Ranking by the best frame, not the total, keeps colors that appear only briefly.
    """
    area = {}
    for image in images:
        for count, color in image.getcolors(image.width * image.height):
            area[color] = max(count, area.get(color, 0))
    colors = sorted(area, key=lambda c: (-area[c], c))[:256]
    palette = Image.new("P", (1, 1))
    palette.putpalette([v for color in colors for v in color])
    return palette


def save_gif(images, durations, output):
    palette = shared_palette(images)
    frames = [i.quantize(palette=palette, dither=Image.Dither.NONE) for i in images]
    output.parent.mkdir(parents=True, exist_ok=True)
    frames[0].save(output, save_all=True, append_images=frames[1:], duration=durations,
                   loop=0, optimize=False, disposal=1)


def main():
    fonts = Path.home() / "Library/Fonts"
    p = argparse.ArgumentParser(description="Record the README demo GIF")
    p.add_argument("-o", "--output", type=Path, default=ROOT / "assets/demo.gif")
    p.add_argument("--font", default=str(fonts / "HackNerdFontMono-Regular.ttf"))
    p.add_argument("--font-bold", default=str(fonts / "HackNerdFontMono-Bold.ttf"))
    args = p.parse_args()
    renderer = Renderer(args.font, args.font_bold)  # fail on a missing font before recording

    with tempfile.TemporaryDirectory(prefix="vimimi-demo-") as tmp:
        recorder = Recorder(Path(tmp))
        try:
            scenario(recorder)
            saved = (Path(tmp) / "standup.md").read_text()
        finally:
            recorder.close()
    if saved != EXPECTED:
        raise SystemExit(f"The demo did not end with the expected text:\n{saved}")

    durations = [f[0] for f in recorder.frames]
    save_gif([renderer.draw(f) for f in recorder.frames], durations, args.output)
    print(f"{args.output}: {sum(durations) / 1000:.1f}s, {args.output.stat().st_size // 1024} KB")


if __name__ == "__main__":
    main()
