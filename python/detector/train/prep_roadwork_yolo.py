"""Build a YOLO-format training subset of CMU ROADWork (ODC-By 1.0) by range-reading images.zip
(no 10.6 GB download). Images resized to 960 px wide. Classes = ROADWork's 17 categories.
Usage: python prep_roadwork_yolo.py --ann <annotations dir> --out data_rw --n-train 3000 --n-val 600"""
import argparse, io, json, random, os, concurrent.futures as cf
from remotezip import RemoteZip
from PIL import Image

URL = os.environ.get("ROADWORK_IMAGES_ZIP", "https://ndownloader.figshare.com/files/47217577")  # CMU KiltHub; HF mirror rate-limits (429)
ap = argparse.ArgumentParser()
ap.add_argument("--ann", required=True); ap.add_argument("--out", default="data_rw")
ap.add_argument("--n-train", type=int, default=3000); ap.add_argument("--n-val", type=int, default=600)
ap.add_argument("--width", type=int, default=960); ap.add_argument("--exclude-vids", default="")
a = ap.parse_args()
excl = set(x for x in a.exclude_vids.split(",") if x)
random.seed(0)

def load(split, n):
    d = json.load(open(os.path.join(a.ann, f"instances_{split}_gps_split.json")))
    cats = sorted(d["categories"], key=lambda c: c["id"])
    anns = {}
    for an in d["annotations"]:
        anns.setdefault(an["image_id"], []).append(an)
    imgs = [i for i in d["images"] if i.get("video_info", {}).get("vid_id") not in excl]
    random.shuffle(imgs)
    return cats, [(i, anns.get(i["id"], [])) for i in imgs[:n]]

cats, tr = load("train", a.n_train)
_, va = load("val", a.n_val)
names = [c["name"] for c in cats]; cid = {c["id"]: k for k, c in enumerate(cats)}

def work(job):
    split, (img, anns) = job
    ip = f"{a.out}/images/{split}/{os.path.splitext(img['file_name'])[0]}.jpg"
    if os.path.exists(ip): return 0
    with RemoteZip(URL) as z:
        raw = z.read("images/" + img["file_name"])
    im = Image.open(io.BytesIO(raw)).convert("RGB")
    W, H = im.size; s = a.width / W
    im = im.resize((a.width, round(H * s)))
    im.save(ip, quality=90)
    with open(ip.replace("/images/", "/labels/").replace(".jpg", ".txt"), "w") as fh:
        for an in anns:
            x, y, w, h = an["bbox"]
            if w < 2 or h < 2: continue
            fh.write(f"{cid[an['category_id']]} {(x+w/2)/W:.6f} {(y+h/2)/H:.6f} {w/W:.6f} {h/H:.6f}\n")
    return 1

for s in ("train", "val"):
    os.makedirs(f"{a.out}/images/{s}", exist_ok=True); os.makedirs(f"{a.out}/labels/{s}", exist_ok=True)
jobs = [("train", x) for x in tr] + [("val", x) for x in va]
done = 0
with cf.ThreadPoolExecutor(int(os.environ.get("PREP_THREADS", "6"))) as ex:
    for f in cf.as_completed([ex.submit(work, j) for j in jobs]):
        try: done += f.result()
        except Exception as e: print("ERR", e)
        if done and done % 200 == 0: print("downloaded", done, flush=True)
open(f"{a.out}/data.yaml", "w").write(
    f"path: {os.path.abspath(a.out)}\ntrain: images/train\nval: images/val\nnames:\n" +
    "".join(f"  {k}: {n}\n" for k, n in enumerate(names)))
print("DONE", len(jobs))
