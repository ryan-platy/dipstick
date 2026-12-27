# Dipstick

Check your Claude usage at a glance, right from your taskbar or menu bar.

- Your current session and weekly limits, with reset times
- Use by product: Claude Code, chats and more
- An optional desktop widget you can move, resize and keep on top
- Turns amber, then red, as you near a limit

![Details](docs/screenshots/popover.png) ![Desktop widget](docs/screenshots/widget.png)

Unofficial. Not made by Anthropic.

## What you need

- Claude Code, signed in on the same computer
- Windows 10 or 11 with Python 3.10 or later, or a Mac with macOS 13 or later

## Install on Windows

1. Download or clone this repo.
2. Open a terminal in the `windows` folder.
3. Run `pip install -r requirements.txt`.
4. Run `pythonw dipstick.pyw`.

A number appears in the tray. Click it for details.

### Start with Windows

1. Press **Win+R**, type `shell:startup` and press **Enter**.
2. Right-click in the folder and choose **New** > **Shortcut**.
3. For the location, enter `pythonw "C:\path\to\windows\dipstick.pyw"`.

## Install on a Mac

See [macos/README.md](macos/README.md).

## Use it

- **Click** the number for the full breakdown.
- **Right-click** (Mac: **Options**) to show the desktop widget, keep it on top or quit.
- **Drag** the desktop widget to move it. **Click** it to expand.
- **Drag the corner** to make it bigger or smaller.

## Privacy

The app uses the Claude Code sign-in already on your computer. It talks only to Anthropic, the same way Claude Code does. Nothing is sent anywhere else, and your settings stay on your computer.

## License

MIT. See [LICENSE](LICENSE).
