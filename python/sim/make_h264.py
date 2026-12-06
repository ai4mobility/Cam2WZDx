#!/usr/bin/env python3
"""Make the H.264 file that the simulator's RTSP server plays.

Needs the ffmpeg program (Mac: brew install ffmpeg). Two inputs:

  python python/sim/make_h264.py --scene cones --out python/sim/data/cones.h264
  python python/sim/make_h264.py --video some_dashcam_clip.mp4 --out my_clip.h264

Settings match a dashcam's low-resolution live view: 640x360, 15 frames a second,
a key frame every second, no B-frames, one slice per picture.
"""
from __future__ import annotations

import argparse
import shutil
import subprocess
import sys
from pathlib import Path

try:
    from synthetic import render_scene
except ImportError:
    from sim.synthetic import render_scene

X264 = ["-c:v", "libx264", "-profile:v", "baseline", "-pix_fmt", "yuv420p", "-bf", "0", "-crf", "20",
        "-x264-params", "keyint=15:min-keyint=15:scenecut=0:slices=1:repeat-headers=1", "-f", "h264"]


def main(argv=None) -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--scene", default="cones", choices=["cones", "cones-only", "empty"])
    p.add_argument("--video", default=None, help="encode this video file instead of a drawn scene")
    p.add_argument("--out", required=True)
    p.add_argument("--seconds", type=float, default=4.0)
    p.add_argument("--width", type=int, default=640)
    p.add_argument("--height", type=int, default=360)
    p.add_argument("--fps", type=int, default=15)
    a = p.parse_args(argv)
    if not shutil.which("ffmpeg"):
        print("ffmpeg not found. Install it (Mac: brew install ffmpeg).", file=sys.stderr)
        return 2
    Path(a.out).parent.mkdir(parents=True, exist_ok=True)
    if a.video:
        cmd = ["ffmpeg", "-y", "-loglevel", "error", "-i", a.video, "-t", str(a.seconds), "-an",
               "-vf", f"scale={a.width}:{a.height},fps={a.fps}", *X264, a.out]
        subprocess.run(cmd, check=True)
    else:
        cmd = ["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "bgr24",
               "-s", f"{a.width}x{a.height}", "-r", str(a.fps), "-i", "-", *X264, a.out]
        proc = subprocess.Popen(cmd, stdin=subprocess.PIPE)
        assert proc.stdin is not None
        for k in range(int(a.seconds * a.fps)):
            proc.stdin.write(render_scene(a.scene, a.width, a.height, k / a.fps).tobytes())
        proc.stdin.close()
        if proc.wait() != 0:
            return 1
    print(f"wrote {a.out} ({Path(a.out).stat().st_size / 1024:.0f} KB)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
