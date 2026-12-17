#!/usr/bin/env python3
"""A fixture registry for the release chain's publish workflows.

It serves an npm registry under /npm/ and a Cargo sparse registry under
/crates/, keeps every upload in memory, and lists a version to installers
only --delay seconds after it accepted the upload, so a publisher meets the
window in which a registry has accepted a version and does not list it yet.

Faults, each naming packages (npm names or crate names), comma separated:
  --lose-first-reply  store the first upload, then answer 500, as a lost reply
  --refuse-first      refuse the first upload with 500 and store nothing
  --tamper-download   serve other bytes for the archive than were uploaded
--tarball-delay S answers an npm tarball 404 until S seconds after the upload,
so the listing comes before the download. --hide-from-curl N hides every npm
version from the first N package-document reads by curl, while npm's client
sees them, so the workflow's read and npm's own read disagree.
Duplicate uploads get the registries' own answers: npmjs's 403 "You cannot
publish over the previously published versions" and crates.io's 400
"crate version `x` is already uploaded" (rust-lang/crates.io
src/controllers/krate/publish.rs, duplicate_version_error).
Every request is logged to stdout with a UTC timestamp.
"""

import argparse
import base64
import hashlib
import json
import struct
import sys
import threading
import time
import urllib.parse
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

parser = argparse.ArgumentParser()
parser.add_argument("--port", type=int, default=4873)
parser.add_argument("--delay", type=float, default=0)
parser.add_argument("--lose-first-reply", default="")
parser.add_argument("--refuse-first", default="")
parser.add_argument("--tamper-download", default="")
parser.add_argument("--tarball-delay", type=float, default=0)
parser.add_argument("--hide-from-curl", type=int, default=0)
args = parser.parse_args()
names = lambda value: {n for n in value.split(",") if n}
LOSE, REFUSE, TAMPER = names(args.lose_first_reply), names(args.refuse_first), names(args.tamper_download)
uploads_seen = {}
curl_reads = [0]
lock = threading.Lock()
npm = {}  # name -> version -> {"tarball": bytes, "at": float, "manifest": dict, "file": str}
crates = {}  # lowercase name -> version -> {"crate": bytes, "at": float, "entry": dict}


def log(message):
    stamp = datetime.now(timezone.utc).isoformat(timespec="milliseconds")
    print(f"{stamp} {message}", flush=True)


def listed(record):
    return time.time() - record["at"] >= args.delay


def fault(name):
    """The fault for this upload of name, counting uploads per name."""
    with lock:
        uploads_seen[name] = uploads_seen.get(name, 0) + 1
        first = uploads_seen[name] == 1
    if first and name in LOSE:
        return "lose"
    if first and name in REFUSE:
        return "refuse"
    return None


def index_path(name):
    n = name.lower()
    if len(n) <= 2:
        return f"{len(n)}/{n}"
    if len(n) == 3:
        return f"3/{n[0]}/{n}"
    return f"{n[:2]}/{n[2:4]}/{n}"


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def reply(self, status, body=b"", content_type="application/json"):
        if isinstance(body, (dict, list)):
            body = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
        log(f"{self.command} {self.path} -> {status}")

    def body(self):
        return self.rfile.read(int(self.headers.get("Content-Length", 0)))

    def base(self):
        return f"http://{self.headers['Host']}"

    # npm -----------------------------------------------------------------
    def npm_document(self, name):
        if self.headers.get("User-Agent", "").startswith("curl/"):
            with lock:
                curl_reads[0] += 1
                hidden = curl_reads[0] <= args.hide_from_curl
            if hidden:
                log(f"npm hid {name} from curl read {curl_reads[0]} (injected)")
                return None
        versions = {v: r for v, r in npm.get(name, {}).items() if listed(r)}
        if not versions:
            return None
        latest = max(versions, key=lambda v: versions[v]["at"])
        doc = {"name": name, "dist-tags": {"latest": latest}, "versions": {}}
        for v, r in versions.items():
            doc["versions"][v] = {
                "name": name,
                "version": v,
                "dist": {
                    "tarball": f"{self.base()}/npm/{name}/-/{r['file']}",
                    "integrity": "sha512-" + base64.b64encode(hashlib.sha512(r["tarball"]).digest()).decode(),
                    "shasum": hashlib.sha1(r["tarball"]).hexdigest(),
                },
            }
        return doc

    def npm_get(self, path):
        if "/-/" in path:
            name, file = path.split("/-/", 1)
            name = urllib.parse.unquote(name)
            for r in npm.get(name, {}).values():
                if r["file"] == file:
                    if time.time() - r["at"] < args.tarball_delay:
                        return self.reply(404, {"error": "not found (injected tarball delay)"})
                    data = r["tarball"]
                    if name in TAMPER:
                        data = data + b"tampered"
                    return self.reply(200, data, "application/octet-stream")
            return self.reply(404, {"error": "not found"})
        doc = self.npm_document(urllib.parse.unquote(path))
        return self.reply(200, doc) if doc else self.reply(404, {"error": "Not found"})

    def npm_put(self, path):
        name = urllib.parse.unquote(path)
        doc = json.loads(self.body())
        version = next(iter(doc["versions"]))
        attachment = next(iter(doc["_attachments"].values()))
        tarball = base64.b64decode(attachment["data"])
        if version in npm.get(name, {}):
            log(f"npm duplicate upload of {name}@{version}")
            return self.reply(403, {"error": f"You cannot publish over the previously published versions: {version}."})
        kind = fault(name)
        if kind == "refuse":
            log(f"npm refused {name}@{version} (injected)")
            return self.reply(500, {"error": "injected refusal"})
        npm.setdefault(name, {})[version] = {
            "tarball": tarball,
            "at": time.time(),
            "file": f"{name.split('/')[-1]}-{version}.tgz",
        }
        log(f"npm accepted {name}@{version} sha256={hashlib.sha256(tarball).hexdigest()}")
        if kind == "lose":
            log(f"npm lost the reply for {name}@{version} (injected)")
            return self.reply(500, {"error": "injected lost reply"})
        return self.reply(201, {"ok": True})

    # crates --------------------------------------------------------------
    def crates_get(self, path):
        if path == "index/config.json":
            return self.reply(200, {"dl": f"{self.base()}/crates/dl", "api": f"{self.base()}/crates"})
        if path.startswith("index/"):
            name = path.rsplit("/", 1)[-1]
            lines = [json.dumps(r["entry"]) for r in crates.get(name, {}).values() if listed(r)]
            if not lines:
                return self.reply(404, b"", "text/plain")
            return self.reply(200, ("\n".join(lines) + "\n").encode(), "text/plain")
        if path.startswith("dl/"):
            _, name, version, _ = path.split("/", 3)
            record = crates.get(name.lower(), {}).get(version)
            if not record:
                return self.reply(404, b"", "text/plain")
            data = record["crate"]
            if name in TAMPER:
                data = data + b"tampered"
            return self.reply(200, data, "application/x-tar")
        return self.reply(404, b"", "text/plain")

    def crates_put(self):
        raw = self.body()
        (meta_len,) = struct.unpack("<I", raw[:4])
        meta = json.loads(raw[4 : 4 + meta_len])
        (crate_len,) = struct.unpack("<I", raw[4 + meta_len : 8 + meta_len])
        crate = raw[8 + meta_len : 8 + meta_len + crate_len]
        name, version = meta["name"], meta["vers"]
        if version in crates.get(name.lower(), {}):
            log(f"crates duplicate upload of {name} {version}")
            return self.reply(400, {"errors": [{"detail": f"crate version `{version}` is already uploaded"}]})
        kind = fault(name)
        if kind == "refuse":
            log(f"crates refused {name} {version} (injected)")
            return self.reply(500, {"errors": [{"detail": "injected refusal"}]})
        deps = []
        for d in meta.get("deps", []):
            dep = {
                "name": d.get("explicit_name_in_toml") or d["name"],
                "req": d["version_req"],
                "features": d.get("features", []),
                "optional": d.get("optional", False),
                "default_features": d.get("default_features", True),
                "target": d.get("target"),
                "kind": d.get("kind", "normal"),
            }
            if d.get("explicit_name_in_toml"):
                dep["package"] = d["name"]
            registry = d.get("registry")
            if registry and self.headers["Host"] not in registry:
                dep["registry"] = registry
            deps.append(dep)
        entry = {
            "name": name,
            "vers": version,
            "deps": deps,
            "cksum": hashlib.sha256(crate).hexdigest(),
            "features": meta.get("features", {}),
            "yanked": False,
        }
        crates.setdefault(name.lower(), {})[version] = {"crate": crate, "at": time.time(), "entry": entry}
        log(f"crates accepted {name} {version} sha256={entry['cksum']}")
        if kind == "lose":
            log(f"crates lost the reply for {name} {version} (injected)")
            return self.reply(500, {"errors": [{"detail": "injected lost reply"}]})
        return self.reply(200, {"warnings": {"invalid_categories": [], "invalid_badges": [], "other": []}})

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path.startswith("/npm/"):
            return self.npm_get(path[len("/npm/") :])
        if path.startswith("/crates/"):
            return self.crates_get(path[len("/crates/") :])
        return self.reply(404, {"error": "not found"})

    def do_PUT(self):
        path = self.path.split("?", 1)[0]
        if path.startswith("/npm/"):
            return self.npm_put(path[len("/npm/") :])
        if path == "/crates/api/v1/crates/new":
            return self.crates_put()
        return self.reply(404, {"error": "not found"})


log(f"fixture registry on port {args.port}, listing delay {args.delay}s, tarball delay {args.tarball_delay}s, hide from curl {args.hide_from_curl}, lose={sorted(LOSE)} refuse={sorted(REFUSE)} tamper={sorted(TAMPER)}")
ThreadingHTTPServer(("127.0.0.1", args.port), Handler).serve_forever()
