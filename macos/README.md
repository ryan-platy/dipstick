# Dipstick for Mac

Check your Claude usage at a glance, right from the menu bar.

![Menu bar](../docs/screenshots/menubar-light.png)

![Details](../docs/screenshots/popover.png) ![Desktop widget](../docs/screenshots/widget.png)

## What you need

- A Mac with macOS 13 or later
- Claude Code, signed in on the same Mac
- Xcode or the Command Line Tools (run `xcode-select --install` once)

## Install on a Mac

1. Download or clone this repo.
2. Open Terminal in the `macos` folder.
3. Run `./build.sh install`.
4. Open **Dipstick** from your Applications folder.

A gauge and a number appear in the menu bar. Click them for details.

The first time, macOS asks to let the app use your Claude Code sign-in. Click **Always Allow**.

## Use it

- **Click** the number for the full breakdown.
- **Refresh now** updates the numbers.
- **Options** shows the desktop widget, keeps it on top, changes the size or quits.
- **Drag** the desktop widget to move it. **Click** it to expand.
- **Drag the corner** to make it bigger or smaller.

## Start at login

1. Click the number in the menu bar.
2. Choose **Options** > **Open at login**.

## Uninstall

1. Click the number, then choose **Options** and turn off **Open at login**.
2. Choose **Options** > **Quit**.
3. Drag **Dipstick** from Applications to the Trash.
