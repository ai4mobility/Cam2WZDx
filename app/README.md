# Cam2WZDx phone app

Flutter UI for Android 10+ (an iOS runner is included so a later port is possible; it is not a tested target).

The walkthrough — fake dashcam, checker, emulator, replay route — is in the repository [README](../README.md).

## Dashcams

The app is not tied to one dashcam model. `assets/dashcam_profiles.json`
describes each family; `lib/src/probe.dart` finds the one on the Wi-Fi;
`lib/src/dashcam.dart` tries its frame sources in order (snapshot, MJPEG,
RTSP), and `lib/src/phone_camera.dart` is the optional last resort.
`lib/src/rtsp.dart` is a small RTSP client that returns a short H.264 clip for
the checker to decode.

Test a dashcam from a laptop that is on its Wi-Fi:

```zsh
dart run tool/probe.dart            # add --host <address> to try one address first
```

To add a family, add an entry to the profile file and a case to
`python/sim/dashcam_sim.py` if it needs new behavior, then run the tests.

