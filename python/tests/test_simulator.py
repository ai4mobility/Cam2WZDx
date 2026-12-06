"""Fake dashcam: Novatek command replies, one live-view client, playback mode, fragile daemon."""
import socket
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

import pytest

PY_ROOT = Path(__file__).resolve().parent.parent
PY = sys.executable


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


@pytest.fixture(params=["reject", "kick"])
def sim(request):
    cp, sp = free_port(), free_port()
    proc = subprocess.Popen(
        [
            PY, "-u", str(PY_ROOT / "sim" / "dashcam_sim.py"),
            "--host", "127.0.0.1",
            "--cmd-port", str(cp),
            "--stream-port", str(sp),
            "--loop",
            "--latency-ms", "40",
            "--fps", "8",
            "--width", "320",
            "--height", "180",
            "--bw-mbps", "0",
            "--second-client", request.param,
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )
    ready = False
    for _ in range(100):
        try:
            urllib.request.urlopen(f"http://127.0.0.1:{cp}/?custom=1&cmd=3016", timeout=1)
            ready = True
            break
        except Exception:
            if proc.poll() is not None:
                break
            time.sleep(0.1)
    if not ready:
        out = proc.stdout.read().decode(errors="replace") if proc.stdout else ""
        proc.kill()
        pytest.fail(f"simulator did not start\n{out}")
    yield dict(cp=cp, sp=sp, policy=request.param, proc=proc)
    proc.terminate()
    try:
        proc.wait(5)
    except subprocess.TimeoutExpired:
        proc.kill()


def cmd(s, c, par=None):
    u = f"http://127.0.0.1:{s['cp']}/?custom=1&cmd={c}" + (f"&par={par}" if par is not None else "")
    return urllib.request.urlopen(u, timeout=5).read().decode()


def open_stream(s):
    k = socket.create_connection(("127.0.0.1", s["sp"]), timeout=5)
    k.sendall(b"GET / HTTP/1.1\r\nHost: x\r\n\r\n")
    head = b""
    while b"\r\n\r\n" not in head:
        c = k.recv(4096)
        if not c:
            break
        head += c
    code = int(head.split()[1]) if head else None
    return k, code, head


def still_streaming(k, secs=1.5):
    k.settimeout(0.5)
    got = 0
    t = time.time()
    while time.time() - t < secs:
        try:
            c = k.recv(65536)
            if not c:
                return False
            got += len(c)
        except socket.timeout:
            pass
        except OSError:
            return False
    return got > 0


def test_commands(sim):
    assert "<Cmd>3016</Cmd>" in cmd(sim, 3016) and "<Status>0</Status>" in cmd(sim, 3016)
    table = cmd(sim, 3014)
    assert table.count("<Cmd>") > 5 and "<Cmd>2001</Cmd>" in table
    listing = cmd(sim, 3015)
    assert "<ALLFile>" in listing and "<FPATH>A:\\DCIM\\Movie\\" in listing
    assert "MovieLiveViewLink" in cmd(sim, 2019)
    assert "<Status>-256</Status>" in cmd(sim, 9999)
    assert "<Status>0</Status>" in cmd(sim, 2001, 0)
    assert "<Cmd>2001</Cmd>\n<Status>0</Status>" in cmd(sim, 3014)


def test_single_client(sim):
    a, code_a, head = open_stream(sim)
    assert code_a == 200 and b"multipart/x-mixed-replace; boundary=arflebarfle" in head
    assert still_streaming(a)
    b, code_b, _ = open_stream(sim)
    if sim["policy"] == "reject":
        assert code_b == 503
        assert still_streaming(a), "first client must keep streaming"
    else:
        assert code_b == 200
        assert still_streaming(b)
        assert not still_streaming(a), "first client must be dropped"
    a.close()
    b.close()


def test_3023_kicks_and_playback_mode(sim):
    a, code, _ = open_stream(sim)
    assert code == 200 and still_streaming(a)
    assert "<Status>0</Status>" in cmd(sim, 3023)
    assert not still_streaming(a)
    cmd(sim, 3001, 2)  # playback mode stops live view
    b, code_b, _ = open_stream(sim)
    assert code_b == 503
    cmd(sim, 3001, 1)
    c, code_c, _ = open_stream(sim)
    assert code_c == 200 and still_streaming(c)
    for k in (a, b, c):
        k.close()


def test_fragile_cmd_daemon(sim):
    socks = [socket.create_connection(("127.0.0.1", sim["cp"]), timeout=3) for _ in range(6)]
    time.sleep(0.3)
    reset = 0
    for s in socks:
        try:
            s.sendall(b"GET /?custom=1&cmd=3016 HTTP/1.1\r\n\r\n")
            if s.recv(100) == b"":
                reset += 1
        except OSError:
            reset += 1
    for s in socks:
        s.close()
    assert reset >= 3
