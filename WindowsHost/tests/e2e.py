"""Plays the tablet against a running host: pairs, streams, decodes the video and touches a window.

usage: e2e.py path/to/headless.exe [--virtual]     (needs PyAV: pip install av)
"""
import re, socket, struct, subprocess, sys, threading, time, tkinter

import av

PORT = 54321
host = subprocess.Popen([sys.argv[1]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, encoding="utf-8", errors="replace")
lines = []


def follow():
    for line in host.stdout:
        lines.append(line.strip())
        print("host:", line.strip(), flush=True)


threading.Thread(target=follow, daemon=True).start()


def last(prefix):
    return next((l[len(prefix) + 1:] for l in reversed(lines) if l.startswith(prefix + " ")), None)


def check(condition, text):
    print("ok: " + text if condition else "::error::FAILED: " + "%0A".join([text, *lines[-25:]]), flush=True)
    if not condition:
        host.kill()
        sys.exit(1)


def connect():
    return socket.create_connection(("127.0.0.1", PORT), timeout=20)


def read(s, n):
    data = b""
    while len(data) < n:
        part = s.recv(n - len(data))
        if not part:
            raise EOFError
        data += part
    return data


def pair(code):
    with connect() as s:
        s.sendall(b"SSPC" + code.encode() + bytes(24) + b"\x04test")
        header = read(s, 5)
        assert header[:4] == b"SSPR", header
        if header[4]:
            return None
        token = read(s, 32)
        read(s, read(s, 1)[0])
        return token


def authenticate(token):
    s = connect()
    s.sendall(b"SSWA" + token + b"\x04test")
    return s, read(s, 5) == b"SSWR\0"


deadline = time.time() + 20
while not last("code") and time.time() < deadline:
    time.sleep(0.1)
check(last("code"), "host started")
first = next(l for l in lines if l.startswith("display"))
if "--virtual" in sys.argv:
    check("virtual=1" in first, "a virtual display is chosen first")
left, top, right, bottom = map(int, re.search(r"bounds=(-?\d+),(-?\d+),(-?\d+),(-?\d+)", first).groups())

code = last("code")
check(pair("0" * 8 if code != "0" * 8 else "1" * 8) is None, "wrong code is refused")
token = pair(code)
check(token is not None, "right code gives a token")
check(pair(code) is None, "a code works once")
time.sleep(0.3)
stale = last("code")
for _ in range(4):
    pair("0" * 8 if stale != "0" * 8 else "1" * 8)
time.sleep(0.3)
check(last("code") != stale, "five wrong codes replace the code")
s, ok = authenticate(bytes(32))
check(not ok, "wrong token is refused")
s.close()

s, ok = authenticate(token)
check(ok, "token is accepted")
s.sendall(bytes([11, 0x80 | 21, 0x80 | 44, 0x80 | 16, 0x80, 12, 19, 8]))
video, sizes, codec, config, touches = [], [], [], [], []
closed = threading.Event()


def receive():
    try:
        while True:
            kind = read(s, 1)[0]
            if kind == 6:
                size, flags, stamp = struct.unpack(">IBQ", read(s, 13))
                video.append((flags, read(s, size), time.time()))
                s.sendall(b"\x15" + struct.pack(">Q", stamp))
            elif kind == 10:
                codec.append(read(s, 1)[0])
            elif kind == 1:
                config.append(struct.unpack(">iii", read(s, 12)))
            elif kind in (5, 13):
                read(s, 8)
            else:
                print("::error::unknown message", kind)
                return
    except (OSError, EOFError):
        pass
    finally:
        closed.set()


threading.Thread(target=receive, daemon=True).start()

# A window on the streamed display that changes colour all the time and counts clicks.
root = tkinter.Tk()
root.overrideredirect(True)
root.attributes("-topmost", True)
root.geometry(f"600x400+{left + 100}+{top + 100}")
root.bind("<Button-1>", lambda e: touches.append((e.x_root, e.y_root)))
start = time.time()
x, y = (400 / (right - left), 300 / (bottom - top))


def touch(action):
    s.sendall(struct.pack("<BBffi", 2, 1, x, y, action))


def animate():
    t = time.time() - start
    root.configure(bg="#%02x%02x40" % (int(t * 200) % 256, int(t * 90) % 256))
    root.after(16, animate) if t < 10 else root.destroy()


root.after(6000, lambda: touch(0))
root.after(6100, lambda: touch(2))
animate()
root.mainloop()

check(config and codec, f"display config {config} codec {codec}")
check(len(video) > 60, f"received {len(video)} frames in 10 s")
check(video[0][0] & 1, "the first frame is a keyframe")
decoder = av.CodecContext.create("hevc" if codec[0] == 0 else "h264", "r")
frames = [f for _, data, _ in video for f in decoder.decode(av.Packet(data))] + decoder.decode(None)
check(len(frames) >= len(video) - 2, f"{len(frames)} of {len(video)} frames decode")
check((frames[-1].width, frames[-1].height) == config[-1][:2], "decoded size matches the config")
seen = {tuple(f.to_ndarray(format="rgb24")[int(y * f.height), int(x * f.width)] // 16) for f in frames[::5]}
check(len(seen) > 5, f"the picture shows the moving colours ({len(seen)} seen)")
frames[len(frames) // 2].to_image().save("e2e.png")
check(any(abs(a - left - 400) < 5 and abs(b - top - 300) < 5 for a, b in touches), f"touch arrives at the right place {touches}")

before = len(video)
s.sendall(b"\x07\x01")
time.sleep(1.5)
check(any(f & 1 for f, _, _ in video[before:]), "a keyframe comes on request while nothing moves")

other, ok = authenticate(token)
check(ok and closed.wait(5), "a second tablet takes over")
other.close()
time.sleep(1)
check(last("status") == "Waiting for a tablet", "ready for the next tablet")
host.stdin.close()
check(host.wait(10) == 0, "host exits cleanly")
print(f"::notice::{first}: {len(video)} frames, codec {codec[0]}, touch {touches}")
