#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# The zapper on a pseudo terminal, for tests/ctl.bats: in front of it a stand-in for the show with
# one uploaded visual on air. Presses the keys given, a space at each "weiter mit einer Taste", then
# q; prints what the terminal showed.
#   tests/zapper.py <tvctl> <socket> <keys> [--no-fork]
#   --no-fork   the zapper may not start another process (RLIMIT_NPROC; not as root)
import os, pty, resource, select, signal, socket, sys, threading, time

tvctl, path, keys = sys.argv[1:4]
srv = socket.socket(socket.AF_UNIX)
srv.bind(path)
srv.listen()


def show():
    while True:
        c = srv.accept()[0]
        req = c.makefile().readline().strip()
        reply = {"status": "ok\nscene=blink ch=30 mode=hold ino=1\n", "list": "ok\n30 blink extra visual\n"}
        c.sendall(reply.get(req, "ok\n").encode())
        c.close()


pid, fd = pty.fork()
if pid == 0:
    if "--no-fork" in sys.argv:
        resource.setrlimit(resource.RLIMIT_NPROC, (1, 1))
    os.execv(tvctl, [tvctl, "remote", "-s", path, "--admin", "--no-color", "--ascii"])
threading.Thread(target=show, daemon=True).start()

seen = b""


def read_for(secs, until=None):
    global seen
    start, end = len(seen), time.monotonic() + secs
    while time.monotonic() < end and not (until and until in seen[start:]):
        if select.select([fd], [], [], 0.05)[0]:
            try:
                got = os.read(fd, 4096)
            except OSError:
                return False
            if not got:
                return False
            seen += got
    return bool(until) and until in seen[start:]


if not read_for(5, b"ZAPPER"):
    sys.exit("no picture: %r" % seen)
read_for(0.3)
prompt = b"weiter mit einer Taste "
for k in keys:
    before = len(seen)
    os.write(fd, k.encode())
    read_for(1)
    if prompt in seen[before:]:
        os.write(fd, b" ")
        read_for(0.3)
os.write(fd, b"q")
read_for(2)
try:
    os.kill(pid, signal.SIGKILL)
except ProcessLookupError:
    pass
sys.stdout.write(seen.decode(errors="replace"))
