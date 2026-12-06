"""Read individual members out of ROADWork's multi-part (spanned) videos_compressed.z01..z07+.zip
over HTTP range requests, without downloading ~80 GB. Python's zipfile refuses spanned archives,
so this parses the ZIP64 central directory by hand."""
import struct, zlib, requests, functools

import os
# CMU KiltHub (figshare) file ids for videos_compressed.z01..z07 + .zip (from api.figshare.com/v2/articles/26093197).
# The HuggingFace mirror works too but rate-limits anonymous IPs (HTTP 429); set ROADWORK_MIRROR=hf to use it.
_FIG = [47307295, 47307328, 47307445, 47307724, 47308939, 47309578, 47309803, 47309857]
_HF = "https://huggingface.co/datasets/anuragxel/roadwork-dataset/resolve/main/videos_compressed"
if os.environ.get("ROADWORK_MIRROR") == "hf":
    PARTS = [f"{_HF}.z{i:02d}" for i in range(1, 8)] + [f"{_HF}.zip"]
else:
    PARTS = [f"https://ndownloader.figshare.com/files/{i}" for i in _FIG]
S = requests.Session()

@functools.lru_cache(None)
def part_size(i):
    # S3 presigned redirects only sign GET, so probe the size with a 1-byte ranged GET.
    r = S.get(PARTS[i], headers={"Range": "bytes=0-0"}, allow_redirects=True, timeout=60); r.raise_for_status()
    return int(r.headers["Content-Range"].rsplit("/", 1)[1])

def get(i, start, n):
    for attempt in range(5):
        try:
            return _get(i, start, n)
        except Exception:
            if attempt == 4: raise
            import time; time.sleep(2 * (attempt + 1))

def _get(i, start, n):
    r = S.get(PARTS[i], headers={"Range": f"bytes={start}-{start+n-1}"}, allow_redirects=True, timeout=120)
    r.raise_for_status(); assert r.status_code == 206, r.status_code
    return r.content

def read_span(disk, off, n):
    out = b""
    while n > 0:
        sz = part_size(disk)
        take = min(n, sz - off)
        if take <= 0:
            disk, off = disk + 1, off - sz; continue
        out += get(disk, off, take); n -= take; disk, off = disk + 1, 0
    return out

def central_directory():
    last = len(PARTS) - 1; sz = part_size(last)
    tail = get(last, max(0, sz - 65536 - 22), min(sz, 65536 + 22))
    e = tail.rfind(b"PK\x05\x06")
    (_, disk_no, cd_disk, n_this, n_tot, cd_size, cd_off, _) = struct.unpack("<IHHHHIIH", tail[e:e+22])
    if cd_off == 0xFFFFFFFF or n_tot == 0xFFFF or cd_disk == 0xFFFF:
        l = tail.rfind(b"PK\x06\x07")
        _, z64disk, z64off, _ = struct.unpack("<IIQI", tail[l:l+20])
        rec = read_span(z64disk, z64off, 56)
        (_, _, _, _, disk_no, cd_disk, n_this, n_tot, cd_size, cd_off) = struct.unpack("<IQHHIIQQQQ", rec)
    cd = read_span(cd_disk, cd_off, cd_size)
    entries, p = [], 0
    while p < len(cd) and cd[p:p+4] == b"PK\x01\x02":
        (_, _, _, flag, method, _, _, crc, csize, usize, nlen, xlen, clen, dstart, _, _, lho) = struct.unpack("<IHHHHHHIIIHHHHHII", cd[p:p+46])
        name = cd[p+46:p+46+nlen].decode("utf-8", "replace")
        extra = cd[p+46+nlen:p+46+nlen+xlen]
        q = 0
        while q < len(extra):
            hid, hl = struct.unpack("<HH", extra[q:q+4]); body = extra[q+4:q+4+hl]
            if hid == 1:
                vals = list(struct.unpack("<" + "Q" * (len(body) // 8), body[: (len(body)//8)*8]))
                if usize == 0xFFFFFFFF: usize = vals.pop(0)
                if csize == 0xFFFFFFFF: csize = vals.pop(0)
                if lho == 0xFFFFFFFF: lho = vals.pop(0)
                if dstart == 0xFFFF and len(body) % 8 == 4: dstart = struct.unpack("<I", body[-4:])[0]
            q += 4 + hl
        entries.append(dict(name=name, method=method, csize=csize, usize=usize, disk=dstart, off=lho, crc=crc))
        p += 46 + nlen + xlen + clen
    return entries

def extract(entry, dest):
    hdr = read_span(entry["disk"], entry["off"], 30)
    assert hdr[:4] == b"PK\x03\x04", hdr[:4]
    nlen, xlen = struct.unpack("<HH", hdr[26:30])
    # data starts after local header; may roll into next part
    disk, off = entry["disk"], entry["off"] + 30 + nlen + xlen
    while off >= part_size(disk):
        off -= part_size(disk); disk += 1
    data = read_span(disk, off, entry["csize"])
    if entry["method"] == 8: data = zlib.decompress(data, -15)
    elif entry["method"] != 0: raise ValueError(f"method {entry['method']}")
    assert zlib.crc32(data) & 0xFFFFFFFF == entry["crc"], "CRC mismatch"
    with open(dest, "wb") as fh: fh.write(data)
    return len(data)

if __name__ == "__main__":
    es = central_directory()
    print(len(es))
    for e in es[:10]: print(e)
