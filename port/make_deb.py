#!/usr/bin/env python3
"""Build a rootful .deb containing a pre-signed Signal.app (no dpkg needed on Windows).

usage: make_deb.py <signed Signal.app> <version> <out.deb>
Layout comes from port/deb; the app is copied to Applications/Signal.app.
"""
import io, os, shutil, sys, tarfile, time, gzip

HERE = os.path.dirname(os.path.abspath(__file__))
DEB = os.path.join(HERE, "deb")


def add_tree(tar, src, prefix=""):
    for root, dirs, files in os.walk(src):
        if root == src:
            dirs[:] = [d for d in dirs if d != "DEBIAN"]
        dirs.sort()
        rel = os.path.relpath(root, src)
        base = prefix if rel == "." else os.path.join(prefix, rel.replace("\\", "/"))
        if base:
            ti = tar.gettarinfo(root, arcname=base)
            ti.mode = 0o755
            ti.uid = ti.gid = 0
            ti.uname = "root"; ti.gname = "wheel"
            tar.addfile(ti)
        for name in sorted(files):
            p = os.path.join(root, name)
            arc = os.path.join(base, name).replace("\\", "/")
            ti = tar.gettarinfo(p, arcname=arc)
            ti.uid = ti.gid = 0
            ti.uname = "root"; ti.gname = "wheel"
            ti.mtime = int(time.time())
            mode = os.stat(p).st_mode
            ti.mode = 0o755 if (mode & 0o111) else 0o644
            if name in ("postinst", "prerm", "postrm", "preinst"):
                ti.mode = 0o755
            with open(p, "rb") as f:
                tar.addfile(ti, f)


def tar_gz(src, prefix="", skip=()):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w", format=tarfile.GNU_FORMAT) as tar:
        for root, dirs, files in os.walk(os.path.join(src, prefix) if prefix else src):
            relbase = os.path.relpath(root, src)
            if relbase.split(os.sep)[0] in skip:
                dirs[:] = []
                continue
            tar.add(root, arcname=relbase, recursive=False, filter=lambda ti: _norm(ti))
            for name in sorted(files):
                p = os.path.join(root, name)
                arc = os.path.relpath(p, src)
                ti = tar.gettarinfo(p, arcname=arc)
                ti.uid = ti.gid = 0; ti.uname = "root"; ti.gname = "wheel"
                ti.mode = 0o755 if (os.stat(p).st_mode & 0o111) else 0o644
                if name in ("postinst", "prerm", "postrm", "preinst", "control"):
                    ti.mode = 0o755 if name != "control" else 0o644
                with open(p, "rb") as f:
                    tar.addfile(ti, f)
    return gzip.compress(buf.getvalue(), 9)


def _norm(ti):
    ti.uid = ti.gid = 0; ti.uname = "root"; ti.gname = "wheel"
    if ti.isdir():
        ti.mode = 0o755
    return ti


def ar_member(name, data):
    # fields: name(16) mtime(12) uid(6) gid(6) mode(8) size(10) magic(2)
    hdr = "{:<16}{:<12}{:<6}{:<6}{:<8}{:<10}`\n".format(
        name, int(time.time()), 0, 0, "100644", len(data))
    return hdr.encode() + data + (b"\n" if len(data) % 2 else b"")


def main():
    app, version, out = sys.argv[1], sys.argv[2], sys.argv[3]
    stage = os.path.join(os.path.dirname(out), "_debstage")
    shutil.rmtree(stage, ignore_errors=True)
    shutil.copytree(app, os.path.join(stage, "Applications", "Signal.app"), symlinks=True)
    for t in ("DEBIAN", "usr", "Library"):
        shutil.copytree(os.path.join(DEB, t), os.path.join(stage, t), symlinks=True)
        # PORT: a Windows checkout can hold these as CRLF (core.autocrlf, or a clone made
        # before .gitattributes existed). dpkg then fails with "unable to execute ...
        # postinst: No such file or directory" because the interpreter is "/bin/sh\r".
        for root, _, files in os.walk(os.path.join(stage, t)):
            for name in files:
                p = os.path.join(root, name)
                raw = open(p, "rb").read()
                if b"\0" not in raw and b"\r\n" in raw:
                    open(p, "wb").write(raw.replace(b"\r\n", b"\n"))
    ctl = os.path.join(stage, "DEBIAN", "control")
    with open(ctl) as f:
        text = f.read().replace("Version: 7.96.0-1", "Version: %s-1" % version)
    with open(ctl, "w", newline="\n") as f:
        f.write(text)
    control_tar = tar_gz(os.path.join(stage, "DEBIAN"), prefix="")
    data_buf = io.BytesIO()
    with tarfile.open(fileobj=data_buf, mode="w", format=tarfile.GNU_FORMAT) as tar:
        add_tree(tar, stage, "")
        # drop DEBIAN from data payload
    data_tar = gzip.compress(data_buf.getvalue(), 9)
    with open(out, "wb") as f:
        f.write(b"!<arch>\n")
        f.write(ar_member("debian-binary", b"2.0\n"))
        f.write(ar_member("control.tar.gz", control_tar))
        f.write(ar_member("data.tar.gz", data_tar))
    shutil.rmtree(stage, ignore_errors=True)
    print("wrote %s (%.1f MB)" % (out, os.path.getsize(out) / 1e6))


if __name__ == "__main__":
    main()