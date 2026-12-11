<p align="center">
  <img src="Resources/icon1024.png" width="160" alt="Flickerless icon">
</p>

<h1 align="center">Flickerless</h1>

<p align="center">
  Stop the rolling lines and flicker in your USB webcam on macOS.<br>
  A small menu-bar app that sets your camera's anti-flicker to 50 Hz or 60 Hz, and keeps it there.
</p>

<p align="center">
  macOS 12+ · Apple silicon & Intel · No Xcode needed · GPL-3.0
</p>

---

## The problem

Indoor lights flicker at twice the mains frequency: 100 times a second where mains power is 50 Hz (India, Europe, the UK, most of Asia, Africa and Australia), 120 times a second where it's 60 Hz (North America, parts of South America, Taiwan, Korea, western Japan).

Webcams compensate for this with an **anti-flicker** (power line frequency) setting. Many external webcams, such as monitor webcams like the Samsung SlimFit Cam on the Smart Monitor M8, ship set to **60 Hz**. In a 50 Hz country that produces faint horizontal bands that roll up or down the picture, and a picture that looks soft or blurry.

macOS has no setting for this. Tools like [CameraController](https://github.com/Itaybre/CameraController) can change it, but **the camera forgets the setting**. It's kept in the camera's volatile memory, so it goes back to the factory default whenever the camera loses power or resets: when the monitor sleeps, the Mac wakes, the cable is replugged, and on some cameras every time an app starts the video.

## What Flickerless does

- Sets the camera's anti-flicker value directly over USB (UVC `PU_POWER_LINE_FREQUENCY_CONTROL`).
- **Keeps it set.** Checks right after wake, reconnects and other apps starting the camera, and on a timer you choose. It writes only when the camera has drifted, so it doesn't interfere with anything.
- Lives in the menu bar and can start at login.
- Shows a live preview, takes snapshots, and has a built-in **60 Hz vs 50 Hz comparison** that measures the flicker so you can see which is right for your lights.
- Has a command-line mode for scripting and checks.

| Before (60 Hz under 50 Hz lights) | After (50 Hz) |
| --- | --- |
| Horizontal bands roll through the image, flicker score ≈ 3.5 | Clean image, flicker score ≈ 0.1 |

*Measured with a Samsung SlimFit Cam with the built-in comparison: lower is better.*

## Install

Flickerless is built from source. It needs only Apple's free Command Line Tools, not the full Xcode.

1. **Install the Command Line Tools** (skip if you already have them or Xcode):
   ```bash
   xcode-select --install
   ```
2. **Get the code:**
   ```bash
   git clone https://github.com/YOUR-USERNAME/Flickerless.git
   cd Flickerless
   ```
3. **Build and install** to `/Applications` (this also starts the app):
   ```bash
   ./build.sh install
   ```

The app appears in the menu bar (the webcam icon) and opens its settings window. When it starts at login it stays quietly in the menu bar; pick **Open Flickerless…** from the menu-bar icon to see the window.

To build without installing, run `./build.sh`; the app is written to `build/Flickerless.app`.

### Updating

```bash
cd Flickerless
git pull
./build.sh install
```

Your settings are kept.

## Using it

1. Choose your camera (USB cameras are listed; the built-in FaceTime camera isn't, as it has no such setting).
2. Choose **50 Hz** or **60 Hz**. Not sure? Use the frequency of your mains power, or press **Compare 60 Hz vs 50 Hz** and pick the one with the lower score.
3. Leave **Keep this setting** on, and turn on **Start at login**.

That's it. The Activity log shows each time the camera reset and Flickerless put the setting back.

**Permissions:** changing the anti-flicker setting needs no permission. macOS asks for camera access only when you use the preview, snapshots or the comparison.

## Command line

The app binary also works as a command-line tool:

```bash
F=/Applications/Flickerless.app/Contents/MacOS/Flickerless

$F --list                      # USB cameras and their current setting
$F --get                       # current setting of the first USB camera
$F --set 50                    # 50, 60, off or auto
$F --compare                   # measure flicker at 60 Hz and 50 Hz, save photos to ~/Pictures/Flickerless
$F --get --camera slimfit      # pick a camera by part of its name
```

Example:

```
$ $F --list
Samsung SlimFit Cam  [UVC Camera VendorID_1256 ProductID_8403]  id=0x214000004e820d3  anti-flicker=50 Hz  range=0…2  default=60 Hz
```

## Troubleshooting

**My camera isn't listed.** Only USB (UVC) cameras can be controlled. Check that it shows up in Photo Booth or FaceTime, then press the refresh button next to the camera menu. Some cameras connected through a monitor appear only while the monitor is on.

**It says the camera doesn't support anti-flicker.** Some cameras don't expose the control, or expose only some values. The anti-flicker picker shows only the values the camera reports it supports.

**The setting still reverts.** Lower **Check every** (3 s is the default). Some video-call apps write their own value when they start the camera; Flickerless rechecks a few times right after any app starts using the camera, so it should win within a second or two.

**"Start at login" doesn't stick.** macOS may ask you to approve it in **System Settings › General › Login Items**. If you moved the app, open it once from its new location.

**The icon in the Dock or Finder didn't update after a rebuild.** That's the macOS icon cache; run `killall Dock`.

## Uninstall

1. Quit Flickerless from its menu-bar icon.
2. Remove it from **System Settings › General › Login Items** if it's listed.
3. Delete the app and its settings:
   ```bash
   rm -rf /Applications/Flickerless.app
   defaults delete local.harsha.Flickerless
   ```
   Snapshots, if you took any, are in `~/Pictures/Flickerless`.

## Development

```
Sources/
  main.swift          App delegate, menu-bar item, window
  ContentView.swift   Settings window (SwiftUI)
  Enforcer.swift      Keeps the setting: events, timer, login item
  UVC.swift           USB access: finds the camera's processing unit, reads and writes the control
  FrameGrabber.swift  Preview frames, flicker score, snapshots
  CLI.swift           Command-line mode
Tests/
  Unit/main.swift     Unit tests (no camera needed)
  hardware_test.sh    End-to-end checks with a real camera
Resources/            App icon, menu-bar icon, make_icon.py
```

### Tests

```bash
./build.sh test                 # unit tests: anti-flicker values, USB descriptor parsing,
                                # the keep-the-setting logic (with a fake camera), flicker scoring, CLI

./build.sh install
Tests/hardware_test.sh          # app bundle, real camera read/write, and that the running app
                                # puts the setting back after a simulated reset
Tests/hardware_test.sh --photos # also measures flicker at 60 Hz vs 50 Hz
```

The unit tests use a small built-in runner instead of XCTest, because XCTest ships only with full Xcode.

### How it works

UVC cameras expose image controls through a *Processing Unit*. Flickerless reads the camera's USB configuration descriptor to find that unit and its VideoControl interface, then sends standard UVC class requests on endpoint 0:

| | bmRequestType | bRequest | wValue | wIndex |
| --- | --- | --- | --- | --- |
| Read | `0xA1` | `GET_CUR 0x81` (also MIN `0x82`, MAX `0x83`, DEF `0x87`) | `0x0500` (selector 5) | `unit << 8 \| interface` |
| Write | `0x21` | `SET_CUR 0x01` | `0x0500` | `unit << 8 \| interface` |

The value is `0` off, `1` 50 Hz, `2` 60 Hz, `3` auto.

The flicker score is the average, over pairs of consecutive frames, of the RMS change in each row's brightness after removing the overall brightness change. Rolling bands change row brightness from frame to frame; a steady picture or auto-exposure doesn't.

### Changing the icon

```bash
pip3 install cairocffi pillow
python3 Resources/make_icon.py
```

## Credits

The USB camera access is adapted from [CameraController](https://github.com/Itaybre/CameraController) by Itay Brenner, which is licensed under GPL-3.0.

## License

[GPL-3.0](LICENSE). Flickerless includes code adapted from CameraController and is distributed under the same license.
