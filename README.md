# Dotmix

A volume slider for every app. Free and open source, for macOS 14.4 or later on Apple silicon.

[dotmix.app](https://dotmix.app)

Click its icon in the menu bar and every app that is making sound has a line of its own: a slider, a mute button and a choice of where it plays. Turn the music down under a call, mute one browser, send a film to the headphones and leave everything else on the speakers.

![Dotmix open under the menu bar](docs/panel.png)

## Install

Download the latest disk image from [Releases](https://github.com/ysrdevs/dotmix/releases/latest), open it and drag Dotmix to Applications. It is signed and notarized.

It keeps itself up to date: once a day it asks GitHub which version is the newest and shows what changed when there is a new one. A new version is installed only when you press Install, and only if macOS confirms it is Dotmix, signed by its developer and notarized by Apple.

## Using it

- **Drag** a slider, or scroll over it. Double-click it to go back to 100%.
- Up to the mark is quieter than the app plays. Past it is **louder**, up to twice as loud, kept from distorting.
- The **speaker** button mutes an app. The **arrows** button sends it to other speakers or headphones.
- The top line is the Mac's own output and volume.
- Right-click a line for Mute and Back to 100%. Right-click the menu bar icon for Open at Login, the dot colour, updates and Quit.

What you choose for an app is remembered and is in effect the next time that app makes a sound.

## How it works

Dotmix installs no audio driver and changes nothing about the Mac's sound setup. Since macOS 14.2 an app may be handed the sound another app is playing, and have the original silenced. Dotmix takes in the sound of an app you have turned down, and plays it back at the volume you set, a hundredth of a second or so later.

An app left at 100% is not touched at all. When Dotmix quits, every app has its own sound back at once.

## Privacy

macOS asks once whether Dotmix may record this Mac's audio, because that is the switch that guards one app hearing another. Dotmix records nothing and keeps nothing: sound goes in, is made quieter or louder, and goes out. There is no account and no analytics.

The one thing it asks the network is which version is newest, from GitHub, once a day. That can be switched off in the menu bar icon's menu.

## Build

```bash
Scripts/build.sh release --run
```

Needs Xcode's command line tools (Swift 6). `Scripts/package.sh` builds the notarized disk image, and `docs/NOTES.md` explains how the app works inside and how it is checked.

## Licence

MIT.
