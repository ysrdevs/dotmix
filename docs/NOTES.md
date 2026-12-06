# How Dotmix works

A menu bar app that gives every app its own volume, mute and output, with no audio driver. One Swift package,
no dependencies, AppKit drawn with layers. macOS 14.4 or later.

## Layout

```
Sources/Dotmix/
  App/     start-up, made-up Macs for pictures and checks, the checks themselves
  Audio/   everything that talks to Core Audio: processes, outputs, the engine, the permission
  Kit/     the dot look: colours, dot text, small controls
  Menu/    the menu bar item, its menu, open at login
  Model/   settings and the mixer, which decides what each app needs
  Panel/   the window under the menu bar: lines, sliders, menus
  Update/  the daily look for a new version, the window that offers it, installing it
Resources/ Info.plist and the icon
Scripts/   build.sh, package.sh, identity.sh, the icon and the disk image's window
```

## Taking an app's sound

macOS can hand an app a copy of what chosen processes are playing, a *tap*
(`AudioHardwareCreateProcessTap` with a `CATapDescription`), and can silence the original. A tap is read through
a device, so `Engine` makes a private aggregate device for each app it plays: the tap as its input, the real
output as its output, drift compensation on (without it the tapped sound itself arrives damaged). A block then
copies input to output times the gain (`DSP.render`). Nothing is installed and no device the user can see is
made or changed.

An engine is one of three kinds:

| Kind | Tap | Device | When |
| --- | --- | --- | --- |
| `meter` | original left playing | yes, plays silence | the window is open and the app plays at 100%: only its level is read |
| `mute` | original silenced | none | the app is muted or at 0: nothing is read, no work is done |
| `play` | original silenced | yes | any other volume, or another output: the sound is played back |

An app at 100% on the Mac's own output, with the window shut, has no engine at all.

A playing engine only reads while its app has sound going out (`kAudioProcessPropertyIsRunningOutput`), because
a device that is running keeps the Mac from sleeping. While a slider is held its app is kept as `play` even at
100% or 0, so dragging through those does not make and unmake engines.

Sound is handled 256 frames at a time. The gain glides to a new value over one such piece, so a moved slider
does not click. A volume above 100% is bent over smoothly above three quarters of full scale and never passes
full (`DSP.softClip`). Left and right go to the output's first two channels; a one-channel output gets both.

`Line` is what the sound thread and the rest of the app share: a few numbers in memory that is never given back,
no locks, no objects.

## Whose sound it is

The audio system lists processes, not apps, and browsers play through helpers. `Owner.identity` finds the app:
the outermost `.app` the program sits in; failing that, the process macOS holds answerable for it, then its
parent, and so on up; failing that, a few known names (the program that plays alerts is "System Sounds") and
what macOS itself calls the process. All of an app's processes share one line and one tap. Dotmix's own
processes are left out.

An app is listed once it has made a sound since Dotmix started, or has a setting, for as long as it runs.

## Volume

A slider's value runs from 0 to 2 and the gain is its square, so half way down sounds about half as loud and
the top is four times the strength (+12 dB). The first three quarters of a slider are 0 to 100%, the last
quarter 100 to 200%, and the pointer is pulled to exactly 100% when near it (`SliderScale`).

The top line is the Mac's default output: its volume and mute are the system's own, set through Core Audio, and
only ever by the user's hand.

## Permission

Taps are guarded by the switch macOS calls Screen & System Audio Recording. There is no public way to ask where
it stands, so `Permission` asks the part of macOS that keeps it and does without an answer if that part is not
there. Until the user has said yes, nothing is listened to; the window shows a card that says what macOS will
ask and why, and after a no, where to change it. The usage text is `NSAudioCaptureUsageDescription`.

## The window

A borderless panel hung under the menu bar item. A slider is two rows of dots: plain coloured layers under a
mask of dots, their widths set in whole dots, so nothing is drawn while a meter moves. Meters follow a display
link that only runs while the window is open. Lit dots show the volume; the brighter ones among them show how
loud the app is right now.

## Updates

Once a day, unless that is switched off in the menu bar item's menu, the app asks GitHub for the newest release
of `ysrdevs/dotmix`: one request, with nothing about the Mac in it. The first look is twenty seconds after
launch; after that one task sleeps until the next is due. There is no repeating timer.

Nothing is downloaded until Install and Relaunch is pressed. Then the release's disk image is downloaded and
has to be the size GitHub gave. It is opened read-only and out of sight, and the app inside is checked by macOS
against one rule: it is Dotmix, signed with the developer's Developer ID, and notarized by Apple. Its version
has to be newer than the one running. It is copied beside the installed app and checked again, the two change
places in one step, and the new one is opened. Where a download came from is never the reason to trust it.

The notes shown are the release's text up to its `## Install` or `## Checksum` heading. A release needs a tag
that is a version (`v1.1`) and a `.dmg` with `Dotmix.app` at its top.

## Checks and pictures

The checks run inside the app:

```bash
DOTMIX_HOME=/tmp/dotmix-check DOTMIX_STILL=1 build/Dotmix.app/Contents/MacOS/Dotmix --self-test core
```

`core` covers the sums, the sorting of processes into apps, the work done on each piece of sound, what the mixer
decides for a made-up Mac, and the window: its lines, sliders, buttons and menus.

`update` covers versions, GitHub's answer, the notes, the window's states, and an install on a copy in a scratch
folder from a disk image it makes itself; with `DOTMIX_UPDATE_TEST_IMAGE=<a released .dmg>` it also installs
that image under the real rule. `--update-check` asks GitHub what is newest, says whether this copy would offer
it, and installs nothing.

`sound` is the real thing and is run by hand, as an app, so that macOS knows who is asking:

```bash
open -n -W --env DOTMIX_HOME=/tmp/dotmix-sound --stdout /tmp/dotmix-sound.log --stderr /tmp/dotmix-sound.log build/Dotmix.app --args --self-test sound --real-sound
```

It plays a quiet tone of its own for about fifteen seconds and only ever listens to that player and to Dotmix's
own output: the tone is read, played back at half, double and nothing and measured each time, a second process
is added and taken away, and the engines are timed. It changes neither the Mac's output nor its volume.

With `DOTMIX_HOME` set the app shows made-up apps, keeps its settings in that folder, keeps its window far off
screen, puts nothing in the menu bar and never asks macOS anything. Checks and pictures refuse to run without it.

| Switch | What it does |
| --- | --- |
| `DOTMIX_HOME=<folder>` | Made-up apps, settings in that folder, window off screen, nothing asked of macOS |
| `--real-sound` | With `DOTMIX_HOME`: the real audio system all the same |
| `DOTMIX_DEMO=<name>` with `DOTMIX_CAPTURE=<png>` | A picture of a made-up Mac: mix, one, empty, many, fixed |
| `DOTMIX_CAPTURE_ICON=<png>` | A picture of the menu bar icon |
| `DOTMIX_BACKDROP=none` | The picture with nothing behind the window |
| `DOTMIX_DEMO_SET="Music=0.6,Safari=mute"` | Moves sliders in such a picture, by app name |
| `DOTMIX_PHASE=0…1` | The moment of the meters' rise and fall such a picture shows; 0 and 1 are the same |
| `DOTMIX_UPDATE_DEMO=<state>` with `DOTMIX_CAPTURE_UPDATE=<png>` | A picture of the update window with a made-up release |
| `DOTMIX_UPDATE_FEED=<json or address>` | A made-up answer in place of GitHub's |
| `DOTMIX_PERMISSION=granted`, `denied`, `unknown` | Stands in for macOS's answer in a scratch home |
| `DOTMIX_SET="key=value,…"` | Settings for one run, not saved |
| `DOTMIX_SCALE=2` | Pictures at that scale whatever the screen |
| `DOTMIX_STILL=1` | No motion, so a picture shows the settled state |
| `DOTMIX_MENU=on` | The menu bar item even in a scratch home |
| `DOTMIX_PLAY_MUTE=whenTapped` | Silence an app only while its sound is being read |
| `--list` | Prints what the audio system knows, sorted into apps, and exits. Reads only |
| `--self-test <name>` | Runs a check and exits |

## Icon and packaging

`swift Scripts/make-icon.swift Resources` draws the icon in code and writes `Resources/AppIcon.icns` and
`docs/icon.png`. Every size is drawn at that size.

`Scripts/package.sh` builds `dist/Dotmix-<version>.dmg`: an Apple silicon build, signed with Developer ID and
the hardened runtime, notarized and stapled, in a laid-out image that is itself signed, notarized and stapled.
The app needs no entitlements: taking in another app's sound is guarded by the user's own yes. The notary
profile's name comes from `NOTARY_PROFILE` in the environment, then the untracked `Scripts/local.env`. The
image's window is drawn by `Scripts/make-dmg-background.swift` and laid out by `Scripts/make-dmg-layout.swift`.
