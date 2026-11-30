#!/usr/bin/env python3
"""The weather: cornucopia's formjecter.conf puts global.conf's (weather :place :units) into the
session's copy of weather-cornucopia.lua under $XDG_DATA_HOME, kippsrv runs cornucopia-weather with them, and
the source retains weather/now and the three days after today with the fields currant
and figer's :weather read. cornucopia-weather is a stand-in printing Open-Meteo's recorded answer.
Usage: test.py vendor/forms/formjecter/build/formjecter. Runs kippsrv's release from vendor/kippsrv in a scratch
home, never the machine's own."""
import os, shutil, signal, subprocess, sys, tempfile, time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import headless
from headless import check

repository = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
scratch = tempfile.mkdtemp()
runtime, data, config, programs = scratch + "/runtime", scratch + "/data", scratch + "/config", scratch + "/programs"
sources = data + "/kippsrv/sources.d"
for folder in (runtime, sources, config + "/cornucopia", config + "/formjecter", programs):
    os.makedirs(folder, 0o700)
shutil.copy(f"{repository}/session/weather-cornucopia.lua", sources)
shutil.copy(f"{repository}/session/formjecter.conf", config + "/formjecter")  # as the session does
with open(config + "/cornucopia/global.conf", "w") as file:
    file.write('(look :cells 20)\n(weather :place "52.52,13.41" :units metric)\n')

ANSWER = """place\t52.52,13.41\tC\tkm/h
latitude,longitude,elevation,utc_offset_seconds,timezone,timezone_abbreviation
52.512604,13.419517,38.0,3600,Europe/Berlin,GMT+1

time,temperature_2m (°C),apparent_temperature (°C),relative_humidity_2m (%),wind_speed_10m (km/h),weather_code (wmo code),is_day ()
2026-11-27T03:15,-1.9,-5.8,82,7.6,3,0
latitude,longitude,elevation,utc_offset_seconds,timezone,timezone_abbreviation
52.512604,13.419517,38.0,3600,Europe/Berlin,GMT+1

time,weather_code (wmo code),temperature_2m_max (°C),temperature_2m_min (°C)
2026-11-27,3,-0.9,-2.0
2026-11-28,61,0.5,-2.9
2026-11-29,3,0.0,-4.3
2026-11-30,0,0.8,-1.1
"""
with open(scratch + "/answer", "w") as file:
    file.write(ANSWER)
with open(programs + "/cornucopia-weather", "w") as file:
    file.write(f'#!/bin/sh\nprintf "%s\\n" "$*" >"{scratch}/asked"\ncat "{scratch}/answer"\n')
os.chmod(programs + "/cornucopia-weather", 0o755)

environment = {key: value for key, value in os.environ.items() if key != "DBUS_SESSION_BUS_ADDRESS"}
environment.update(HOME=scratch, XDG_RUNTIME_DIR=runtime, XDG_CONFIG_HOME=config, XDG_DATA_HOME=data,
                   XDG_DATA_DIRS=scratch + "/share", PATH=programs + ":" + environment["PATH"])

subprocess.run([sys.argv[1]], env=environment, capture_output=True, timeout=5)
source = open(sources + "/weather-cornucopia.lua").read()
check('local place = "52.52,13.41"\nlocal units = "metric"\n' in source,
      "cornucopia's formjecter.conf puts global.conf's weather place and units into the source under $XDG_DATA_HOME")


def values():
    try:
        with open(runtime + "/kippsrv.state") as file:
            lines = [line.rstrip("\n").split("\t") for line in file]
    except FileNotFoundError:
        return {}
    return {fields[1]: dict(field.split("=", 1) for field in fields[2:]) for fields in lines if len(fields) > 1}


kippsrv = subprocess.Popen([f"{repository}/vendor/kippsrv/bin/kippsrv"], env=environment, stdin=subprocess.DEVNULL,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
try:
    deadline = time.time() + 5
    while "weather/day/3" not in values() and time.time() < deadline:
        time.sleep(0.1)
    facts = values()
    asked = open(scratch + "/asked").read().strip() if os.path.exists(scratch + "/asked") else None
    check(asked == "52.52,13.41 metric", "kippsrv runs cornucopia-weather with the place and units formjecter put in")
    now = facts.get("weather/now", {})
    check(now.get("place") == "52.52,13.41" and now.get("temp") == "-2" and now.get("feels") == "-6"
          and now.get("degrees") == "C" and now.get("wind") == "8" and now.get("speed") == "km/h"
          and now.get("humidity") == "82" and now.get("words") == "overcast" and now.get("glyph"),
          "weather/now holds the place, the rounded temperatures, wind and humidity with their units, words and a glyph")
    days = [facts.get(f"weather/day/{day}", {}) for day in (1, 2, 3)]
    check([day.get("date") for day in days] == ["2026-11-28", "2026-11-29", "2026-11-30"]
          and days[0].get("high") == "1" and days[0].get("low") == "-3" and days[0].get("words") == "light rain"
          and all(day.get("glyph") for day in days),
          "weather/day/1 to 3 are the days after today, each with its date, high, low, words and glyph")
finally:
    os.killpg(kippsrv.pid, signal.SIGTERM)
    kippsrv.wait()
    shutil.rmtree(scratch, ignore_errors=True)

sys.exit(1 if headless.failures else 0)
