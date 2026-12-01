"""Regenerate a Sileo/Cydia repo index from the .debs in ./debs.

Usage:  python -I make_repo.py https://<github-user>.github.io/<repo-name>
Writes Packages, Packages.gz, Packages.bz2, Release, and fills the depiction URLs.
"""
import bz2, gzip, hashlib, io, os, sys, tarfile, lzma

HERE = os.path.dirname(os.path.abspath(__file__))
BASE = (sys.argv[1] if len(sys.argv) > 1 else "https://REPLACE_ME.github.io/repo").rstrip("/")


def control_of(deb):
    f = open(deb, "rb").read()
    o = 8
    while o < len(f):
        h = f[o:o + 60]
        name, size = h[:16].strip(), int(h[48:58])
        d = f[o + 60:o + 60 + size]
        if name.startswith(b"control.tar"):
            if name.endswith(b".gz"): d = gzip.decompress(d)
            elif name.endswith(b".xz"): d = lzma.decompress(d)
            with tarfile.open(fileobj=io.BytesIO(d)) as t:
                for m in t.getmembers():
                    if m.name.lstrip("./") == "control":
                        return t.extractfile(m).read().decode()
        o += 60 + size + (size & 1)
    raise SystemExit("no control in " + deb)


def installed_size(deb):
    f = open(deb, "rb").read()
    o, total = 8, 0
    while o < len(f):
        h = f[o:o + 60]
        name, size = h[:16].strip(), int(h[48:58])
        if name.startswith(b"data.tar"):
            d = f[o + 60:o + 60 + size]
            if name.endswith(b".xz"): d = lzma.decompress(d)
            elif name.endswith(b".gz"): d = gzip.decompress(d)
            with tarfile.open(fileobj=io.BytesIO(d)) as t:
                total = sum(m.size for m in t.getmembers())
        o += 60 + size + (size & 1)
    return total // 1024


entries = []
for fn in sorted(os.listdir(os.path.join(HERE, "debs"))):
    if not fn.endswith(".deb"):
        continue
    p = os.path.join(HERE, "debs", fn)
    data = open(p, "rb").read()
    fields = {}
    for line in control_of(p).splitlines():
        if ":" in line and not line.startswith(" "):
            k, v = line.split(":", 1)
            fields[k.strip()] = v.strip()
    pkg = fields["Package"]
    fields["Depiction"] = f"{BASE}/depictions/{pkg}/"
    fields["SileoDepiction"] = f"{BASE}/depictions/{pkg}/sileo.json"
    fields["Icon"] = f"{BASE}/depictions/{pkg}/icon.png"
    fields["Filename"] = f"debs/{fn}"
    fields["Size"] = str(len(data))
    fields["Installed-Size"] = str(installed_size(p))
    fields["MD5sum"] = hashlib.md5(data).hexdigest()
    fields["SHA1"] = hashlib.sha1(data).hexdigest()
    fields["SHA256"] = hashlib.sha256(data).hexdigest()
    entries.append("\n".join(f"{k}: {v}" for k, v in fields.items()))

packages = ("\n\n".join(entries) + "\n").encode()
open(os.path.join(HERE, "Packages"), "wb").write(packages)
open(os.path.join(HERE, "Packages.gz"), "wb").write(gzip.compress(packages))
open(os.path.join(HERE, "Packages.bz2"), "wb").write(bz2.compress(packages))

release = ["Origin: Safari18 Repo", "Label: Safari18 Repo", "Suite: stable", "Version: 1.0",
           "Codename: ios", "Architectures: iphoneos-arm", "Components: main",
           "Description: Safari 18 style browser on CyberKit for iOS 13"]
for algo, key in ((hashlib.md5, "MD5Sum"), (hashlib.sha256, "SHA256")):
    release.append(key + ":")
    for fn in ("Packages", "Packages.gz", "Packages.bz2"):
        b = open(os.path.join(HERE, fn), "rb").read()
        release.append(f" {algo(b).hexdigest()} {len(b)} {fn}")
open(os.path.join(HERE, "Release"), "w", newline="\n").write("\n".join(release) + "\n")

for root, _, fs in os.walk(os.path.join(HERE, "depictions")):
    for fn in fs:
        if fn in ("sileo.json", "index.html"):
            p = os.path.join(root, fn)
            s = open(p, encoding="utf-8").read()
            s = s.replace("https://REPLACE_ME.github.io/repo", BASE)
            open(p, "w", encoding="utf-8", newline="\n").write(s)
print("repo index written for", BASE, "-", len(entries), "package(s)")
