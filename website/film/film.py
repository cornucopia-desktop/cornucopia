#!/usr/bin/env python3
"""Films website/shots: cornucopia, as installed, played on a headless stage. Needs bwrap, wf-recorder, grim, socat,
foot, Firefox and an ffmpeg with libwebp.
Usage: film.py [--out FOLDER] [SHOT ...]   every shot when none is named"""
import argparse, concurrent.futures, functools, os, shutil, subprocess, sys, tempfile, time

import stage
from stage import HEIGHT, HOME, MONITOR, WIDTH, repo

FRAMES = 20  # a second
QUALITY = 90
AT_ONCE = 4  # stages; more drop frames
PICTURES = HOME + "/Pictures"
LISTING, FIRST_ROW, ROW = 520, 134, 24  # pearuser's, in pixels
LEFT_TRAY, RIGHT_TRAY = 68, 1210


def ffmpeg(*arguments):
    subprocess.run(["ffmpeg", "-v", "error", "-y", *map(str, arguments)], check=True)


def fill_home(home):
    os.makedirs(home + "/Pictures")
    slices = repo + "/oranger/assets/orange-slices-by-anastasiya-trefelova.png"
    shutil.copy(repo + "/assets/goat-github-pfp.png", home + "/Pictures/goat.png")
    for name, x, y in (("orange-flesh", 2300, 200), ("orange-peel", 200, 1100), ("orange-pith", 1100, 700)):
        ffmpeg("-i", slices, "-vf", f"crop=1280:800:{x}:{y}", f"{home}/Pictures/{name}.png")
    ffmpeg("-i", slices, "-vf", "scale=1920:-1", home + "/Pictures/orange-slices.png")
    shutil.copy(repo + "/README.md", home + "/Pictures/about.md")
    shutil.copy(shutil.which("socat"), os.path.dirname(home) + "/bin")
    website = home + "/Projects/website"
    shutil.copytree(repo + "/website", website, ignore=shutil.ignore_patterns("film"))
    profile = home + "/.mozilla/firefox"
    stage.write(profile + "/profiles.ini", "[Profile0]\nName=default\nIsRelative=1\nPath=stage\nDefault=1\n")
    preferences = {"browser.startup.homepage": f'"file://{HOME}/Projects/website/index.html"', "browser.aboutwelcome.enabled": "false",
                   "browser.shell.checkDefaultBrowser": "false", "datareporting.policy.dataSubmissionEnabled": "false",
                   "termsofuse.bypassNotification": "true", "browser.startup.homepage_override.mstone": '"ignore"',
                   "browser.tabs.inTitlebar": "0", "browser.toolbars.bookmarks.visibility": '"never"'}
    stage.write(profile + "/stage/user.js", "".join(f'user_pref("{key}", {value});\n' for key, value in preferences.items()))


def row(number):
    """The middle of pearuser's listing row, the first 0."""
    return LISTING, FIRST_ROW + ROW * number


def three_tabs(on, opened=PICTURES):
    on.run("foot", 1)
    on.write_text("ls Pictures\n", 5)
    on.run("/usr/lib/firefox/firefox", 5)
    on.run(f"sc2 pearuser {opened}", 2)


def desktop(on, film):
    with film():
        on.keys("Super_L+Return")
        on.read(1)
        on.write_text("ls Pictures\n")
        on.read(0.7)
        for query, seconds in (("fire", 4), ("pear", 1.8)):
            on.keys("Super_L+d")
            on.read(0.9)
            on.write_text(query, 90)
            on.read(0.5)
            on.keys("Return")
            on.read(seconds)
        on.click(300, 36)
        on.read(0.8)
        on.click(640, 36)
        on.read(0.8)


def oranger(on, film):
    on.run(f"sc2 pearuser {PICTURES}")
    on.move(640, 500)
    with film():
        for number, end in ((1, (LEFT_TRAY, 250)), (2, (RIGHT_TRAY, 200)), (3, (LEFT_TRAY, 480)), (4, (RIGHT_TRAY, 430))):
            on.drag(row(number), end)
            on.read(0.4)
        on.drag((LEFT_TRAY, 250), (LEFT_TRAY + 10, 640), 0.9)
        on.read(0.6)


def login(on, film):
    with film():
        on.read(1)
        on.keys("Super_L+Return")
        on.read(1)
        on.write_text("echo hello cornucopia\n")
        on.read(1)


def tabs(on, film):
    three_tabs(on)
    on.move(640, 400)
    with film():
        for x in (300, 640, 980):
            on.click(x, 36)
            on.read(0.8)
        for chord in ("Super_L+h", "Super_L+h", "Super_L+Shift_L+l", "Super_L+Shift_L+l"):
            on.keys(chord)
            on.read(0.8)


def figer_apps(on, film):
    on.run("foot", 1)
    with film():
        on.keys("Super_L+d")
        on.read(1)
        for _ in range(4):
            on.keys("Down")
            on.read(0.2)
        on.write_text("pe", 200)
        on.read(0.6)
        on.write_text("ar", 150)
        on.read(0.6)
        on.keys("Return")
        on.read(1.6)


def figer_nm(on, film):
    on.run("foot", 1)
    with film():
        on.keys("Super_L+d")
        on.read(0.9)
        on.write_text(":nm", 180)
        on.read(0.5)
        on.keys("Return")
        on.read(1.2)
        for _ in range(5):
            on.keys("Down")
            on.read(0.35)
        on.read(0.5)


def figer_cal(on, film):
    on.run("foot", 1)
    with film():
        on.click(635, 12)
        on.read(1.4)
        for key in ["Right"] * 3 + ["Left"] * 3:
            on.keys(key)
            on.read(0.45)
        on.read(0.5)


def pearuser_preview(on, film):
    on.run(f"sc2 pearuser {PICTURES}")
    with film():
        on.keys("Alt_L+v")
        on.read(1)
        for _ in range(5):
            on.keys("Down")
            on.read(0.8)


def pearuser(on, film):
    on.run(f"sc2 pearuser {PICTURES}")
    with film():
        on.double_click(*row(5))
        on.read(1.4)
        on.keys("Alt_L+f")
        on.read(0.7)
        on.double_click(*row(1))
        on.read(1.4)


def nord(on, film):
    three_tabs(on, HOME + "/.config/cornucopia/global.conf")
    config = on.home + "/.config/cornucopia/global.conf"
    line = next(number for number, text in enumerate(open(config), 1) if text.lstrip().startswith(":theme "))
    for _ in range(line - 1):
        on.keys("Down")
    on.keys("End")
    with film():
        on.read(0.5)
        for _ in range(len('gruvbox-dark.yaml"')):
            on.keys("BackSpace")
        on.write_text('nord.yaml"', 90)
        on.read(0.5)
        on.keys("Control_L+s")
        on.read(1.8)
        for x in (300, 640, 980):
            on.click(x, 36)
            on.read(0.9)


def kipp(on, picture):
    three_tabs(on)
    on.keys("Super_L+h")
    on.keys("Super_L+h")
    on.write_text("clear; { printf 'connect\\tsh\\nsubscribe\\t*\\n'; cat; } | socat - UNIX:$XDG_RUNTIME_DIR/kippsrv.sock\n", 5)
    on.read(1)
    picture()


def currant(on, picture):
    three_tabs(on)
    picture("-g", f"0,0 {WIDTH}x{stage.CELLS}")


FILMS = dict(desktop=desktop, oranger=oranger, login=login, tabs=tabs, nord=nord, pearuser=pearuser,
             **{"figer-apps": figer_apps, "figer-nm": figer_nm, "figer-cal": figer_cal, "pearuser-preview": pearuser_preview})
STILLS = dict(kipp=kipp, currant=currant)


def shoot(name, hand, work, out):
    on = stage.Stage(hand, fill_home)
    try:
        if name in FILMS:
            raw = f"{work}/{name}.mkv"
            if name != "login":
                on.read(2.5)
            FILMS[name](on, functools.partial(on.film, raw))
        else:
            raw = f"{work}/{name}.png"
            on.read(2.5)
            STILLS[name](on, lambda *area: on.picture(raw, *area))
    finally:
        on.stop()
    made = f"{work}/{name}.webp"
    if name in FILMS:
        ffmpeg("-i", raw, "-vf", f"fps={FRAMES}", "-c:v", "libwebp_anim", "-quality", QUALITY, "-compression_level", 4, "-loop", 0, made)
    else:
        ffmpeg("-i", raw, "-c:v", "libwebp", "-lossless", 1, made)
    shutil.copy(made, out)
    return f"{name}: {os.path.getsize(made) // 1024} KB"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", default=os.path.join(repo, "website", "shots"))
    parser.add_argument("shots", nargs="*", metavar="SHOT", help=", ".join([*FILMS, *STILLS]))
    arguments = parser.parse_args()
    names = arguments.shots or [*FILMS, *STILLS]
    if unknown := set(names) - FILMS.keys() - STILLS.keys():
        parser.error("no such shot: " + ", ".join(sorted(unknown)))
    with tempfile.TemporaryDirectory() as work, concurrent.futures.ThreadPoolExecutor(AT_ONCE) as crew:
        hand = stage.hand_build(work)
        takes = [crew.submit(shoot, name, hand, work, arguments.out) for name in names]
        for take in concurrent.futures.as_completed(takes):
            print(take.result(), flush=True)


if __name__ == "__main__":
    main()
