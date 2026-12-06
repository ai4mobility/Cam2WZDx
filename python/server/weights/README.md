# Detector weights

The checker looks here for a fine-tuned checkpoint:

```text
python/server/weights/roadwork_yolo11.pt
```

Or set `WZ_WEIGHTS` to an absolute path.

The reference training run produced a YOLO11n checkpoint fine-tuned on the CMU
ROADWork dataset (about 26 MB). That file is not in git. Do not commit it.

Ways to supply it:

- Copy the file to the path above.
- Git LFS, if you later choose to track it: `git lfs track "python/server/weights/*.pt"`
  and commit the pointer, not a plain 26 MB blob.
- Attach it to a GitHub release and download it into this directory.

If the file is missing, the server does **not** download YOLO by default. It uses
the color heuristic (`WZ_BACKEND=heuristic`, also the default when this file is
absent) so the laptop demo still returns a verdict.

To force the YOLO path:

```sh
pip install -r python/requirements-ml.txt
WZ_BACKEND=roadwork uvicorn server.app:app --host 0.0.0.0 --port 8000
```

With `WZ_BACKEND=roadwork` and no checkpoint here, Ultralytics loads stock
`yolo11n.pt` (COCO). That is only a load-path fallback. COCO classes are not the
ROADWork work-zone classes, so do not treat those verdicts as a work-zone model.
`/health` reports `weights_source` as `custom`, `yolo11n`, or `heuristic`.

Retrain (needs the ROADWork annotations archive and the ML extras):

```sh
python detector/train/prep_roadwork_yolo.py --ann <annotations dir>
python detector/train/train.py --device mps --model yolo11n.pt
```

`train.py` copies the best checkpoint to this directory.

Ultralytics YOLO is AGPL-3.0. It stays on the server. The Android app does not
bundle it.
