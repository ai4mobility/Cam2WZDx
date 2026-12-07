# Cam2WZDx

Cam2WZDx uses the dashcam a driver already has to check whether a listed work
zone is really active and whether workers are present. A driver's Android phone
talks to a consumer Wi-Fi dashcam. When GPS enters a work-zone geofence from the
[FDOT WZDx feed](https://api.depot.fdot.gov/wzdx-latest), the phone grabs about
ten frames, a checker looks for work-zone activity and workers, and the verdict
is published in **our** WZDx feed. We cannot write to FDOT's feed.

This is an advisory research prototype from the University of South Florida.
It never touches vehicle controls. A verdict is a visual check for research,
not a driving instruction.

```
 phone (Flutter, Android 10+)
   GPS or a replay route
   geofence from FDOT WZDx, or the bundled sample
        |  Wi-Fi (dashcam)          cellular, or a queue if that Wi-Fi has no route
        v                           v
 fake or real dashcam              checker (FastAPI)
   found by its family's handshake   POST /verify      JPEG frames, or a short
   frames: MJPEG, or RTSP (H.264)                      H.264 clip it decodes
   fallback: the phone's own camera  GET  /feed/wzdx   our verification feed
```

The app is not tied to one dashcam. Each dashcam family is an entry in
`app/assets/dashcam_profiles.json`; the app finds out which one is on the
Wi-Fi and how to get pictures from it. See
[Dashcam compatibility](#dashcam-compatibility).

## Layout

| Path | What |
|---|---|
| `python/sim/` | Fake dashcam. Novatek-style HTTP plus one-client MJPEG by default; `--family` imitates other dashcam kinds, including RTSP video. `SOURCES.md` says what is copied from public notes and what is guessed. |
| `app/assets/dashcam_profiles.json` | One entry per dashcam family: its usual address, how to recognize it, how to get frames. |
| `app/tool/probe.dart` | The app's dashcam test, runnable from a laptop that is on a dashcam's Wi-Fi. |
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

## Dashcam compatibility

Design decisions that keep the app independent of any one dashcam:

1. **Profiles are data.** `app/assets/dashcam_profiles.json` has one entry per
   dashcam family: usual address, a handshake that identifies it, warm-up
   commands, and an ordered list of frame sources. Supporting another model
   usually means adding an entry, not code. Each entry carries a `status` that
   says how far it has been checked.
2. **Auto-detect.** With dashcam type "Auto" (the default) the app looks at the
   address in Settings, the Wi-Fi gateway (a dashcam is its own access point,
   so the gateway is the dashcam whatever the brand), and each family's usual
   address. It only probes private addresses.
3. **A fixed order of frame sources.** A single-JPEG snapshot URL if the
   profile has one, then an MJPEG stream, then RTSP video, then the phone's own
   rear camera (off by default; Settings).
4. **RTSP without a decoder on the phone.** For an RTSP (H.264) live view the
   app records about 2.5 seconds starting at a key frame and sends that clip
   to the checker, which decodes it and samples the frames. This is the same
   path the ESP32 unit needs, since it cannot decode H.264 either. H.265 is
   reported but not supported.
5. **A test screen that explains itself.** Settings > "Test this dashcam"
   lists every step it tried, shows the first frame, says whether the dashcam
   kept recording during live view (where the family can report that), and
   saves a JSON report. "Use this dashcam" copies the result into Settings.
   Nothing is uploaded.

| Profile | Recognized by | Frames from | Checked against |
|---|---|---|---|
| `novatek` (VIOFO, ROVE, many rebrands) | HTTP command 3012 on port 80 | the link from command 2019, MJPEG :8192, RTSP :554 | the simulator only |
| `blackvue` | `/Config/version.bin` | `/blackvue_live.cgi` as MJPEG | the simulator only; the real stream format is unconfirmed |
| `ambarella` (some Thinkware, YI) | TCP 7878 open at 192.168.42.1 | RTSP :554 `/live` | nothing; some models need a session token first, not implemented |
| `ddpai` | its own address, 193.168.0.1 | none yet (raw H.264 on TCP 6200) | nothing; falls back to the phone camera |
| `generic-mjpeg` | a JPEG stream on a common port | MJPEG | the simulator |
| `generic-rtsp` | an H.264 RTSP stream on a common path | RTSP | the simulator |

No profile has been run against a real dashcam yet. Garmin and other brands
with no local interface need the phone-camera fallback.

Try each family on a laptop:

```zsh
python python/sim/dashcam_sim.py --family novatek-rtsp --cmd-port 8080 --rtsp-port 8554 --loop
cd app && dart run tool/probe.dart --host 127.0.0.1 --cmd-port 8080 --rtsp-port 8554
```

`--family` is one of `novatek`, `novatek-rtsp`, `blackvue`, `mjpeg-only`,
`rtsp-only`, `closed`. The RTSP live view plays `python/sim/data/cones.h264`;
`python/sim/make_h264.py` makes another clip from a drawn scene or a video
file (needs ffmpeg).

With a real dashcam, join the laptop to the dashcam's Wi-Fi, close the
dashcam's phone app, and run `dart run tool/probe.dart`. It writes
`dashcam-test-report.json`. Please keep that file: it is how a profile moves
from "unverified" to checked.

### Two-minute laptop demo, no emulator

Three Terminal windows, from the repository folder. The two `dart` tools run
the app's own logic (auto-detect, geofence, capture, upload) from the command
line.

```zsh
# 1. simulated dashcam
python python/sim/dashcam_sim.py --loop

# 2. checker (WZDX_ENABLE=0 skips the online FDOT lookup, so it works offline)
cd python && WZDX_ENABLE=0 uvicorn server.app:app --port 8000

# 3. the "phone"
cd app && flutter pub get
dart run tool/probe.dart --host 127.0.0.1 --cmd-port 8080 --only   # test the dashcam
dart run tool/drive.dart --host 127.0.0.1 --cmd-port 8080          # replay a drive
dart run tool/drive.dart --host 127.0.0.1 --cmd-port 8080 --reverse  # other direction: no capture
```

Then open <http://127.0.0.1:8000/feed/wzdx>. Restart the simulator with
`--family novatek-rtsp` (add `--rtsp-port 8554` to the `dart` commands),
`blackvue` or `closed` to show other dashcams.

### The same demo with real footage and the trained detector

Put the trained weights at `python/server/weights/roadwork_yolo11.pt` and
install the ML extras (`pip install -r python/requirements-ml.txt`). The
simulator can then play any video file as the dashcam's live view.

```zsh
# once: build a short highway clip from five CMU ROADWork frames
cd python && pip install remotezip && python footage/prepare_highway.py

# 1. simulated dashcam playing that clip (or any MP4: --video path/to/clip.mp4)
python sim/dashcam_sim.py --video footage/clips/hw01.mp4 --loop

# 2. checker with the trained detector
WZ_BACKEND=roadwork WZDX_ENABLE=0 uvicorn server.app:app --port 8000

# 3. the "phone"; --save-frames keeps what was captured so you can look at it
cd app && dart run tool/drive.dart --host 127.0.0.1 --cmd-port 8080 --save-frames frames
```

For the video-stream (RTSP) path, turn a clip into an H.264 file first:
`python sim/make_h264.py --video clip.mp4 --out clip.h264`, then start the
simulator with `--family novatek-rtsp --h264 clip.h264` and add
`--rtsp-port 8554` to the `dart` command.

What a run on 2026-12-06 showed, with no accuracy claim behind it: the highway
frames gave ACTIVE 5/5 from barriers, vertical panels, an arrow board and work
vehicles, but the workers that ROADWork labels in those frames (far behind the
barrier, under 30 pixels tall in the full-size picture) were not detected. A
street clip with workers a few car lengths away gave ACTIVE with workers seen,
with worker scores close to the 0.5 cut-off. Worker presence on highways is the
weak point of this small detector.

ROADWork is Ghosh et al., ICCV 2025, Carnegie Mellon University, ODC-By 1.0.
Credit it wherever the footage is shown.

## Privacy and direction of travel

- **No device ID.** Each pass through a work zone is sent with a new random
  ID. The checker's `device_id` field carries that value. The verification
  feed has one record per work zone with a `pass_count`, and no phone,
  vehicle or driver identifier.
- **Direction check.** A work zone triggers a capture only when the vehicle is
  heading the way that zone's traffic flows, so work on the other side of the
  road is ignored. The expected bearing comes from the WZDx geometry (its
  coordinates are in the direction of travel) or, for a single point, from the
  direction word with a wider tolerance. If either side is unknown the check
  is skipped. Settings can turn it off.
- Not done yet: blurring faces and plates and deleting frames after checking.
  The checker still saves `/frames` uploads to disk unless `SAVE_FRAMES=0`.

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

2. **Real dashcam.** The camera is its own access point with no internet, so
   a phone that simply joins it cannot upload. In Settings turn on **Bind
   dashcam Wi-Fi** and enter the camera's Wi-Fi name and password, then run
   **Test this dashcam** and tap **Use this dashcam**. Leave the address and
   ports blank or 0 unless the test filled them in. Android's
   `WifiNetworkSpecifier` asks the user to join that network. Dashcam traffic
   (HTTP, and RTSP through a `CONNECT` tunnel) goes through a localhost proxy
   socket-bound to that Wi-Fi. Uploads are not bound to it, so they use
   cellular when the phone has it. The checker URL must be reachable from
   cellular (a lab machine on a public address, not the Mac's `192.168.x.x`).
   If there is no route, the capture is queued on disk and **Upload queue**
   sends it later. That queue is also the path for a Wi-Fi-only device:
   capture while joined to the camera, upload after leaving that network.

Close the dashcam's own phone app first; most dashcams serve one client at a
time. The phone-camera fallback works only while the app is on screen (a
mounted phone), because Android does not let an app open the camera from the
background.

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
- `worker_presence` is written only when a worker was seen. When none was
  seen it is left out: a camera pass cannot show that nobody is there, so
  "not seen" is never published as "not present".
  `cam2wzdx_verification.worker_seen` says what the camera saw.
- `worker_presence.definition` is `humans-in-right-of-way`. The model or the
  heuristic cannot tell "working" from "present".

A matched FDOT event id is stored in `source_feed_event_id` and, when present,
as `related_road_events` of type `related-work-zone`.

## Tests, and what they do not cover

```zsh
python -m pytest          # fake dashcam and its families, RTSP, heuristic, vote, WZDx feed, sim → checker
cd app && flutter test    # geofence and direction, replay, profiles, auto-detect, RTSP, upload queue, UI smoke
```

CI (`.github/workflows/ci.yml`) runs those and uploads a debug APK artifact
named `cam2wzdx-debug-apk`.

Covered without hardware: Novatek command replies, the single live-view
client, MJPEG framing, the 3-of-5 vote, the heuristic on the drawn scene, an
end-to-end grab from the simulator into `/feed/wzdx`, geofence entry and
hysteresis, the direction-of-travel check, the bundled replay crossing the
sample zone, the profile file, auto-detect against scripted networks (each
family, an unknown camera, a non-dashcam, nothing at all), the source
fallback order including the phone camera, RTSP (session, RTP unpacking,
waiting for a key frame, H.265 and password errors), an RTSP clip from the
simulator decoded by the checker into an ACTIVE verdict, per-pass IDs, and
the upload queue (fail, persist, flush).

Not covered, because this environment has no phone and no dashcam:

- `WifiNetworkSpecifier`, the localhost proxy, and cellular-versus-Wi-Fi
  routing on a real device.
- The foreground service keeping a capture alive with the screen off.
- Any real camera. Every profile is checked against the simulator only; a
  real camera's MJPEG boundary, RTSP quirks, or BlackVue stream format may
  differ.
- The Android side of auto-detect: the gateway lookup and the proxy's RTSP
  tunnel compile but have not run on a device.
- The phone camera fallback (needs a real camera and a permission dialog).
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
