#!/usr/bin/env python3
# =============================================================================
# CS:GO Project - match recording downloads, straight off the game servers
# (15 Nov 2026)
#
# Runs on the Linux game server box as the cs-demo-share service. It lets staff
# download a match recording (.dem) straight
# from the server folders, with nothing in between.
#
# Nobody can just ask it for files. Every download link is made by the host,
# only for an admin with the ban permission, and is signed with a password
# that only the host and this box know (SECRET in settings.txt). A link stops
# working after its time runs out (the host gives 30 minutes). Without a good
# signature the answer is always "no".
#
# Only .dem files in <server folder>/csgo/demos can be
# sent. Folder names, "..", slashes and odd characters in a name are refused.
#
# A recording that is still being written (changed in the last minute) is
# refused, so nobody downloads half a match.
#
# It runs at the lowest priority and sends at most MAX_MB_PER_SECOND, so a
# download never slows a match.
#
# Settings: settings.txt next to this file (name=value lines).
#
# 8 Dec 2026 - CASE WATCH. Reviewers get an anonymous copy of a case's
# recording, never the real one. /watch makes that copy here on the box
# (cs_watch_anon.py beside this file: every name is "Player 1" and so on, the
# reported player is "The Suspect", every Steam id and clan tag is gone) and
# keeps it in the watch_cases folder beside this file, gzipped. Making a copy
# takes up to a minute or two in a separate process at the lowest priority;
# until it is ready /watch answers 202 and the launcher asks again a few
# seconds later. The host deletes a case's copy (/watch/delete) once the case
# is decided and confirmed; anything older than WATCH_KEEP_DAYS is deleted
# anyway.
# =============================================================================
import glob
import hashlib
import hmac
import os
import re
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

HERE = os.path.dirname(os.path.abspath(__file__))
FOLDERS = ("demos",)
LEAF = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._\-]{0,200}$")
SERVER = re.compile(r"^[A-Za-z0-9._\-]{0,64}$")
STILL_WRITING_SECONDS = 60
LONGEST_LINK_SECONDS = 24 * 3600
CASE = re.compile(r"^[0-9]{1,19}$")
STEAM64 = re.compile(r"^7656119[0-9]{10}$")
WATCH_FAILED_RETRY_SECONDS = 15 * 60


def read_settings(path):
    values = {}
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as handle:
            for line in handle:
                line = line.strip().replace("\r", "")
                if not line or line.startswith("#") or "=" not in line:
                    continue
                name, value = line.split("=", 1)
                values[name.strip()] = value.strip()
    except OSError:
        pass
    return values


def log(text):
    sys.stdout.write(time.strftime("%Y-%m-%d %H:%M:%S ") + text + "\n")
    sys.stdout.flush()


def sign(secret, server, file, expires):
    message = "v1\n%s\n%s\n%d" % (server, file, expires)
    return hmac.new(secret.encode("utf-8"), message.encode("utf-8"), hashlib.sha256).hexdigest()


def sign_watch(secret, case, file, suspect, expires):
    message = "v1watch\n%s\n%s\n%s\n%d" % (case, file, suspect, expires)
    return hmac.new(secret.encode("utf-8"), message.encode("utf-8"), hashlib.sha256).hexdigest()


def sign_watch_delete(secret, case, expires):
    message = "v1watchdelete\n%s\n%d" % (case, expires)
    return hmac.new(secret.encode("utf-8"), message.encode("utf-8"), hashlib.sha256).hexdigest()


class WatchCopies:
    """The anonymous Case Watch copies in the watch_cases folder."""

    def __init__(self, folder, keep_days):
        self.folder = folder
        self.keep_days = keep_days
        self.lock = threading.Lock()
        self.making = {}   # case -> subprocess.Popen
        self.failed = {}   # case -> (time, reason)
        os.makedirs(folder, mode=0o700, exist_ok=True)

    def path(self, case):
        # ".team" (11 Dec 2026): copies with only the Suspect's team's chat and
        # voice. Copies made before that have the old name, so they are made
        # again the next time they are asked for.
        return os.path.join(self.folder, "case_%s.team.dem.gz" % case)

    def state(self, case, source, suspect):
        """("ready", path) or ("making", None) or ("failed", reason)."""
        target = self.path(case)
        with self.lock:
            job = self.making.get(case)
            if job is not None:
                code = job.poll()
                if code is None:
                    return "making", None
                del self.making[case]
                if code != 0 or not os.path.isfile(target):
                    reason = "the anonymous copy could not be made (code %s)" % code
                    self.failed[case] = (time.time(), reason)
                    log("case %s: %s" % (case, reason))
                else:
                    log("case %s: anonymous copy ready (%d MB)" % (case, os.path.getsize(target) // (1024 * 1024)))
            if os.path.isfile(target):
                return "ready", target
            failed = self.failed.get(case)
            if failed and time.time() - failed[0] < WATCH_FAILED_RETRY_SECONDS:
                return "failed", failed[1]
            self.failed.pop(case, None)
            tool = os.path.join(HERE, "cs_watch_anon.py")
            if not os.path.isfile(tool):
                return "failed", "cs_watch_anon.py is missing beside demo-share.py"
            log("case %s: making the anonymous copy of %s" % (case, os.path.basename(source)))
            errors = open(os.path.join(self.folder, "case_%s.log" % case), "ab")
            self.making[case] = subprocess.Popen(
                [sys.executable, tool, source, target, suspect],
                stdout=errors, stderr=errors, stdin=subprocess.DEVNULL, close_fds=True)
            errors.close()
            return "making", None

    def delete(self, case):
        removed = 0
        with self.lock:
            job = self.making.pop(case, None)
            if job is not None and job.poll() is None:
                job.kill()
            self.failed.pop(case, None)
            for name in ("case_%s.team.dem.gz" % case, "case_%s.team.dem.gz.part" % case,
                         "case_%s.dem.gz" % case, "case_%s.dem.gz.part" % case, "case_%s.log" % case):
                try:
                    os.remove(os.path.join(self.folder, name))
                    removed += 1
                except OSError:
                    pass
        return removed

    def sweep(self):
        """Deletes copies older than keep_days (the host deletes them sooner)."""
        cutoff = time.time() - self.keep_days * 86400
        for path in glob.glob(os.path.join(glob.escape(self.folder), "case_*")):
            try:
                if os.path.getmtime(path) < cutoff:
                    os.remove(path)
                    log("deleted old Case Watch copy %s" % os.path.basename(path))
            except OSError:
                pass

    def sweep_forever(self):
        while True:
            try:
                self.sweep()
            except Exception as error:  # noqa: BLE001 - the sweep must never stop the service
                log("watch sweep failed: %s" % error)
            time.sleep(3600)


def split_name(file):
    """Returns (folders to look in, leaf) or None when the name is not allowed."""
    file = file.replace("\\", "/").strip()
    if file.count("/") > 1:
        return None
    if "/" in file:
        folder, leaf = file.split("/", 1)
        if folder not in FOLDERS:
            return None
        folders = (folder,)
    else:
        folders, leaf = FOLDERS, file
    if not LEAF.match(leaf) or ".." in leaf:
        return None
    return folders, leaf


def server_dirs_in_order(dirs, server):
    """The folder that matches cs-<number> first, then the rest."""
    match = re.search(r"(\d+)$", server or "")
    if not match:
        return list(dirs)
    wanted = "server" + match.group(1)
    first = [d for d in dirs if os.path.basename(d.rstrip("/")) == wanted]
    return first + [d for d in dirs if d not in first]


# Finds a recording on this machine.
def find_recording(dirs, server, file):
    parts = split_name(file)
    if parts is None:
        return None
    folders, leaf = parts
    base = leaf[:-4] if leaf.lower().endswith(".dem") else leaf
    for directory in server_dirs_in_order(dirs, server):
        for folder in folders:
            top = os.path.realpath(os.path.join(directory, "csgo", folder))
            if not os.path.isdir(top):
                continue
            exact = os.path.join(top, base + ".dem")
            found = [exact] if os.path.isfile(exact) else []
            if not found:
                # Renamed at the end of the match with the flagged players'
                # names added: <base>_<names>.dem. The newest one wins.
                found = sorted(glob.glob(os.path.join(glob.escape(top), glob.escape(base) + "_*.dem")),
                               key=lambda p: os.path.getmtime(p), reverse=True)
            for path in found:
                real = os.path.realpath(path)
                if os.path.dirname(real) == top and os.path.isfile(real):
                    return real
    return None


# Answers the web requests for recordings.
class Handler(BaseHTTPRequestHandler):
    server_version = "CsgoProjectDemos/1"
    sys_version = ""

    def log_message(self, format, *args):  # noqa: A002 - the base class's name
        log("%s %s" % (self.client_address[0], format % args))

    def refuse(self, code, text):
        body = (text + "\n").encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    # Checks the link and sends what it asks for.
    def do_GET(self):  # noqa: N802 - the base class's name
        settings = self.server.settings
        parts = urlsplit(self.path)
        if parts.path == "/ping":
            return self.refuse(200, "ok")
        if parts.path == "/watch":
            return self.watch(parts)
        if parts.path == "/watch/delete":
            return self.watch_delete(parts)
        if parts.path != "/demo":
            return self.refuse(404, "Not here.")
        query = parse_qs(parts.query, keep_blank_values=True)
        get = lambda name: (query.get(name) or [""])[0]
        server, file, signature = get("server"), get("file"), get("sig").lower()
        try:
            expires = int(get("exp"))
        except ValueError:
            return self.refuse(403, "This link is not valid.")
        now = int(time.time())
        if not SERVER.match(server) or split_name(file) is None:
            return self.refuse(403, "This link is not valid.")
        good = sign(settings["SECRET"], server, file, expires)
        if not hmac.compare_digest(good, signature):
            return self.refuse(403, "This link is not valid.")
        if expires < now:
            return self.refuse(410, "This link has run out. Press Download again in the launcher.")
        if expires > now + LONGEST_LINK_SECONDS:
            return self.refuse(403, "This link is not valid.")
        path = find_recording(settings["DIRS"], server, file)
        if path is None:
            return self.refuse(404, "That recording is not on the game servers any more.")
        if now - os.path.getmtime(path) < STILL_WRITING_SECONDS:
            return self.refuse(409, "That match is still being recorded. Try again once the match is over.")
        self.send_file(path, os.path.basename(path))

    def checked_link(self, query, signer):
        """The link's expiry after checking its signature, or None (already answered)."""
        settings = self.server.settings
        signature = (query.get("sig") or [""])[0].lower()
        try:
            expires = int((query.get("exp") or [""])[0])
        except ValueError:
            self.refuse(403, "This link is not valid.")
            return None
        good = signer(settings["SECRET"], expires)
        if not hmac.compare_digest(good, signature):
            self.refuse(403, "This link is not valid.")
            return None
        now = int(time.time())
        if expires < now:
            self.refuse(410, "This link has run out.")
            return None
        if expires > now + LONGEST_LINK_SECONDS:
            self.refuse(403, "This link is not valid.")
            return None
        return expires

    def watch(self, parts):
        """A Case Watch case's anonymous copy (made here the first time)."""
        settings = self.server.settings
        query = parse_qs(parts.query, keep_blank_values=True)
        get = lambda name: (query.get(name) or [""])[0]
        case, file, suspect = get("case"), get("file"), get("suspect")
        if not CASE.match(case) or not STEAM64.match(suspect) or split_name(file) is None:
            return self.refuse(403, "This link is not valid.")
        if self.checked_link(query, lambda secret, exp: sign_watch(secret, case, file, suspect, exp)) is None:
            return None
        copies = self.server.watch
        if os.path.isfile(copies.path(case)):
            return self.send_file(copies.path(case), "case_%s.dem.gz" % case)
        source = find_recording(settings["DIRS"], "", file)
        if source is None:
            return self.refuse(404, "That recording is not on the game servers any more.")
        if time.time() - os.path.getmtime(source) < STILL_WRITING_SECONDS:
            return self.refuse(409, "That match is still being recorded. Try again once the match is over.")
        state, detail = copies.state(case, source, suspect)
        if state == "ready":
            return self.send_file(detail, "case_%s.dem.gz" % case)
        if state == "making":
            return self.refuse(202, "The anonymous copy of this case is being made. Ask again in a few seconds.")
        return self.refuse(500, "The anonymous copy of this case could not be made: %s" % detail)

    def watch_delete(self, parts):
        query = parse_qs(parts.query, keep_blank_values=True)
        case = (query.get("case") or [""])[0]
        if not CASE.match(case):
            return self.refuse(403, "This link is not valid.")
        if self.checked_link(query, lambda secret, exp: sign_watch_delete(secret, case, exp)) is None:
            return None
        removed = self.server.watch.delete(case)
        log("case %s: anonymous copy deleted for the host (%d file(s))" % (case, removed))
        return self.refuse(200, "deleted" if removed else "not there")

    # Sends the file.
    def send_file(self, path, name):
        settings = self.server.settings
        size = os.path.getsize(path)
        log("sending %s (%d MB) to %s" % (path, size // (1024 * 1024), self.client_address[0]))
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(size))
        self.send_header("Content-Disposition", 'attachment; filename="%s"' % name)
        self.send_header("X-Recording-Name", name)
        self.end_headers()
        per_second = max(1, settings["MAX_MB"]) * 1024 * 1024
        chunk = 256 * 1024
        started = time.monotonic()
        sent = 0
        try:
            with open(path, "rb") as handle:
                while True:
                    block = handle.read(chunk)
                    if not block:
                        break
                    self.wfile.write(block)
                    sent += len(block)
                    ahead = sent / per_second - (time.monotonic() - started)
                    if ahead > 0:
                        time.sleep(ahead)
        except (BrokenPipeError, ConnectionResetError):
            log("the download of %s was stopped by the other end" % name)


# Reads the settings and starts.
def main():
    raw = read_settings(os.path.join(HERE, "settings.txt"))
    secret = raw.get("SECRET", "")
    if len(secret) < 32:
        log("settings.txt has no SECRET (at least 32 characters). Run Install-Demo-Downloads.bat again.")
        return 1
    dirs = [d for d in raw.get("SERVER_DIRS", "").split() if d.startswith("/")]
    if not dirs:
        log("settings.txt has no SERVER_DIRS.")
        return 1
    try:
        port = int(raw.get("PORT", "27099"))
        max_mb = int(raw.get("MAX_MB_PER_SECOND", "25"))
    except ValueError:
        log("PORT and MAX_MB_PER_SECOND in settings.txt must be numbers.")
        return 1
    try:
        keep_days = max(1, int(raw.get("WATCH_KEEP_DAYS", "21")))
    except ValueError:
        keep_days = 21
    watch_folder = raw.get("WATCH_DIR", "") or os.path.join(HERE, "watch_cases")
    httpd = ThreadingHTTPServer(("0.0.0.0", port), Handler)
    httpd.daemon_threads = True
    httpd.settings = {"SECRET": secret, "DIRS": dirs, "MAX_MB": max_mb}
    httpd.watch = WatchCopies(watch_folder, keep_days)
    threading.Thread(target=httpd.watch.sweep_forever, daemon=True).start()
    log("ready on port %d for %s (Case Watch copies in %s)" % (port, " ".join(dirs), watch_folder))
    httpd.serve_forever()
    return 0


if __name__ == "__main__":
    sys.exit(main())
