#!/usr/bin/env python3
"""Carry the sigstore (cosign) signatures of OpenShift images across the air gap.

RHCOS 10 / OpenShift 5 nodes only accept images from quay.io/openshift-release-dev and registry.redhat.io
when a sigstore signature verifies. Through a mirror, the container runtime looks for the signature as the tag
<repo>:sha256-<hex>.sig IN THE MIRROR REPOSITORY. Mirroring tools that copy only the images leave those tags
behind, and pulls fail with "Source image rejected: A signature was required, but no signature exists".

  # connected side: download the signatures of every image in LIST into DIR
  python3 -I mirror/mirror-signatures.py fetch LIST DIR [--auth ~/.pull-secret.json] [--arch amd64]
  # disconnected side: push them into the mirror (same repository mapping as your IDMS)
  python3 -I mirror/mirror-signatures.py push DIR --map registry.redhat.io=<registry> \
      --map quay.io/openshift-release-dev/ocp-release=<registry>/ocp/release \
      --map quay.io/openshift-release-dev/ocp-v5.0-art-dev=<registry>/ocp/release [--ca CA.crt] [--auth FILE]

LIST: one image per line, by digest (<host>/<repo>@sha256:<hex>); '#' starts a comment.
For an image index, the signatures of the index and of its --arch child manifests are fetched
(the runtime may verify either, depending on how the image is pulled).
Signatures are copied byte for byte: manifests and blobs are digest-checked on both sides.
Python standard library only. Exit code: 0 = every signature found and pushed, 1 = some missing, 2 = error.
"""
import argparse
import hashlib
import json
import re
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

OCI = "application/vnd.oci.image.manifest.v1+json"
ACCEPT = (
    "application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, "
    f"{OCI}, application/vnd.docker.distribution.manifest.v2+json"
)


def sha(data):
    return "sha256:" + hashlib.sha256(data).hexdigest()


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


class Client:
    """Registry v2 client: anonymous, basic or bearer (from the WWW-Authenticate challenge)."""

    def __init__(self, auth_file=None, ca=None):
        auths = json.loads(Path(auth_file).expanduser().read_text()).get("auths", {}) if auth_file else {}
        self.basic = {h: a["auth"] for h, a in auths.items() if a.get("auth")}
        self.ctx = ssl.create_default_context(cafile=ca) if ca else ssl.create_default_context()
        # Private CAs often lack the keyUsage extension that Python 3.13+'s strict mode requires.
        # Chain and hostname are still verified.
        self.ctx.verify_flags &= ~ssl.VERIFY_X509_STRICT
        self.opener = urllib.request.build_opener(NoRedirect, urllib.request.HTTPSHandler(context=self.ctx))
        self.tokens = {}

    def _token(self, host, repo, challenge, push):
        params = dict(re.findall(r'(\w+)="([^"]*)"', challenge))
        scope = f"repository:{repo}:{'pull,push' if push else 'pull'}"
        q = {"scope": scope, **({"service": params["service"]} if "service" in params else {})}
        req = urllib.request.Request(params["realm"] + "?" + urllib.parse.urlencode(q))
        if host in self.basic:
            req.add_header("Authorization", "Basic " + self.basic[host])
        j = json.load(self.opener.open(req, timeout=60))
        return j.get("token") or j.get("access_token")

    def request(self, method, host, repo, path, data=None, headers=None, push=False):
        """Returns (status, headers, body). Follows redirects; credentials are sent to the registry host only."""
        url = path if path.startswith("https://") else f"https://{host}/v2/{repo}/{path}"
        key = (host, repo, push)
        for attempt in range(2):
            h = dict(headers or {})
            if key in self.tokens:
                h["Authorization"] = self.tokens[key]
            try:
                r = self.opener.open(urllib.request.Request(url, data=data, method=method, headers=h), timeout=120)
                return r.status, r.headers, r.read()
            except urllib.error.HTTPError as e:
                if e.code in (301, 302, 303, 307, 308) and method in ("GET", "HEAD"):
                    loc = urllib.parse.urljoin(url, e.headers["Location"])
                    same = urllib.parse.urlsplit(loc).netloc == host
                    h2 = {k: v for k, v in h.items() if same or k != "Authorization"}
                    r = urllib.request.urlopen(urllib.request.Request(loc, headers=h2), timeout=120, context=self.ctx)
                    return r.status, r.headers, r.read()
                if e.code == 401 and attempt == 0:
                    ch = e.headers.get("WWW-Authenticate", "")
                    if ch.lower().startswith("bearer"):
                        self.tokens[key] = "Bearer " + self._token(host, repo, ch, push)
                    elif host in self.basic:
                        self.tokens[key] = "Basic " + self.basic[host]
                    else:
                        raise
                    continue
                if e.code == 404:
                    return 404, e.headers, b""
                raise
        raise OSError(f"{host}/{repo}: authentication failed")


def parse_list(path):
    out = []
    for line in Path(path).read_text().splitlines():
        line = line.split("#", 1)[0].strip()
        if not line:
            continue
        name, _, digest = line.split()[0].partition("@")
        if not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
            sys.exit(f"{line}: needs a digest (<host>/<repo>@sha256:...)")
        host, repo = name.split("/", 1)
        out.append((host, repo.rsplit(":", 1)[0] if ":" in repo.rsplit("/", 1)[-1] else repo, digest))
    return list(dict.fromkeys(out))


def fetch(a):
    c, out = Client(a.auth), Path(a.dir)
    (out / "blobs").mkdir(parents=True, exist_ok=True)
    index, missing = [], 0
    for host, repo, top in parse_list(a.list):
        st, _, body = c.request("GET", host, repo, f"manifests/{top}", headers={"Accept": ACCEPT})
        if st == 404 or sha(body) != top:
            print(f"{host}/{repo}@{top[:19]}: image not found or digest mismatch", flush=True)
            missing += 1
            continue
        digests = [top] + [m["digest"] for m in json.loads(body).get("manifests", [])
                           if a.arch == "all" or m.get("platform", {}).get("architecture") == a.arch]
        for d in digests:
            tag = d.replace(":", "-") + ".sig"
            st, _, man = c.request("GET", host, repo, f"manifests/{tag}", headers={"Accept": OCI})
            if st == 404:
                print(f"{host}/{repo}:{tag[:26]}...: no signature at the source", flush=True)
                missing += 1
                continue
            m = json.loads(man)
            for b in [m["config"]] + m["layers"]:
                p = out / "blobs" / b["digest"].replace(":", "-")
                if not p.exists():
                    _, _, data = c.request("GET", host, repo, f"blobs/{b['digest']}")
                    if sha(data) != b["digest"]:
                        raise OSError(f"{host}/{repo} blob {b['digest']} failed the digest check")
                    p.write_bytes(data)
            mp = out / "manifests" / host / repo / tag
            mp.parent.mkdir(parents=True, exist_ok=True)
            mp.write_bytes(man)
            index.append({"host": host, "repo": repo, "tag": tag, "digest": sha(man),
                          "mediaType": m.get("mediaType", OCI), "blobs": [b["digest"] for b in [m["config"]] + m["layers"]]})
    (out / "signatures.json").write_text(json.dumps(index, indent=1) + "\n")
    print(f"fetched {len(index)} signatures into {out}; missing {missing}", flush=True)
    return 0 if index and not missing else 1


def push(a):
    maps = sorted((m.split("=", 1) for m in a.map), key=lambda kv: -len(kv[0]))
    c, src = Client(a.auth, a.ca), Path(a.dir)
    entries = json.loads((src / "signatures.json").read_text())
    done = unmapped = 0
    for e in entries:
        ref = f"{e['host']}/{e['repo']}"
        dst = next((d + ref[len(s):] for s, d in maps if ref == s or ref.startswith(s + "/")), None)
        if not dst:
            print(f"{ref}: no --map rule, skipped", flush=True)
            unmapped += 1
            continue
        host, repo = dst.split("/", 1)
        for bd in e["blobs"]:
            if c.request("HEAD", host, repo, f"blobs/{bd}", push=True)[0] == 200:
                continue
            data = (src / "blobs" / bd.replace(":", "-")).read_bytes()
            if sha(data) != bd:
                raise OSError(f"{bd}: file on disk failed the digest check")
            _, h, _ = c.request("POST", host, repo, "blobs/uploads/", data=b"", push=True)
            loc = urllib.parse.urljoin(f"https://{host}/", h["Location"])
            loc += ("&" if "?" in loc else "?") + "digest=" + bd
            c.request("PUT", host, repo, loc, data=data, headers={"Content-Type": "application/octet-stream"}, push=True)
        man = (src / "manifests" / e["host"] / e["repo"] / e["tag"]).read_bytes()
        _, h, _ = c.request("PUT", host, repo, f"manifests/{e['tag']}", data=man, headers={"Content-Type": e["mediaType"]}, push=True)
        got = h.get("Docker-Content-Digest")
        if got and got != e["digest"]:
            raise OSError(f"{dst}:{e['tag']}: registry stored {got}, expected {e['digest']}")
        done += 1
    print(f"pushed {done}/{len(entries)} signatures; without a --map rule: {unmapped}", flush=True)
    return 0 if done == len(entries) else 1


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    f = sub.add_parser("fetch", help="connected side: download signatures into a directory")
    f.add_argument("list")
    f.add_argument("dir")
    f.add_argument("--auth", help="pull secret / auth.json with credentials for the source registries")
    f.add_argument("--arch", default="amd64", help="child manifests of an index to include (or 'all')")
    p = sub.add_parser("push", help="disconnected side: push a fetched directory into the mirror")
    p.add_argument("dir")
    p.add_argument("--map", action="append", required=True, help="SOURCE-PREFIX=MIRROR-PREFIX, as in your IDMS")
    p.add_argument("--ca", help="CA bundle for the mirror registry")
    p.add_argument("--auth", help="auth.json with credentials for the mirror (if it needs any)")
    a = ap.parse_args()
    try:
        sys.exit(fetch(a) if a.cmd == "fetch" else push(a))
    except (OSError, urllib.error.URLError, KeyError, ValueError) as e:
        print(f"error: {e}", file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main()
