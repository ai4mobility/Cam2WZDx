"""Build a short highway work-zone clip from CMU ROADWork still images (ODC-By 1.0).

ROADWork's video archive has no highway drive with a work zone, but its annotated images do: these
five frames come from one drive past a barrier-separated work zone in Pittsburgh, 1 to 2 seconds
apart. All five are in ROADWork's validation split, so the detector was not trained on them (other
frames of the same drive are in its training split). The script reads only these five files out of
the 10.6 GB images.zip, then writes footage/clips/hw01.mp4, which holds each frame until the next
one is due.

  pip install remotezip
  python footage/prepare_highway.py
  python sim/dashcam_sim.py --video footage/clips/hw01.mp4 --loop
"""
import os, shutil, subprocess, sys
from remotezip import RemoteZip

HERE = os.path.dirname(os.path.abspath(__file__))
URL = os.environ.get("ROADWORK_IMAGES_ZIP", "https://ndownloader.figshare.com/files/47217577")
DRIVE = "pittsburgh_ac7073903cec4d839725cac61b976eb6_000001_"
FRAMES = [960, 1020, 1080, 1110, 1170]          # frame numbers; the source video is taken as 30 frames a second
TAIL_S = 2.0                                    # how long to hold the last frame


def ffmpeg_exe():
    exe = shutil.which("ffmpeg")
    if exe:
        return exe
    try:
        import imageio_ffmpeg
        return imageio_ffmpeg.get_ffmpeg_exe()
    except ImportError:
        sys.exit("Need ffmpeg: `brew install ffmpeg` or `pip install imageio-ffmpeg`")


def main():
    raw = os.path.join(HERE, "raw"); os.makedirs(raw, exist_ok=True)
    os.makedirs(os.path.join(HERE, "clips"), exist_ok=True)
    names = [f"{DRIVE}{n:05d}.jpg" for n in FRAMES]
    with RemoteZip(URL) as z:
        for n in names:
            dst = os.path.join(raw, n)
            if not os.path.exists(dst):
                print("downloading", n)
                with open(dst, "wb") as fh:
                    fh.write(z.read("images/" + n))
    lst = os.path.join(raw, "hw01.txt")
    with open(lst, "w") as fh:
        for i, n in enumerate(names):
            hold = (FRAMES[i + 1] - FRAMES[i]) / 30.0 if i + 1 < len(FRAMES) else TAIL_S
            fh.write(f"file '{os.path.join(raw, n)}'\nduration {hold:.3f}\n")
        fh.write(f"file '{os.path.join(raw, names[-1])}'\n")
    out = os.path.join(HERE, "clips", "hw01.mp4")
    subprocess.run([ffmpeg_exe(), "-v", "error", "-y", "-f", "concat", "-safe", "0", "-i", lst,
                    "-vf", "scale=960:540,fps=30", "-an", "-c:v", "libx264", "-preset", "veryfast",
                    "-crf", "20", "-pix_fmt", "yuv420p", out], check=True)
    print("wrote", out)


if __name__ == "__main__":
    main()
