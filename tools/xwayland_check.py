#!/usr/bin/env python3
"""Cookie isolation check for the private Xwayland used by tools/verify.sh BIFROST_GPU_ICD.

Usage: xwayland_check.py DISPLAY_NUMBER XAUTHORITY_FILE

Connects only to /tmp/.X11-unix/X<DISPLAY_NUMBER>, the display the session started. It runs the X11 connection
setup with the cookie from the file (must be accepted), with no cookie (must be refused) and with a random cookie
(must be refused). Exits 0 only when all three hold.
"""
import os
import socket
import struct
import sys


def read_cookie(path, number):
    """Return the MIT-MAGIC-COOKIE-1 value stored for display `number` in an Xauthority file, or None."""
    with open(path, "rb") as f:
        data = f.read()
    found = None
    i = 0
    while i + 2 <= len(data):
        i += 2  # address family
        fields = []
        for _ in range(4):  # address, display number, auth name, auth data
            if i + 2 > len(data):
                return found
            (n,) = struct.unpack_from(">H", data, i)
            i += 2
            fields.append(data[i:i + n])
            i += n
        _addr, display, name, value = fields
        if display == str(number).encode() and name == b"MIT-MAGIC-COOKIE-1":
            found = value
    return found


def setup_status(sock_path, name, value):
    """Run the X11 connection setup. Return the reply's first byte: 1 accepted, 0 refused, 2 needs more auth."""
    def pad(b):
        return b + b"\0" * (-len(b) % 4)

    # Byte order 'l' (little endian), protocol 11.0, auth name and data lengths.
    request = struct.pack("<BxHHHHxx", 0x6C, 11, 0, len(name), len(value)) + pad(name) + pad(value)
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        s.settimeout(10)
        s.connect(sock_path)
        s.sendall(request)
        reply = s.recv(1)
        return reply[0] if reply else -1
    finally:
        s.close()


def main():
    if len(sys.argv) != 3:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    number, auth_path = sys.argv[1], sys.argv[2]
    if not number.isdigit():
        print(f"display number must be numeric, got '{number}'", file=sys.stderr)
        return 2
    sock_path = f"/tmp/.X11-unix/X{number}"
    if not os.path.exists(sock_path):
        print(f"no socket {sock_path}", file=sys.stderr)
        return 1
    cookie = read_cookie(auth_path, number)
    if cookie is None:
        print(f"no MIT-MAGIC-COOKIE-1 entry for display {number} in {auth_path}", file=sys.stderr)
        return 1

    checks = [
        ("right cookie", b"MIT-MAGIC-COOKIE-1", cookie, True),
        ("no cookie", b"", b"", False),
        ("wrong cookie", b"MIT-MAGIC-COOKIE-1", os.urandom(len(cookie)), False),
    ]
    ok = True
    for label, name, value, want_accepted in checks:
        status = setup_status(sock_path, name, value)
        accepted = status == 1
        good = accepted == want_accepted
        ok = ok and good
        verdict = "accepted" if accepted else f"refused (reply {status})"
        print(f"xwayland cookie check: {label}: {verdict}: {'ok' if good else 'UNEXPECTED'}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
