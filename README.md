# Farsill

For an iPhone build using a GitHub-hosted Mac, see [GitHub Actions setup](GITHUB-ACTIONS.md).

An offline, portrait-first guided camera for iPhones running iOS 18 or later. Pick a small part of a landscape, pan toward it, pause, and let the camera zoom. You decide when to press the shutter.

## Run on an iPhone

1. On a Mac with Xcode 16 or later and an SDK compatible with your phone, open **Farsill.xcodeproj**. The separate Package.swift runs algorithm tests.
2. In **Xcode → Settings → Accounts**, sign in with your Apple Account. Select the Farsill app target and open **Signing & Capabilities**. Choose your Personal Team and replace `app.farsill.personal.camera` with a unique bundle identifier.
3. Connect and trust the iPhone, enable Developer Mode on the phone if prompted, select it as the destination, then press **⌘R**. Allow camera access. Free Personal Team installations generally need to be rebuilt every seven days.
4. For a camera-free trial, choose an iPhone simulator instead. The simulator opens on the lake scene. A physical device can open it from the sliders menu or the camera permission screen.

No third-party dependencies, server, credentials inside the app or network connection are required. Initial Xcode setup and device signing may require internet access.

## AI framing

Open the sliders menu and turn on **AI framing**, then tap the yellow sparkles. This setting is off by default and persists across launches. A tap analyzes a single frame locally. **Next** cycles through the choices without rerunning analysis. **Lock** starts guidance. Turning the switch off dismisses pending suggestions, and keeps manual framing and contrast-based suggestions available.

Apple Vision detects faces and salient objects. The app generates crops around those regions, avoids cutting through detected faces, removes similar framing choices and compares the strongest candidates with Vision’s image aesthetics model. Up to three different compositions are shown. The AI badge means the model-based selection ran. A Basic badge indicates fallback to contrast-based suggestions, which do not detect faces. No Apple Intelligence account, model download or cloud service is required.

On phones with up to 4 GiB of memory, including iPhone 11, object and face analysis uses 240 × 320 pixels and compares up to two candidates for aesthetics. Low Power Mode or fair thermal pressure also selects that profile. The standard profile uses 336 × 448, adds objectness saliency and horizon detection, and compares up to three candidates. After 750 ms in compact mode or 900 ms in standard mode the app returns the best available result. A model already loading can finish for up to 1.5 seconds longer, without changing the selection or starting another inference. These are scheduling targets. The app uses basic suggestions at serious or critical thermal pressure. Analysis resolution does not change still photo resolution.

## Try a shot

- **Pick.** Draw over a distant, textured detail. Drag the yellow corner to resize or the inside to move it. Releasing locks your selection. Alternatively, tap the sparkles to analyze one view, cycle through **Next** and tap **Lock**. You can adjust or dismiss a suggestion.
- **Guide.** On a phone, pan slowly toward the yellow box. In practice, drag the scene from outside the box. Bring it to the center and hold for a quarter second. The checkmark and haptic pulse signal alignment. Use **Retry here** if tracking loses detail. The reset control restores your starting zoom. A plain tap on the live camera sets focus and exposure. Pinch or tap a zoom stop for manual control.
- **Capture.** The shutter is manual. A 3- or 10-second timer is available. If the app cannot verify the target after the lens changes, check the framing yourself before shooting. Tap the shutter even during guidance to take the current view.
- **Develop.** Pick Natural, Inlet, Ember, Basalt or Linen. Adjust strength, exposure, contrast, highlights, shadows, warmth, saturation, grain or vignette. Hold the photo to compare with the original. Choose a border and use the arrows to undo or redo edits. Print shows the camera information available in the source. The bundled practice photo has no camera settings.
- **Keep.** Save writes a new JPEG to Photos. Share exports a JPEG without needing library access. The editor retains a failed export for another attempt. Returning to the camera keeps one draft in memory, accessible from the thumbnail. **Save or share before quitting.** Deleting the draft leaves saved copies untouched.

## How it works

- AVFoundation uses a rear virtual camera when available, with a rear wide camera fallback. The initial zoom is the device's minimum. Display factors are limited by hardware and an 8× quality cap. Some stops use digital zoom.
- The preview, portrait analysis buffer and oriented still use a centered 3:4 crop. Camera capture requests the largest supported dimensions for the active format. A border adds pixels around the image. The practice scene is a digital crop of the bundled photo and loses resolution as you zoom.
- The tracker compares luminance samples with the initial selection and a recent observation. It predicts local displacement, rejects low contrast, requires a stable match for 250 ms, and compares against the original patch again after zoom. The search is best suited to distant, textured, nearly stationary subjects. Rotation, repetitive patterns, large perspective changes and fast motion can fool or interrupt it.
- Suggestions run separately from the capture queue. Weak scenes can return a wider suggestion or invite manual framing.
- Edits use a small history of settings and Core Image. Final rendering starts from the original still. No full Photos library, microphone, or location permission is requested. The app has no analytics, sign-in or network code. Photos and share destinations follow the user's own sync settings.

## Verify

From the project directory, run `Tools/verify.sh`. It tests the Swift package, parses the app sources, checks the property lists and runs an unsigned iOS simulator build when Xcode is installed. On Linux it skips that last step. A successful Swift package test alone does not type-check Apple framework integrations.

For an optional repeatable tracker check, run `Tools/replay.sh` with Swift, Python 3 and Pillow 9.1+ installed. It generates ten controlled pans over the bundled scene, with 18 translated frames per pan and a simulated 10-fold zoom with a known offset. It checks every match, endpoint error and post-zoom displacement. CPU speed here does not predict the camera frame rate on a phone.

### Device checks still required

| Check | What to measure |
| --- | --- |
| Preview and output | Put a target in each corner. Verify the saved JPEG matches the preview crop and orientation, then check the print border and full pixel dimensions. |
| Guidance | Try ten daylight pans from the edge toward a fixed subject. Aim for eight within the central 10% on each axis. Record misses before and after lens changes separately. |
| Suggestions | Compare the first suggested crop with a center crop blind on 30 varied scenes. Aim for 20 preferences. Check faces and low light. |
| Performance | Time the first suggestion, inspect preview responsiveness, and repeat for ten minutes. Analysis backs off at serious thermal pressure. |
| Recovery | Cover the lens, pan too fast, switch apps, deny Photos, and try a phone without telephoto. Ensure reset, capture and share still work. Repeat in airplane mode. |

The Actions build exercises the framing pipeline on the lake image with AI disabled, thermal fallback, compact and standard profiles. The macOS runner can take a fallback path when Vision is unavailable. Check the step log for the source of each result. On a physical iPhone 11, compare AI on and off for preview smoothness and time to first suggestion. Take a photo while analysis is pending, turn off AI mid-request, and check that no stale suggestion appears afterward. Test a cold launch, ten minutes of repeated shots, Low Power Mode and airplane mode.

The native project requires a Mac for compilation and a real iPhone for camera verification. The companion **Farsill-Practice.html** can be opened offline in a browser. It is a separate interactive demonstration with three fixed compositions, a bundled photograph and approximate browser effects. It does not access the camera or run the iOS code.

## Image credit

The practice photograph of Lago di Braies is from [Unsplash](https://images.unsplash.com/photo-1470770841072-f978cf4d019e) under the [Unsplash License](https://unsplash.com/license). It is bundled locally. The app icon, interface and look recipes are original to this project.
