#!/usr/bin/env python3
"""A throwaway Jellyfin with an invented library for the click tests (JellyUITests, JellyTVUITests).

  Scripts/test-server.py <folder>    creates films with ffmpeg, starts a fresh Jellyfin on port 18099, signs
                                     up demo/demo and returns once the library is complete. Needs ffmpeg, on Linux also Docker.
"""
import json, os, subprocess, sys, time, urllib.parse, urllib.request

PORT, VERSION = 18099, "12.4"
ROOT = os.path.abspath(sys.argv[1])
PACKAGE = f"https://repo.jellyfin.org/files/server/macos/stable/v{VERSION}/arm64/jellyfin_{VERSION}-arm64.tar.xz"
# Title, year, age rating, minutes. The app is asked for these names, see UITestSupport/TestServer.swift.
MOVIES = [("Nordlicht", 2021, "FSK-6", 10), ("Sturmnacht", 2019, "FSK-16", 10), ("Kurzfilm", 2023, "FSK-0", 1)]
SERIES, EPISODES = "Leuchtturm", ["Ankunft", "Nebel", "Abschied"]


def film(path, title, minutes, kind="movie", extra="", rating="FSK-6"):
    """A test picture with a tone in two languages and two subtitle tracks."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    seconds = minutes * 60
    subtitles = []
    for code, word in (("ger", "Satz"), ("eng", "Line")):
        name = f"{ROOT}/{code}-{minutes}.srt"
        clock = lambda s: f"{s // 3600:02}:{s % 3600 // 60:02}:{s % 60:02},000"
        with open(name, "w") as file:
            for number, start in enumerate(range(1, seconds - 4, 5), 1):
                file.write(f"{number}\n{clock(start)} --> {clock(start + 4)}\n{word} {number}\n\n")
        subtitles.append(name)
    subprocess.run(["ffmpeg", "-v", "error", "-y",
                    "-f", "lavfi", "-i", f"testsrc2=size=640x360:rate=24:duration={seconds}",
                    "-f", "lavfi", "-i", f"sine=frequency=440:duration={seconds}", "-f", "lavfi", "-i", f"sine=frequency=660:duration={seconds}",
                    "-i", subtitles[0], "-i", subtitles[1], "-map", "0", "-map", "1", "-map", "2", "-map", "3", "-map", "4",
                    "-c:v", "libx264", "-preset", "ultrafast", "-crf", "30", "-g", "48", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "64k", "-c:s", "srt",
                    "-metadata:s:a:0", "language=ger", "-metadata:s:a:1", "language=eng",
                    "-metadata:s:s:0", "language=ger", "-metadata:s:s:1", "language=eng", "-disposition:s", "0", path + ".mkv"], check=True)
    root = "episodedetails" if kind == "episode" else "movie"
    with open(path + ".nfo", "w") as file:
        file.write(f"<{root}><title>{title}</title><plot>Ein erfundener Titel zum Testen.</plot><mpaa>{rating}</mpaa>{extra}</{root}>")


class Server:
    base = f"http://127.0.0.1:{PORT}"
    auth = 'MediaBrowser Client="setup", Device="setup", DeviceId="setup", Version="1"'

    def __call__(self, method, path, body=None, **query):
        url = self.base + path + ("?" + urllib.parse.urlencode(query) if query else "")
        request = urllib.request.Request(url, method=method, headers={"Content-Type": "application/json", "Authorization": self.auth},
                                         data=None if body is None else json.dumps(body).encode())
        answer = urllib.request.urlopen(request, timeout=60).read()
        return json.loads(answer) if answer else None


def wait(what, check, seconds=240):
    end = time.time() + seconds
    while time.time() < end:
        try:
            if check(): return
        except OSError:
            pass  # not up yet
        time.sleep(2)
    sys.exit(f"Zeit abgelaufen: {what}")


media = f"{ROOT}/media"
for title, year, rating, minutes in MOVIES:
    film(f"{media}/Filme/{title} ({year})/{title} ({year})", title, minutes, extra=f"<year>{year}</year>", rating=rating)
show = f"{media}/Serien/{SERIES} (2022)"
for number, title in enumerate(EPISODES, 1):
    film(f"{show}/Season 01/{SERIES} S01E{number:02}", title, 5, "episode", f"<season>1</season><episode>{number}</episode>")
with open(f"{show}/tvshow.nfo", "w") as file:
    file.write(f"<tvshow><title>{SERIES}</title><year>2022</year><mpaa>FSK-6</mpaa></tvshow>")

if sys.platform == "linux":
    # In Docker, with the films under the same path, so the rest is the same for both.
    subprocess.run(["docker", "rm", "-f", "jelly-klicktests"], capture_output=True)
    subprocess.run(["docker", "run", "-d", "--rm", "--name", "jelly-klicktests", "-p", f"{PORT}:8096", "-v", f"{media}:{media}:ro", f"jellyfin/jellyfin:{VERSION}"],
                   check=True, stdout=subprocess.DEVNULL)
else:
    program = f"{ROOT}/jellyfin"
    if not os.path.exists(program):
        os.makedirs(program)
        subprocess.run(["curl", "-fsSL", "--retry", "3", "-o", f"{ROOT}/jellyfin.tar.xz", PACKAGE], check=True)
        subprocess.run(["tar", "-xf", f"{ROOT}/jellyfin.tar.xz", "-C", program, "--strip-components", "1"], check=True)
    os.makedirs(f"{ROOT}/config", exist_ok=True)
    with open(f"{ROOT}/config/network.xml", "w") as file:
        file.write(f"<NetworkConfiguration><InternalHttpPort>{PORT}</InternalHttpPort><PublicHttpPort>{PORT}</PublicHttpPort>"
                   "<AutoDiscovery>false</AutoDiscovery></NetworkConfiguration>")
    ffmpeg = subprocess.run(["which", "ffmpeg"], capture_output=True, text=True, check=True).stdout.strip()
    subprocess.Popen([f"{program}/jellyfin", "--datadir", f"{ROOT}/data", "--configdir", f"{ROOT}/config", "--cachedir", f"{ROOT}/cache",
                      "--logdir", f"{ROOT}/log", "--webdir", f"{program}/jellyfin-web", "--ffmpeg", ffmpeg],
                     stdout=open(f"{ROOT}/server.log", "w"), stderr=subprocess.STDOUT, start_new_session=True)

server = Server()
wait("Jellyfin startet nicht", lambda: "StartupWizardCompleted" in server("GET", "/System/Info/Public"))
wait("Einrichtung antwortet nicht", lambda: server("GET", "/Startup/User"))
server("POST", "/Startup/Configuration", {"UICulture": "de", "MetadataCountryCode": "DE", "PreferredMetadataLanguage": "de", "ServerName": "Testserver"})
server("POST", "/Startup/User", {"Name": "demo", "Password": "demo"})
server("POST", "/Startup/RemoteAccess", {"EnableRemoteAccess": True, "EnableAutomaticPortMapping": False})
server("POST", "/Startup/Complete")
server.auth += f', Token="{server("POST", "/Users/AuthenticateByName", {"Username": "demo", "Pw": "demo"})["AccessToken"]}"'
for name, kind, types in (("Filme", "movies", ["Movie"]), ("Serien", "tvshows", ["Series", "Season", "Episode"])):
    server("POST", "/Library/VirtualFolders", {"LibraryOptions": {
        "PathInfos": [{"Path": f"{media}/{name}"}], "EnableRealtimeMonitor": False, "SaveLocalMetadata": False, "LocalMetadataReaderOrder": ["Nfo"],
        "TypeOptions": [{"Type": type, "MetadataFetchers": [], "ImageFetchers": []} for type in types]}},
        name=name, collectionType=kind, refreshLibrary="false")


def complete():
    """Scans until everything is there: a scan started while the libraries are still being added finds nothing."""
    if any(task["State"] != "Idle" for task in server("GET", "/ScheduledTasks")): return False
    counts = server("GET", "/Items/Counts")
    if counts["MovieCount"] == len(MOVIES) and counts["EpisodeCount"] == len(EPISODES): return True
    server("POST", "/Library/Refresh")
    return False


wait("Mediathek unvollständig", complete)
print(f"Testserver bereit: {server.base}, demo/demo")
