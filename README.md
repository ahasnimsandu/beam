# Beam — ColorBurst file transfer by camera

Beam sends files from one device to another with **no Wi-Fi, no network, and no cable**.
One device shows a moving colour-dot pattern on its screen. The other device reads it with
its camera. That is the whole connection.

## ColorBurst pattern (v2, turbo)

The pattern replaces QR codes. It looks like the colour animation you see when you pair an
Apple Watch.

- Grid: **36 × 36 dots**.
- Each dot is one of **1024 colours** (12 red levels × 12 green levels × 12 blue levels).
  Each dot therefore carries **10 bits**.
- Each screen frame carries **1,563 bytes** of file data (plus a header and a check code).
- The sender shows **25 frames per second**, so the screen rate is about **39 KB per second**
  before compression. Text and documents compress well, so they usually need far fewer frames.
- Four coloured blocks in the corners (red, green, blue, yellow) tell the receiver where the
  pattern is and which way is up. The receiver finds the blocks, reads every dot, and checks
  the frame. A bad frame is thrown away, and the sender loops until all frames arrive.
- Data is compressed (zlib) before it is shown. The receiver unpacks it fast after the scan
  and checks the full file with CRC32.

Limits, stated plainly: a camera can only read what the screen can show. 20 MB/s by camera
alone is not possible on normal phones and screens. ColorBurst pushes the camera path close
to its practical top, and compression makes real-world files much faster than the raw rate.

## Apps

- **macOS** (`Beam/mac`): Swift/AppKit. Shows the pattern big on screen, or reads it with the camera.
- **Android** (`Beam/android`): plain Java, no Gradle. Shows or reads the same pattern.

Both apps use the same frame format, so Mac ↔ Android works in both directions.

## Build

```sh
./build-mac.sh      # builds Beam/mac/Beam.app
./build-android.sh  # builds the APK and copies it to ~/Desktop/Beam.apk
```

Requirements: macOS with the Swift compiler for the Mac app; the Android SDK command-line
tools (`aapt2`, `d8`, `apksigner`) at `/opt/homebrew/share/android-commandlinetools` for the APK.

## Use

1. On the sender: open Beam, choose **Send**, pick a file (or drag it onto the card on Mac).
2. On the receiver: open Beam, choose **Receive**, and allow camera access.
3. Point the receiver camera at the sender screen. Keep the full pattern in frame.
4. The receiver counts the frames, unpacks the file, checks it, and saves it to Downloads.
