#!/usr/bin/env python3
"""A stand-in Jellyseerr for simulator tests of "Erkunden": discover rows, wishes and downloads that move.

Never test against a real Jellyseerr: its Jellyfin sign-in opens a Jellyfin session that is never closed and can use
up an account's session limit. Start this, then launch the Debug build with
  SIMCTL_CHILD_JELLY_SEERR_SERVER=http://127.0.0.1:15055 SIMCTL_CHILD_JELLY_SEERR_PASSWORD=x
Usage: seerr-mock.py [PORT]   (default 15055, clear of a real Jellyseerr on 5055; any name and password sign in)

The account is an admin (PERMISSIONS=32 in the environment: may only wish). With SESSION_SECONDS=30 a
sign-in expires after that time; JELLYFIN=http://127.0.0.1:18096 lets it be renewed through Quick Connect. Radarr, Radarr 4K and Sonarr answer on the next
port up with two indexers; RADARR_PORT and RADARR_KEY put a real throwaway Radarr in their place.
"""
import json, os, re, sys, threading, time, urllib.request
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

START = time.time()
GB = 1024 ** 3

# Blender Foundation's open movies (CC-BY, Spring public domain): colourful, free to show in App Store screenshots and the
# same titles as the screenshot library. tmdb id, type, title, date, poster, media status
# (2 pending, 3 processing, 4 partial, 5 available), downloads
TITLES = [
    (45745, "movie", "Sintel", "2010-09-27", "/l98Zns4oQe1BSvbF4hJ8oL6VSf0.jpg", 3, "movie-running"),
    (133701, "movie", "Tears of Steel", "2012-09-26", "/8qy3jRmaHR7f8VZh3iXCqCWfFsH.jpg", 3, "queued"),
    (9761, "movie", "Elephants Dream", "2006-03-24", "/9zROtU9TkpZQrOuEaMAp68FOWLK.jpg", 3, "paused"),
    (358332, "movie", "Cosmos Laundromat", "2015-08-10", "/5ZXi0oitpEgAdoJglFTc5SZF9nt.jpg", 3, None),
    (593048, "movie", "Spring", "2019-04-04", "/g5dSJtpoXYCSVx70srSAc3wqNFc.jpg", 3, None),
    (10378, "movie", "Big Buck Bunny", "2008-04-10", "/i9jJzvoXET4D9pOkoEwncSdNNER.jpg", 5, None),
    (253777, "movie", "Caminandes: Llama Drama", "2013-01-31", "/66VPke0YSiyfe97aobbcZ55ts56.jpg", 2, None),
    (253774, "movie", "Caminandes: Gran Dillama", "2013-11-22", "/7YtEiEzRBVCr8Sbgo1kVsr3OCMk.jpg", 2, None),
    (406956, "movie", "Caminandes: Llamigos", "2016-09-30", "/753kJbZ5iS7DUomTKX9qF5Cs5NY.jpg", None, None),
    (900001, "tv", "Caminandes: The Series", "2013-01-31", "/66VPke0YSiyfe97aobbcZ55ts56.jpg", None, None),
]
DECLINED = set()
if os.environ.get("LIST"):
    # For "Meine Liste": a series of which season 1 is there and season 2 was asked for, and a film whose request was declined.
    TITLES += [(900002, "tv", "Patagonia", "2024-05-01", "/753kJbZ5iS7DUomTKX9qF5Cs5NY.jpg", 4, None),
               (900003, "movie", "Steppenwind", "2025-10-03", "/g5dSJtpoXYCSVx70srSAc3wqNFc.jpg", None, None)]
    DECLINED.add(900003)
# REQUESTS=130 adds that many older requests, so the account's list has several pages.
OLDER = int(os.environ.get("REQUESTS") or 0)
DOWN_UNTIL = [0.0]
BACKDROPS = {}
VOTES = {45745: 7.5, 133701: 6.8, 9761: 6.0, 358332: 7.3, 593048: 7.6, 10378: 6.5, 253777: 7.2, 253774: 7.4, 406956: 7.6}
OVERVIEWS = {
    45745: "A wandering warrior finds an unlikely friend in a young dragon and sets out to bring it home.",
    133701: "A group of fighters in Amsterdam tries to save the world from a robot threat with one last experiment.",
    9761: "Two strangers explore a vast machine world where nothing is as it seems.",
    358332: "On a desolate island, a lonely sheep meets a salesman who offers him a lifetime of adventures.",
    593048: "A shepherd girl and her dog face ancient spirits in order to continue the cycle of life.",
    10378: "A gentle giant rabbit takes revenge on three bullying rodents after a day in the forest.",
    253777: "Koro the llama wants to get across the road, with a penguin as his only obstacle.",
    253774: "Koro the llama tries every trick to reach the greener grass behind an electric fence.",
    406956: "Koro the llama and a penguin compete for the last berry on a windswept Patagonian plain.",
}


PERMISSIONS = int(os.environ.get("PERMISSIONS", 2))
SESSION_SECONDS = int(os.environ.get("SESSION_SECONDS", 0))
NAMES = ["demo"]
JELLYFIN = os.environ.get("JELLYFIN")
PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 15055
ARR_PORT = PORT + 1
PROFILES = [{"id": 1, "name": "Any"}, {"id": 4, "name": "HD-1080p"}, {"id": 5, "name": "Ultra-HD"}, {"id": 6, "name": "HD - 720p/1080p"}]


def service(number, name, folder, is4k=False, series=False):
    entry = {"id": number, "name": name, "hostname": "localhost", "port": ARR_PORT, "apiKey": "mock", "useSsl": False,
             "baseUrl": "/sonarr" if series else "/radarr", "activeProfileId": 5 if is4k else 4,
             "activeProfileName": "Ultra-HD" if is4k else "HD-1080p", "activeDirectory": folder, "tags": [], "is4k": is4k, "isDefault": True,
             "externalUrl": "", "syncEnabled": True, "preventSearch": False, "tagRequests": False, "overrideRule": []}
    if series:
        entry.update({"seriesType": "standard", "animeSeriesType": "anime", "activeAnimeProfileId": None, "enableSeasonFolders": True})
    else:
        entry["minimumAvailability"] = "released"
    return entry


SERVICES = {"radarr": [service(0, "Radarr", "/media/movies"), service(1, "Radarr 4K", "/media/movies-4k", is4k=True)],
            "sonarr": [service(0, "Sonarr", "/media/series", series=True)]}
if os.environ.get("RADARR_PORT"):
    SERVICES["radarr"][0].update(port=int(os.environ["RADARR_PORT"]), apiKey=os.environ["RADARR_KEY"], baseUrl="")
FOLDERS = {"radarr": ["/media/movies", "/media/documentaries", "/media/movies-4k"], "sonarr": ["/media/series", "/media/anime"]}
# What Jellyseerr's API description demands of an entry that is saved; it also refuses one that names its id.
REQUIRED = {"radarr": ["name", "hostname", "port", "apiKey", "useSsl", "activeProfileId", "activeProfileName", "activeDirectory", "is4k",
                       "minimumAvailability", "isDefault"]}
REQUIRED["sonarr"] = [key for key in REQUIRED["radarr"] if key != "minimumAvailability"] + ["enableSeasonFolders"]
MAIN = {"apiKey": "mock", "hideAvailable": False, "partialRequestsEnabled": True, "enableSpecialEpisodes": False}
JOBS = {name: 0 for name in ("jellyfin-recently-added-scan", "jellyfin-full-scan", "radarr-scan", "sonarr-scan", "download-sync", "availability-sync")}
INDEXERS = [{"id": n, "name": name, "enableRss": True, "enableAutomaticSearch": n == 1, "enableInteractiveSearch": n == 1, "supportsRss": True,
             "supportsSearch": True, "priority": 25, "protocol": "usenet", "fields": [{"name": "apiKey", "value": "********"}]}
            for n, name in ((1, "Demo Indexer"), (2, "Second Indexer"))]
UPDATED = {}


def public(entry):
    keys = ("id", "name", "is4k", "isDefault", "activeDirectory", "activeProfileId", "activeAnimeProfileId", "activeAnimeDirectory")
    return dict({key: entry[key] for key in keys if key in entry}, activeTags=[])


def job(name):
    return {"id": name, "name": name, "type": "process", "running": JOBS[name] > time.time()}


def iso(seconds_from_now):
    return (datetime.now(timezone.utc) + timedelta(seconds=seconds_from_now)).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def clock(seconds):
    seconds = int(max(seconds, 0))
    days, rest = divmod(seconds, 86400)
    text = f"{rest // 3600:02d}:{rest % 3600 // 60:02d}:{rest % 60:02d}"
    return f"{days}.{text}" if days else text


def item(size, done, status, rate, download_id, episode=None):
    """A queue entry; `done` is the share already there, `rate` bytes per second while downloading."""
    left = size * (1 - done)
    running = status == "downloading" and left > 0
    entry = {"mediaType": "tv" if episode else "movie", "externalId": 1, "size": size, "sizeLeft": round(left),
             "status": status if left > 0 or status != "downloading" else "completed",
             "timeLeft": clock(left / rate) if running else None,
             "estimatedCompletionTime": iso(left / rate) if running else None,
             "title": "release", "downloadId": download_id}
    if episode:
        entry["episode"] = {"seasonNumber": episode[0], "episodeNumber": episode[1], "absoluteEpisodeNumber": 0, "id": 1}
    return entry


def downloads(kind):
    elapsed = time.time() - START
    if kind == "movie-running":  # 35 % at start, done after about 15 minutes
        size = 18 * GB
        done = min(0.35 + elapsed * 0.65 / 900, 1)
        return [item(size, done, "downloading", size * 0.65 / 900, "living-dead")]
    if kind == "season-pack":  # two episodes in one pack, a third waits
        size = 6 * GB
        done = min(0.12 + elapsed / 1500, 1)
        pack = [item(size, done, "downloading", size / 1500, "pioneer-one-s1", (1, n)) for n in (4, 5)]
        return pack + [item(2 * GB, 0, "queued", 1, "pioneer-one-s1e6", (1, 6))]
    if kind == "queued":
        return [item(9 * GB, 0, "queued", 1, "great-train-robbery")]
    if kind == "paused":
        return [item(12 * GB, 0.6, "paused", 1, "king-lear")]
    return []


def media(entry):
    tmdb, kind, _, _, _, status, dl = entry
    if status is None:
        return None
    info = {"id": tmdb, "tmdbId": tmdb, "mediaType": kind, "status": status, "downloadStatus": downloads(dl), "downloadStatus4k": []}
    if kind == "tv":
        info["seasons"] = [{"seasonNumber": 1, "status": 5}, {"seasonNumber": 2, "status": 3}] if status == 4 else []
    if status == 5:
        info["jellyfinMediaId"] = "mock"
    return info


def title(entry):
    tmdb, kind, name, date, poster, _, _ = entry
    result = {"id": tmdb, "mediaType": kind, "posterPath": poster, "backdropPath": BACKDROPS.get(tmdb, poster),
              "voteAverage": VOTES.get(tmdb, 7.0), "overview": OVERVIEWS.get(tmdb, ""), "mediaInfo": media(entry)}
    result.update({"title": name, "releaseDate": date} if kind == "movie" else {"name": name, "firstAirDate": date})
    return result


def details(entry):
    result = title(entry)
    if entry[1] == "tv":
        result.update({"numberOfSeasons": 2, "seasons": [{"seasonNumber": n, "name": f"Season {n}", "episodeCount": 6} for n in (1, 2)]})
    else:
        result["runtime"] = 150
    return result


def request(entry, number):
    """Statuses as Jellyseerr has them: 1 waits for approval, 2 approved, 3 declined, 5 complete. A declined title is back at 1."""
    status = 3 if entry[0] in DECLINED else {5: 5, 3: 2, 4: 2}.get(entry[5], 1)
    info = media(entry) or {"id": entry[0], "tmdbId": entry[0], "mediaType": entry[1], "status": 1, "downloadStatus": [], "downloadStatus4k": []}
    return {"id": number, "status": status, "is4k": False, "type": entry[1], "media": info,
            "seasons": [{"seasonNumber": 2, "status": status}] if entry[1] == "tv" else []}


def requests():
    wished = [e for e in TITLES if e[5] is not None or e[0] in DECLINED]
    older = [(800000 + n, "movie", f"Older {n}", "2020-01-01", None, 5, None) for n in range(OLDER)]
    return [request(e, 9000 - n) for n, e in enumerate(older[:20] + wished + older[20:])]


def page(entries, query):
    """`take` and `skip` as in Jellyseerr, which gives 10 when nothing is asked for."""
    wanted = dict(re.findall(r"(take|skip)=(\d+)", query))
    take, skip = int(wanted.get("take", 10)), int(wanted.get("skip", 0))
    return {"pageInfo": {"pageSize": take, "results": len(entries)}, "results": entries[skip:skip + take]}


class Handler(BaseHTTPRequestHandler):
    def reply(self, body, status=200, headers=()):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        for name, value in headers:
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if self.path.endswith("/quickconnect/initiate"):
            # A real code from the Jellyfin in JELLYFIN, so the app's approval there is tested too.
            if not JELLYFIN:
                return self.reply({"message": "Failed to initiate quick connect."}, 500)
            asked = urllib.request.Request(JELLYFIN + "/QuickConnect/Initiate", method="POST", headers={
                "Authorization": 'MediaBrowser Client="seerr-mock", Device="seerr-mock", DeviceId="seerr-mock", Version="1"'})
            pending = json.load(urllib.request.urlopen(asked))
            return self.reply({"code": pending["Code"], "secret": pending["Secret"]})
        if self.path.endswith("/quickconnect/authenticate"):
            pending = json.load(urllib.request.urlopen(JELLYFIN + "/QuickConnect/Connect?secret=" + json.loads(body)["secret"]))
            if not pending["Authenticated"]:
                return self.reply({"message": "Quick Connect not authorized"}, 403)
        if self.path.startswith("/api/v1/auth/"):
            NAMES.append(json.loads(body or b"{}").get("username") or NAMES[-1])
            return self.reply({"id": 1, "displayName": "Mia", "jellyfinUsername": NAMES[-1], "permissions": PERMISSIONS},
                              headers=[("Set-Cookie", f"connect.sid=mock{time.time_ns()}; Path=/; HttpOnly")])
        if self.path.startswith("/api/v1/request"):
            # A wish is approved at once and stays that way until the mock is restarted.
            wished = json.loads(body or b"{}")
            sys.stderr.write(f"seerr-mock WISH {json.dumps(wished)}\n")
            for index, entry in enumerate(TITLES):
                if entry[0] == wished.get("mediaId") and entry[1] == wished.get("mediaType") and entry[5] is None:
                    TITLES[index] = entry[:5] + (3, None)
                    DECLINED.discard(entry[0])
            return self.reply({"id": 99, "status": 2})
        path = self.path.removeprefix("/api/v1/")
        if path == "settings/main" and PERMISSIONS & 2:
            MAIN.update(json.loads(body))
            sys.stderr.write(f"seerr-mock MAIN {body.decode()}\n")
            return self.reply(MAIN)
        match = re.fullmatch(r"settings/jobs/([a-z-]+)/run", path)
        if match and match[1] in JOBS and PERMISSIONS & 2:
            JOBS[match[1]] = time.time() + 6
            return self.reply(job(match[1]))
        self.reply({"message": "not mocked"}, 404)

    def do_PUT(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)))
        match = re.fullmatch(r"/api/v1/settings/(radarr|sonarr)/(\d+)", self.path)
        if not match or not PERMISSIONS & 2:
            return self.reply({"message": "not mocked"}, 404)
        missing = [key for key in REQUIRED[match[1]] if key not in body]
        if "id" in body or missing:
            return self.reply({"message": "request/body/id is read-only" if "id" in body else f"request/body must have {missing}"}, 400)
        entry = dict(body, id=int(match[2]))
        SERVICES[match[1]][int(match[2])] = entry
        sys.stderr.write(f"seerr-mock SAVED {json.dumps(entry)}\n")
        self.reply(entry)

    def do_GET(self):
        path, _, query = self.path.partition("?")
        # Steering a running test: /mock/arrive/<number>, /mock/decline/<number>, /mock/down/<seconds>.
        match = re.fullmatch(r"/mock/(arrive|decline|down)/(\d+)", path)
        if match:
            number = int(match[2])
            if match[1] == "down":
                DOWN_UNTIL[0] = time.time() + number
            else:
                DECLINED.discard(number)
                if match[1] == "decline": DECLINED.add(number)
                for index, entry in enumerate(TITLES):
                    if entry[0] == number: TITLES[index] = entry[:5] + (5 if match[1] == "arrive" else None, None)
            return self.reply({"ok": True})
        if time.time() < DOWN_UNTIL[0]:
            return self.reply({"message": "down"}, 503)
        path = path.removeprefix("/api/v1/")
        # An expired session, as Jellyseerr answers it: 403, not 401.
        signed_in = re.search(r"connect\.sid=mock(\d+)", self.headers.get("Cookie") or "")
        if SESSION_SECONDS and signed_in and time.time() > int(signed_in[1]) / 1e9 + SESSION_SECONDS and path not in ("status", "settings/public"):
            return self.reply({"status": 403, "error": "You do not have permission to access this endpoint"}, 403)
        match = re.fullmatch(r"service/(radarr|sonarr)(?:/(\d+))?", path)
        if match:
            if match[2] is None:
                return self.reply([public(entry) for entry in SERVICES[match[1]]])
            folders = [{"id": n, "path": folder, "freeSpace": 900 * GB, "totalSpace": 4000 * GB} for n, folder in enumerate(FOLDERS[match[1]], 1)]
            return self.reply({"server": public(SERVICES[match[1]][int(match[2])]), "profiles": PROFILES, "rootFolders": folders, "tags": []})
        if path.startswith("settings/") and path != "settings/public":
            if not PERMISSIONS & 2:
                return self.reply({"status": 403, "error": "You do not have permission to access this endpoint"}, 403)
            answers = {"settings/radarr": SERVICES["radarr"], "settings/sonarr": SERVICES["sonarr"], "settings/main": MAIN,
                       "settings/jobs": [job(name) for name in JOBS]}
            if path in answers:
                return self.reply(answers[path])
        if path == "status":
            return self.reply({"version": "3.4.0", "updateAvailable": True})
        if path == "settings/public":
            return self.reply({"applicationTitle": "Jellyseerr", "localLogin": True, "mediaServerLogin": True, "mediaServerType": 2})
        if path == "auth/me":
            return self.reply({"id": 1, "displayName": "Mia", "permissions": PERMISSIONS})
        if path.startswith("discover/") or path == "search":
            kinds = {"discover/movies": "movie", "discover/movies/upcoming": "movie", "discover/tv": "tv", "discover/tv/upcoming": "tv"}
            wanted = kinds.get(path)
            return self.reply({"results": [title(e) for e in TITLES if wanted in (None, e[1])]})
        if path == "request":
            entries = requests()
            if "filter=processing" in query: entries = [r for r in entries if r["status"] == 2]
            return self.reply(page(entries, query))
        if path == "media":
            wanted = {"pending": 2, "processing": 3, "partial": 4, "available": 5}
            code = next((value for name, value in wanted.items() if f"filter={name}" in query), None)
            return self.reply(page([media(e) for e in TITLES if e[5] is not None and code in (None, e[5])], query))
        match = re.fullmatch(r"(movie|tv)/(\d+)/(recommendations|similar)", path)
        if match:
            # Suggestions for any title of the library: every title of that kind, in whatever state it is.
            return self.reply({"results": [title(e) for e in TITLES if e[1] == match[1] and e[0] != int(match[2])]})
        if re.fullmatch(r"collection/\d+", path):
            return self.reply({"id": 7, "name": "Caminandes Filmreihe", "parts": [title(e) for e in TITLES if e[2].startswith("Caminandes")]})
        if re.fullmatch(r"person/\d+/combined_credits", path):
            # Any person of the library: in every film, the first ones the best known.
            cast = [dict(title(e), voteCount=1000 - n, genreIds=[16], character="Self") for n, e in enumerate(TITLES)]
            return self.reply({"id": 1, "cast": cast, "crew": []})
        match = re.fullmatch(r"(movie|tv)/(\d+)", path)
        if match:
            entry = next((e for e in TITLES if e[0] == int(match[2]) and e[1] == match[1]), None)
            # Every film counts as part of the one film series – also films only the library knows –, so any film of
            # the library shows its missing parts.
            extra = {"collection": {"id": 7, "name": "Caminandes Filmreihe"}} if match[1] == "movie" else {}
            if not entry:
                return self.reply(dict({"id": int(match[2]), "title": "Film der Mediathek"}, **extra)) if extra else self.reply({"message": "not found"}, 404)
            return self.reply(dict(details(entry), **extra))
        self.reply({"message": "not mocked"}, 404)

    def log_message(self, format, *args):
        sys.stderr.write("seerr-mock " + format % args + "\n")


class ArrHandler(Handler):
    """Radarr under /radarr, Sonarr (in a container, so not updatable from inside) under /sonarr."""

    def answer(self, body=None):
        kind, path = self.path.partition("?")[0].lstrip("/").split("/", 1)
        if path == "ping":
            return self.reply({"status": "OK"})
        if self.headers.get("X-Api-Key") != "mock":
            return self.reply({"error": "Unauthorized"}, 401)
        path = path.removeprefix("api/v3/")
        old, new = ("7.0.3.10918", "7.1.2.11103") if kind == "radarr" else ("5.0.1.100", "5.1.0.200")
        if path == "system/status":
            version = new if UPDATED.get(kind, time.time() + 1) < time.time() else old
            return self.reply({"version": version, "isDocker": kind == "sonarr", "packageUpdateMechanism": "docker" if kind == "sonarr" else "builtIn"})
        if path == "update":
            return self.reply([{"version": new, "installed": False, "installable": True, "latest": True}, {"version": old, "installed": True}])
        if path == "command":
            UPDATED[kind] = time.time() + 8
            return self.reply({"id": 1, "name": body["name"], "status": "queued"}, 201)
        if path == "indexer":
            return self.reply(INDEXERS)
        if path == "indexer/test":
            return self.reply({}) if body["id"] == 1 else self.reply([{"errorMessage": "Unable to connect to indexer"}], 400)
        match = re.fullmatch(r"indexer/(\d+)", path)
        if match and body:
            INDEXERS[int(match[1]) - 1] = body
            return self.reply(body, 202)
        self.reply({"message": "NotFound"}, 404)

    def do_GET(self):
        self.answer()

    def do_POST(self):
        self.answer(json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0))))

    do_PUT = do_POST


if __name__ == "__main__":
    print(f"Jellyseerr mock on http://127.0.0.1:{PORT}")
    host = os.environ.get("BIND", "127.0.0.1")
    threading.Thread(target=ThreadingHTTPServer((host, ARR_PORT), ArrHandler).serve_forever, daemon=True).start()
    ThreadingHTTPServer((host, PORT), Handler).serve_forever()
