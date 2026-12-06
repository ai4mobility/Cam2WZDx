"""Fine-tune YOLO11 on the ROADWork subset built by prep_roadwork_yolo.py.

  python detector/train/train.py --data detector/train/data_rw/data.yaml --hours 1.5 --device cpu
  # on the M2 Max:  --device mps --model yolo11s.pt --hours 2   (more data: rerun prep with --n-train 5318)
Copies the best weights to server/weights/roadwork_yolo11.pt (gitignored).
"""
import argparse, shutil
from pathlib import Path
from ultralytics import YOLO

HERE = Path(__file__).resolve().parent
ap = argparse.ArgumentParser()
ap.add_argument("--data", default=str(HERE / "data_rw" / "data.yaml"))
ap.add_argument("--model", default="yolo11n.pt")
ap.add_argument("--hours", type=float, default=1.5)
ap.add_argument("--epochs", type=int, default=40)
ap.add_argument("--imgsz", type=int, default=640)
ap.add_argument("--batch", type=int, default=16)
ap.add_argument("--device", default="cpu")
ap.add_argument("--workers", type=int, default=6)
a = ap.parse_args()
m = YOLO(a.model)
r = m.train(data=a.data, epochs=a.epochs, time=a.hours, imgsz=a.imgsz, batch=a.batch, device=a.device,
            workers=a.workers, project=str(HERE / "runs"), name="roadwork", exist_ok=True, patience=100,
            mosaic=1.0, close_mosaic=3, fliplr=0.5, plots=True, verbose=False)
best = Path(m.trainer.best)
dst = HERE.parent.parent / "server" / "weights" / "roadwork_yolo11.pt"
dst.parent.mkdir(exist_ok=True)
shutil.copy(best, dst)
print("best weights ->", dst)
