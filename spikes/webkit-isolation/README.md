# Can WebKit keep a template from WebRTC with public API?

**Yes.** An origin of its own for the page (`sandbox allow-scripts`) and a script that removes the `RTC…` names from every window, together: no packet leaves, and none of the ways tried finds the names. Neither is enough alone. `WebPages.apart` and `WebPages.prepare` in `mac/Sources/WebPages/WebSchemes.swift` do both.

macOS 27.3, iOS 27.0 and iOS 18.5 gave the same results:

| Wall | Ways that still find WebRTC | Packets out | Cost |
| --- | --- | --- | --- |
| None | all | 40–50 | |
| Security policy `webrtc 'block'`; a dead proxy (macOS only); `.maximizeCompatibility` | no effect | as with none | |
| The script that removes the names | 2, and 5 under a weak policy | 3–5 | |
| An origin of its own | 55 of 70 | yes | see below |
| **Both** | **0 of 17; 0 of 69 under a policy that allows every frame and script** | **0** | see below |
| Lockdown Mode for the page (`isLockdownModeEnabled`) | 0 | 0 | No WebGL, so no maps; no WebAssembly; a loop takes about 20 times as long; a web font failed on iOS 18.5 |
| `_setPeerConnectionEnabled:`, which is private | 1 name, unusable | 0 | |

Removing the names fails alone because a page can look into a frame it has just made before the script has run there. With an origin of its own it can look into no other window.

**What the origin costs:** no `localStorage`, and a canvas cannot be read back once an image that was loaded without `crossorigin` is drawn on it. What the app answers needs `access-control-allow-origin: *`, and a `PUT` is asked about first (`OPTIONS`). WebGL, WebAssembly, workers, web fonts and speed are as before.

`main.swift` opens [`pages/attack.js`](pages/attack.js) behind each wall. The page tries every way it knows to get at WebRTC (new frames at once and while they load, `srcdoc`, `javascript:`, objects, workers) and to connect to a STUN and TURN listener in the same program, which counts what arrives. [`pages/able.js`](pages/able.js) says what a template can still do behind that wall.

```sh
./run.sh          # macOS: all walls at once, a few seconds
./build-ios.sh    # out/Isolation.app for a simulator; its log has the same table
```

Run it again for each new major version of WebKit: the result is how WebKit behaves, not what Apple promises.
