# What the simulator copies from a real Viofo A229 Pro / Novatek dashcam, and how sure we are

Cam2WZDx serves this simulator as the laptop fake dashcam. The command port
defaults to **8080** (a real camera uses 80) so a normal user can bind it.
The default playlist is a **drawn** scene (orange cones and a yellow vest), not
a recording. Real CMU ROADWork clips are optional; see `footage/prepare_footage.py`.
Replies include `Access-Control-Allow-Origin: *` so a browser can open the
command API. A real camera does not send that header.

Legend: **[doc]** written in Novatek's NT9666x Wi-Fi command guide (quoted in search snippets, the PDF itself sits behind a
login/bot check) · **[community]** reported by users or open-source clients · **[app]** from the Viofo Android app's command
table · **[guess]** the simulator's own choice, labeled so you can change it.

| Behavior | Simulator | Confidence / source |
|---|---|---|
| Camera IP when it is the AP | 192.168.1.254 (used only as the firmware's default) | [community] DashCamTalk "How to access the A129 over Wi-Fi without the Viofo App" (2018); Viofo app constant `BASE_URL = "http://192.168.1.254"` (DashCamTalk "A329 WiFi API", 2025) |
| MJPEG live view on port 8192 | `http://<host>:8192/` | [app] `STREAM_MJPEG = "http://192.168.1.254:8192"` in the Viofo APK; [community] DashCamTalk A129 Pro / MT1 threads (VLC plays it) |
| RTSP live view (`rtsp://192.168.1.254/xxx.mov`, port 554) | **not simulated** | [app]/[community]: it exists, but an ESP32 can't decode H.264. The phone could use it instead |
| Multipart boundary `arflebarfle`, part headers `Content-type` + `Content-length` | Sends `--arflebarfle` + `Content-Type` + `Content-Length` | [community] AdamLaurie/sjcam `sj4000.py` (Novatek SJ4000 reads `--arflebarfle` and then `Content-length` from port 8192). **Not verified on an A229 Pro.** The firmware parser doesn't need the boundary name or the length (it falls back to the JPEG SOI/EOI markers) |
| Live-view resolution | 848×480 by default (`--width/--height`) | [community] DashCamTalk "Is it possible to higher the 'live stream' resolution?" (A129 Pro; "by default 480p"). [doc] Novatek live-view sizes include WVGA 848×480 and 360p. Exact A229 Pro value **unverified** |
| Live-view fps | 15 by default (`--fps`) | **[guess]**. Real MJPEG preview fps isn't documented |
| JPEG quality / size | q=60, about 50 to 70 KB per frame on this footage | **[guess]** |
| Latency | 250 ms glass-to-socket (`--latency-ms`) | **[guess]**. Users report the HTTP stream "has a delay" (DashCamTalk "A129 Pro delay in http stream") |
| 2.4 GHz link | 8 Mbit/s token-bucket cap per stream (`--bw-mbps`, 0 = off) | **[guess]**, a typical real-world 2.4 GHz throughput for embedded APs and ESP32 stations |
| Only one live-view client | 2nd client gets `503` (`--second-client reject`) or replaces the first (`kick`) | [doc] "There is only one user can connect to NT9666x at the same time", plus cmd **3023** "remove last user" kicks the previous connection. What the real camera does to a 2nd *stream* socket is **[guess]**, so both policies are offered |
| Fragile command daemon | Over 3 concurrent HTTP connections get reset (`--max-cmd-conns`) | [community] viofosync `triage.py`: "The camera's HTTP server resets above ~3 concurrent connections" |
| Command URL form | `/?custom=1&cmd=<id>&par=<n>` / `&str=<s>` | [doc]/[community] dashy, viofosync, nutsey/novatek-web-api-commands, rgov/novatek-api |
| Reply XML | `<?xml version="1.0" encoding="UTF-8" ?>\n<Function>\n<Cmd>..</Cmd>\n<Status>..</Status>\n</Function>` | [doc] NT96660 Wi-Fi Command Application Note examples (2015/2017 commands); viofosync test fixtures |
| 3016 heartbeat → Status 0 | yes | [doc]/[community] Reddit r/VIOFO "WiFi station mode sync at home" (2025) |
| 3014 status table → repeated `<Cmd>`/`<Status>` pairs | yes; includes 2001 = recording, 3001 = mode | [doc] example shows pairs; viofosync reads 2001 from 3014 |
| 3015 file list → `<LIST><ALLFile><File><NAME>…<FPATH>A:\…<SIZE>…<TIMECODE>…<TIME>…<ATTR>` | yes, serves the footage clips as Viofo-named MP4s | [doc]/[community] viofosync fixtures, Reddit example. The doc says 3015 is "executed in playback mode only"; the simulator answers in any mode **[guess]** |
| 2001 record on/off | par=1/0, about 0.6 s reply delay | [doc] reply returns only when frames are ready again; the delay length is **[guess]** |
| 3001 mode 0/1/2 (photo/movie/playback) | 2 = playback **stops the live view** (stream dropped, new stream gets 503) | [app] `CMD_MODECHANGE par=Photo/Movie/Playback(0/1/2)`; stopping the live view in playback mode is **[guess]** based on [doc] notes |
| 2015 live view start/stop | yes | [doc] 5.2.14 |
| 2019 live-view URL → `<MovieLiveViewLink>` | `http://<host>:8192` | [community] muddyland/dashy mock (`MovieLiveViewLink`). Tag name **unverified** on real hardware |
| 3012 FW version → `<String>` | `VIOFO_A229P_SIM_V1.0` | [community] viofosync fixture `VIOFO_A229P_V1.5_260813` |
| 3017 free space, 3024 card status, 3029 SSID/pass | yes (fixed values) | [community] nutsey list |
| Unknown command → Status -256 | yes | **[guess]** (dashy's mock uses -13 for "fail") |
| Notification socket on TCP 3333 | **not simulated** | [community] dashy notes, nutsey 3020 |
| Burned-in stamp (date/time, speed, GPS) | on by default (`--no-overlay`) | Viofo cameras can stamp date, speed and GPS into recordings ([app] CMD_WATERMARK_* commands). Whether the stamp shows in the MJPEG preview is **[guess]**. Position and format are approximate |
| `SIMTAG` JPEG comment | on by default (`--no-tag`) | **Test instrumentation only.** A real dashcam doesn't do this. It lets the scorer join each frame to ground truth |

Command IDs for the A229 Pro come from viofosync's `command_map.json` (model key `A229P`), which reformats the
VIOFO app's `device-cmd-manager.db` (validated by that project on an A329S only).

Links: dashcamtalk.com/forum/threads/how-to-access-the-a129-over-wi-fi-without-the-viofo-app.37279 ·
dashcamtalk.com/forum/threads/a329-wifi-api.52469 · dashcamtalk.com/forum/threads/a129-pro-delay-in-http-stream.45236 ·
dashcamtalk.com/forum/threads/is-it-possible-to-higher-the-live-stream-resolution.46078 ·
dashcamtalk.com/forum/threads/viofo-mt1-cannot-activate-rtsp.47487 · github.com/muddyland/dashy · github.com/RobXYZ/viofosync ·
github.com/nutsey/novatek-web-api-commands · github.com/rgov/novatek-api · github.com/AdamLaurie/sjcam ·
reddit.com/r/VIOFO/comments/1kdcjsf

## Other dashcam families (`--family`)

These exist so the app's auto-detect and fallback order can be tested on a
laptop. They are thinner than the Novatek model above.

| Family | What it serves | Source | Confidence |
|---|---|---|---|
| `novatek-rtsp` | Command API; cmd 2019 returns `rtsp://…/xxx.mov`; no MJPEG port | Newer Novatek firmware gives live view over RTSP (DashCamTalk threads on Novatek Wi-Fi) | The RTSP path name is from community notes; not checked on a camera |
| `blackvue` | `/Config/version.bin`, `/blackvue_vod.cgi`, `/blackvue_live.cgi?direction=F` on one port | https://github.com/johnhamelink/blackvue/wiki (address 10.99.77.1, port 80) | Endpoints as listed there. The live stream is served as MJPEG here, which is a guess: the wiki does not give the format |
| `mjpeg-only` | The MJPEG live view and no command API | Generic | n/a |
| `rtsp-only` | RTSP on `/live`, `/xxx.mov` and `/` | Generic. Ambarella-based cameras use `rtsp://<ip>:554/live` (DashCamTalk, Thinkware F800 thread) | n/a |
| `closed` | A web server that answers 404 to everything | Stands in for brands with no local interface (Garmin) | n/a |

The RTSP server (`rtsp.py`) plays a pre-encoded H.264 file. It supports RTP
over the RTSP TCP connection only, H.264 only, and starts mid-GOP so a client
must wait for a key frame. Real cameras may also offer UDP, send audio, require
a session token first (some Ambarella models, JSON on TCP 7878), or stream
H.265. DDPAI (193.168.0.1, raw H.264 on TCP 6200 after `cmd.cgi` session
commands; hackaday.io project 167990) is not simulated.

