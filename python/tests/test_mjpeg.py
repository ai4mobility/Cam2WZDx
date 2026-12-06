"""MJPEG parser: the same framing variants a Novatek live view may produce."""
import cv2
import numpy as np
import pytest

from sim.mjpeg import PyParser


def jpeg(seed):
    rng = np.random.default_rng(seed)
    img = (rng.random((40, 60, 3)) * 255).astype(np.uint8)
    return cv2.imencode(".jpg", img)[1].tobytes()


FRAMES = [jpeg(i) for i in range(4)]


def stream(variant):
    out = b"HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=arflebarfle\r\n\r\n" if variant == "with_http" else b""
    for f in FRAMES:
        if variant in ("crlf_len", "with_http"):
            out += b"--arflebarfle\r\nContent-Type: image/jpeg\r\nContent-Length: %d\r\n\r\n" % len(f) + f + b"\r\n"
        elif variant == "lf_len_lower":
            out += b"--arflebarfle\ncontent-type: image/jpeg\ncontent-length: %d\n\n" % len(f) + f + b"\n"
        elif variant == "no_len":
            out += b"--myboundary\r\nContent-Type: image/jpeg\r\n\r\n" + f + b"\r\n"
        elif variant == "garbage_between":
            out += b"\x00\xff\x12junk\r\n--b\r\nContent-Type: image/jpeg\r\n\r\n" + f
    return out


@pytest.mark.parametrize("variant", ["crlf_len", "lf_len_lower", "no_len", "garbage_between", "with_http"])
@pytest.mark.parametrize("chunk", [1, 7, 4096, 10**7])
def test_variants(variant, chunk):
    got = []
    parser = PyParser(400_000, got.append)
    data = stream(variant)
    for i in range(0, len(data), chunk):
        parser.feed(data[i : i + chunk])
    assert got == FRAMES


def test_truncated_frame_is_dropped():
    got = []
    parser = PyParser(400_000, got.append)
    f = FRAMES[0]
    parser.feed(
        b"--a\r\nContent-Length: %d\r\n\r\n" % (len(f) + 10)
        + f[:-2]
        + b"XXXXXXXXXXXX"
        + b"--a\r\nContent-Length: %d\r\n\r\n" % len(FRAMES[1])
        + FRAMES[1]
    )
    assert got == [FRAMES[1]]
