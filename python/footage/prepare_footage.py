"""Download the evaluation clips from CMU ROADWork (ODC-By 1.0) and prepare them for the simulator.

Pulls only the ~11 needed 30-s snippets (~300 MB of ranged reads) out of the 80 GB multi-part
videos_compressed archive on CMU KiltHub, then transcodes each to 960x540 @ 30 fps H.264 (what the
simulator scales down to its live-view size). Writes footage/clips/cNN.mp4 + footage/playlist.roadwork.json
(the demo playlist.json stays the synthetic scene).

  python footage/prepare_footage.py            # uses ground_truth.json's clip list
  python footage/prepare_footage.py --keep-raw # also keep the original 1920x1080 HEVC files
"""
import argparse, json, os, shutil, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import splitzip

def ffmpeg_exe():
    exe = shutil.which("ffmpeg")
    if exe: return exe
    try:
        import imageio_ffmpeg
        return imageio_ffmpeg.get_ffmpeg_exe()
    except ImportError:
        sys.exit("Need ffmpeg: `brew install ffmpeg` or `pip install imageio-ffmpeg`")

ap = argparse.ArgumentParser()
ap.add_argument("--keep-raw", action="store_true")
ap.add_argument("--force", action="store_true")
a = ap.parse_args()
gt = json.load(open(os.path.join(HERE, "ground_truth.json")))
os.makedirs(os.path.join(HERE, "clips"), exist_ok=True); os.makedirs(os.path.join(HERE, "raw"), exist_ok=True)
want = {v["file"]: c for c, v in gt["clips"].items()}
need = [c for c in gt["clips"] if a.force or not os.path.exists(os.path.join(HERE, "clips", f"{c}.mp4"))]
if need:
    print("reading archive index from CMU KiltHub ...")
    idx = {e["name"].split("/")[-1]: e for e in splitzip.central_directory()}
ff = ffmpeg_exe()
for c in need:
    fn = gt["clips"][c]["file"]; raw = os.path.join(HERE, "raw", fn)
    if not os.path.exists(raw):
        print(f"{c}: downloading {fn} ..."); splitzip.extract(idx[fn], raw)
    out = os.path.join(HERE, "clips", f"{c}.mp4")
    subprocess.run([ff, "-v", "error", "-y", "-i", raw, "-vf", "scale=960:540", "-r", "30", "-an",
                    "-c:v", "libx264", "-preset", "veryfast", "-crf", "26", "-pix_fmt", "yuv420p", out], check=True)
    print(f"{c}: -> {out} ({os.path.getsize(out)//1024} KB)")
    if not a.keep_raw: os.remove(raw)
playlist = {"note": "ROADWork clips. Pass --playlist footage/playlist.roadwork.json. The demo playlist.json stays synthetic.",
            "clips": [{"id": c, "file": f"clips/{c}.mp4", "scene": "file", "duration_s": 30, "gps": gt["clips"][c].get("gps")} for c in gt["clips"]]}
json.dump(playlist, open(os.path.join(HERE, "playlist.roadwork.json"), "w"), indent=1)
print("playlist.roadwork.json written:", len(playlist["clips"]), "clips")
