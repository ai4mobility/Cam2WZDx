# Cam2WZDx

Advisory research prototype for a University of South Florida transportation
project (FHWA Great American Digital Corridor). A driver's Android phone talks
to a consumer Wi-Fi dashcam. When GPS enters a work-zone geofence from the
[FDOT WZDx feed](https://api.depot.fdot.gov/wzdx-latest), the phone grabs about
ten frames, a checker looks for work-zone activity and workers, and the verdict
is published in **our** WZDx feed. We cannot write to FDOT's feed.

This system never touches vehicle controls. A verdict is a visual check for
research, not a driving instruction.

```
 phone (Flutter, Android 10+)
   GPS or a replay route
   geofence from FDOT WZDx, or the bundled sample
        |  Wi-Fi (dashcam)          cellular, or a queue if that Wi-Fi has no route
        v                           v
 fake or real Novatek dashcam      checker (FastAPI)
   :8080 command API                 POST /verify
   :8192 MJPEG live view             GET  /feed/wzdx   our verification feed
```

## Layout

| Path | What |
|---|---|
| `python/sim/` | Fake dashcam. Novatek-style HTTP plus one-client MJPEG. `SOURCES.md` says what is copied from public notes and what is guessed. |
| `python/server/` | Checker. `POST /frames`, `POST /verify`, `GET /feed/wzdx`. |
| `python/footage/` | Demo playlist (drawn scene). `prepare_footage.py` downloads CMU ROADWork clips. |
| `python/detector/train/` | Optional ROADWork fine-tune. Weights are not in git. |
| `python/server/weights/README.md` | Where to put `roadwork_yolo11.pt`. |
| `app/` | Flutter phone app. Android is the target. The iOS runner is only a starting point. |
| `samples/` | The same sample geofence and replay route the app bundles. |

## Laptop demo (macOS, Apple Silicon)

Tested in CI on Ubuntu. The steps below are the Mac walkthrough: two Python
processes on the Mac, the app in the Android Studio emulator. The emulator
reaches the Mac as `10.0.2.2`.

You need Python 3.11+ (`brew install python@3.12` if `python3` is older),
Flutter stable, and an Android emulator (API 29 or newer).

```zsh
git clone https://github.com/ai4mobility/Cam2WZDx.git
cd Cam2WZDx
python3 -m venv .venv && source .venv/bin/activate
pip install -U pip && pip install -r python/requirements.txt
python -m pytest
```

Terminal 1, the fake dashcam. The default scene is drawn cones and a vest, so
nothing has to be downloaded. Port 8080 is the command API (a real Viofo uses
80). Port 8192 is the live view.

```zsh
source .venv/bin/activate
python python/sim/dashcam_sim.py --host 0.0.0.0 --cmd-port 8080 --stream-port 8192 --loop
```

The first time, macOS may ask to allow incoming connections for Python. Allow
it. Check from another shell:

```zsh
curl "http://127.0.0.1:8080/?custom=1&cmd=3016"    # <Status>0</Status>
curl -s http://127.0.0.1:8000/health               # after the checker is up
```

Do not leave a browser tab on `http://127.0.0.1:8192/` while the app is
capturing. The simulator, like the cameras it copies, serves one live-view
client. A second client gets HTTP 503.

Terminal 2, the checker. With no weights file this uses a small color
heuristic so the demo returns ACTIVE on the drawn cones. It does not download
PyTorch.

```zsh
source .venv/bin/activate
cd python
uvicorn server.app:app --host 0.0.0.0 --port 8000
```

Dashboard: http://127.0.0.1:8000/
Feed: http://127.0.0.1:8000/feed/wzdx

Terminal 3, the app. Create an Android emulator in Android Studio (API 29+,
arm64 on Apple Silicon) and start it.

```zsh
cd app
flutter pub get
flutter devices
flutter run
```

The screen defaults to the emulator addresses: checker `http://10.0.2.2:8000`,
dashcam host `10.0.2.2`, command port 8080, live-view port 8192. Choose
**Replay**, then **Start monitoring**. The bundled route starts south of a
sample work zone on a northbound line near 28.06 N, 82.41 W, enters it in a
few seconds at the replay speed (25 m/s), grabs 10 frames, and shows a verdict.
On the drawn scene that verdict is **ACTIVE**, with a worker-like object,
and a feature appears in the feed. Thumbnails are the frames that were sent.
The history log keeps the last captures.

Replay is bundled as both GeoJSON and GPX (`app/assets/`). Settings can switch
which file is played. GPS mode uses the phone location instead; the emulator's
simulated location will not hit the sample zone unless you set it there, which
is why the demo uses Replay.

## What the demo is, and is not

The default pictures are drawn by `python/sim/synthetic.py`. They are not
dashcam photographs. The default checker is a color heuristic (orange blobs as
cones, a yellow blob as a worker), not the ROADWork model. `/health` reports
`backend: heuristic` and `weights_source: heuristic`.

To serve the CMU ROADWork clips (ODC-By 1.0, not included, about 300 MB of
ranged reads) and point the simulator at them:

```zsh
pip install remotezip imageio-ffmpeg   # or brew install ffmpeg
python python/footage/prepare_footage.py
python python/sim/dashcam_sim.py --playlist python/footage/playlist.roadwork.json --loop
```

To run YOLO instead of the heuristic, see `python/server/weights/README.md`.
Short version: put `roadwork_yolo11.pt` in `python/server/weights/` (or set
`WZ_WEIGHTS`) and start the checker with `WZ_BACKEND=roadwork` after
`pip install -r python/requirements-ml.txt`. On an M2 Max, `WZ_DEVICE=mps`.
If `WZ_BACKEND=roadwork` and the checkpoint is missing, the server loads stock
`yolo11n.pt`. That file is COCO-pretrained. It is a load-path fallback, not a
work-zone detector. Do not commit the `.pt` file. Git LFS or a GitHub release
asset is the way to share it.

Ultralytics YOLO is AGPL-3.0. Inference stays on the server. The app does not
bundle it. The heuristic path does not import Ultralytics.

## Real phone and a real dashcam

The debug APK from CI (`cam2wzdx-debug-apk`) installs on Android 10+
(`adb install app-debug.apk` once you have built or downloaded it). The app
allows cleartext HTTP so a lab checker on a laptop works. Do not point that
build at a network you do not trust.

Two setups:

1. **Phone and Mac on the same Wi-Fi, fake dashcam still on the Mac.** Leave
   "Bind dashcam Wi-Fi" off. In Settings, set the checker URL and the dashcam
   host to the Mac's LAN address (`ipconfig getifaddr en0`), not `10.0.2.2`.
   Replay or GPS both work. This does not exercise the dashcam access point.

2. **Real Novatek / Viofo-style camera.** The camera is its own access point,
   usually at `192.168.1.254`, command port 80, MJPEG on port 8192. That AP
   has no internet, so a phone that simply joins it cannot upload. Settings:
   dashcam host `192.168.1.254`, command port 80, live-view port 8192, adapter
   "Novatek HTTP", and **Bind dashcam Wi-Fi** with the camera SSID and
   password. Android's `WifiNetworkSpecifier` asks the user to join that
   network. Dashcam HTTP goes through a localhost proxy socket-bound to that
   Wi-Fi. Uploads are not bound to it, so they use cellular when the phone
   has it. The checker URL must be reachable from cellular (a lab machine on
   a public address, not the Mac's `192.168.x.x`). If there is no route, the
   capture is queued on disk and **Upload queue** sends it later. That queue
   is also the path for a Wi-Fi-only device: capture while joined to the
   camera, upload after leaving that network.

The first real camera check is still the one in `python/sim/SOURCES.md`:
`curl -v http://192.168.1.254:8192/ | head -c 600` and
`curl "http://192.168.1.254/?custom=1&cmd=3014"`. Paste anything that differs
into that file. RTSP is not implemented. The live view is MJPEG.

The foreground service posts a notification ("Cam2WZDx") so Android is less
likely to kill the process while the screen is off. The geofence loop itself
runs in the Flutter UI isolate. Backgrounding with the notification up is the
intended drive mode. Swiping the app away can stop that isolate even though
the service exists. This is a research prototype, not a production tracker.

## Checker API

`POST /verify` JSON body: `device_id`, `lat`, `lon`, `frames_b64` (up to 20
JPEGs), optional `source_event_id`, `road_names`, `direction`, `reset_vote`.
The 3-of-5 vote runs across the batch. One feature is upserted per device and
source event.

`POST /frames` accepts one JPEG (raw or multipart field `file`) and the
headers `X-Device-Id`, `X-Timestamp`, `X-Lat`, `X-Lon`, `X-Brief`. A GPS fix
publishes as well. `POST /gps` stores a fix the next frame can use.

Statuses are `ACTIVE`, `INACTIVE`, or `UNCERTAIN`. `ACTIVE` means at least 3
of the last 5 frames were called a work zone. The phone sends `reset_vote` so
each capture starts a fresh window.

## Verification feed

`GET /feed/wzdx` and `GET /wzdx/verification` return a WZDx **v4.2**
FeatureCollection (`feed_info` plus the deprecated `road_event_feed_info`
alias). `?status=ACTIVE` keeps only positive verifications.

Each feature uses the work-zone shape: `core_details` (`event_type`,
`data_source_id`, `road_names`, `direction`), `start_date`, `end_date`,
`vehicle_impact`, `location_method`, the four `is_*_verified` flags,
`worker_presence` (`method: camera-monitoring`), and a **MultiPoint** of the
capture location (WZDx allows MultiPoint or LineString, not a bare Point).

These parts are ours. They live under `cam2wzdx_verification` on the feature
and `cam2wzdx_feed` on the collection, and the feed's `notes` list repeats
them:

- The feature is a visual verification, not an agency work-zone inventory.
- The geometry is the capture point, not the work zone's extent.
  `is_end_position_verified` is false.
- `start_date` is the observation time, not when the work zone began.
  `is_start_date_verified` is true only when the status is ACTIVE.
- `end_date` is an assumed 30-minute freshness horizon
  (`end_date_assumed`), not an observed end.
- `vehicle_impact` is `unknown`. Lane closures are not estimated.
- Consumers should filter on `cam2wzdx_verification.status == "ACTIVE"`
  before treating a feature as confirmed activity. INACTIVE and UNCERTAIN
  are published too, so a negative check is visible.
- `worker_presence.definition` is `humans-in-right-of-way`. The model or the
  heuristic cannot tell "working" from "present". Confidence is `low` unless
  a worker was seen.

A matched FDOT event id is stored in `source_feed_event_id` and, when present,
as `related_road_events` of type `related-work-zone`.

## Tests, and what they do not cover

```zsh
python -m pytest          # fake dashcam, heuristic, vote, WZDx feed, sim → checker
cd app && flutter test    # geofence, replay, both adapters, upload queue, UI smoke
```

CI (`.github/workflows/ci.yml`) runs those and uploads a debug APK artifact
named `cam2wzdx-debug-apk`.

Covered without hardware: Novatek command replies, the single live-view
client, MJPEG framing, the 3-of-5 vote, the heuristic on the drawn scene, an
end-to-end grab from the simulator into `/feed/wzdx`, geofence entry and
hysteresis, the bundled replay crossing the sample zone, both dashcam
adapters against a scripted transport, and the upload queue (fail, persist,
flush).

Not covered, because this environment has no phone and no dashcam:

- `WifiNetworkSpecifier`, the localhost proxy, and cellular-versus-Wi-Fi
  routing on a real device.
- The foreground service keeping a capture alive with the screen off.
- A real camera's MJPEG boundary, snapshot command, or RTSP.
- GPS accuracy, background location permission dialogs, and Android's
  Wi-Fi join prompt.
- The ROADWork YOLO checkpoint. It is not in the repo. Training and the
  earlier offline scores live with the reference kit; this tree does not
  repeat those numbers as if they were re-measured here.
- iOS. The runner and location strings are in place so a later build is
  possible. CI does not build it.

The FDOT cross-check (`WZDX_ENABLE`, default on) is skipped in unit tests so
they do not call the network. The phone tries the live feed when "bundled
sample" is turned off, then a cached copy, then the sample.

## License

Apache-2.0. See `LICENSE` and `NOTICE`.
