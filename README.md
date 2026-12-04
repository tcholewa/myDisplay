# myDisplay

Lightweight, native macOS (Apple Silicon) headless background daemon and CLI that intercepts macOS brightness keys and adjusts connected external monitors over hardware **DDC/CI** (`IOAVService` I2C), with a native-style translucent brightness HUD overlay.

- **Headless**: No Dock icon, no menu bar icon — runs silently via a `LaunchAgent`.
- **Native feel**: 16-segment translucent HUD (`NSPanel` + `NSVisualEffectView`), 1/16 standard steps, and `Option + Shift` 1/64 fine steps.
- **Multi-display aware**: Controls the display under the mouse cursor (falling back to the main display), while passing built-in Mac display events through to macOS natively.
- **Hardware DDC/CI**: Communicates directly with external monitors via Apple Silicon `IOAVService` I2C (`VCP 0x10` Luminance) with coalesced background writes for smooth key-repeat response.

## Requirements

- Apple Silicon Mac (`arm64`) running macOS 14 or newer
- Swift 6 / Xcode command-line tools (to build from source)
- External monitor with DDC/CI enabled in its OSD settings
- macOS **Accessibility** permission granted to `MyDisplay.app`

## Build & Install

```bash
./scripts/build-app.sh
```

This builds the release binary, packages a headless bundle at `/Applications/MyDisplay.app` (`LSUIElement = true`) with the app icon, signs it (automatically using the first `Apple Development` or `Developer ID Application` certificate found in your Keychain so Accessibility permissions survive rebuilds, or falling back to ad-hoc signing), and symlinks `~/.local/bin/mydisplay`.

Optional build environment overrides:

- `CODESIGN_IDENTITY` — Specify an exact Keychain signing identity (useful if you have multiple certificates), or set `CODESIGN_IDENTITY="-"` to force ad-hoc signing.
- `APP_BUNDLE_PATH` — Override the install destination (default: `/Applications/MyDisplay.app`, e.g. `APP_BUNDLE_PATH="$HOME/Applications/MyDisplay.app"` if `/Applications` is not writable). When installing to a custom path, pass `--binary "$APP_BUNDLE_PATH/Contents/MacOS/myDisplay"` to `mydisplay install`.

### 1. Grant Accessibility Permission

```bash
~/.local/bin/mydisplay permissions
```

Enable **MyDisplay** under **System Settings -> Privacy & Security -> Accessibility**.
If `MyDisplay` does not appear automatically in the list, click **`+`** and select `/Applications/MyDisplay.app`.

> **Note on ad-hoc signing**: If built without a Keychain signing certificate, macOS pins Accessibility to the binary's `cdhash`. After rebuilding, remove (`-`) and re-add (`+`) `/Applications/MyDisplay.app` in Accessibility settings. With an `Apple Development` certificate in Keychain, `build-app.sh` signs with a certificate-anchored requirement so permissions persist across rebuilds.

### 2. Install & Start Background LaunchAgent

```bash
~/.local/bin/mydisplay install
~/.local/bin/mydisplay status
```

Confirm `status` reports `Daemon tap: ACTIVE`.

## Keyboard Controls

| Input | Behavior |
|---|---|
| Brightness Down / Up (`F1`/`F2` media keys, `F14`/`F15`, virtual keycodes `145`/`144`) | Adjusts external monitor under cursor by 1/16 step (`6.25%`) |
| `Option + Shift` + Brightness Down / Up | Fine adjustment by 1/64 step (1/4 HUD segment) |
| `Option` + Brightness key | Passed through to macOS (opens Display Settings) |
| Cursor on built-in display | Passed through to macOS native brightness control |

## CLI Reference

```bash
mydisplay [daemon]                         # Run headless background daemon
mydisplay list                             # List online displays and live DDC/CI brightness
mydisplay get [--display <id|name>]        # Read current hardware brightness
mydisplay set <0-100> [--display <id|name>] # Set hardware brightness percentage
mydisplay up [--fine] [--display <id|name>] # Increase brightness by one step
mydisplay down [--fine] [--display <id|name>] # Decrease brightness by one step
mydisplay permissions                      # Prompt Accessibility for MyDisplay.app & open Settings
mydisplay debug-keys                       # Print live CGEventTap key/media events (Ctrl+C to stop)
mydisplay install [--binary <path>]        # Install & start LaunchAgent at login
mydisplay uninstall                        # Stop & remove LaunchAgent
mydisplay restart                          # Restart running LaunchAgent
mydisplay status                           # Show LaunchAgent & daemon tap status
```

## Development & Testing

```bash
swift test
```

### Architecture

- `Sources/CAppleSiliconDDC/` — C declarations for private `IOKit` `IOAVService` functions (`IOAVServiceCreateWithService`, `IOAVServiceReadI2C`, `IOAVServiceWriteI2C`, `IOAVServiceCopyEDID`).
- `Sources/MyDisplayCore/` — Testable core library: VESA DDC/CI 1.1 packet codec (`DDCPacket`), 128-byte EDID parser (`EDIDParser`), 16/64-grid stepping (`BrightnessMath`), Apple Silicon `DCPAVServiceProxy` + `AppleCLCD2` discovery (`AppleSiliconDDC`), coalescing display controller (`DisplayManager`), and LaunchAgent manager (`LaunchAgentManager`).
- `Sources/myDisplay/` — Headless `NSApplication` daemon, global `CGEventTap` (`BrightnessKeyTap`), native translucent `NSPanel` overlay (`BrightnessHUD`), and CLI entry point (`main.swift`).
- `Tests/MyDisplayCoreTests/` — Unit tests for DDC/CI framing/checksums, EDID decoding, brightness stepping, and LaunchAgent plist generation.

## Troubleshooting

- **`Daemon tap: WAITING FOR ACCESSIBILITY`**: Check `~/Library/Logs/myDisplay.log`. Ensure `/Applications/MyDisplay.app` is enabled in **System Settings -> Privacy & Security -> Accessibility**, then run `~/.local/bin/mydisplay restart`.
- **Inspecting keyboard events**: Run `~/.local/bin/mydisplay debug-keys` and press your brightness keys to inspect the raw `NX_SYSDEFINED` and `keyDown` codes sent by your keyboard.
- **No external DDC/CI display found**: Run `~/.local/bin/mydisplay list` and verify DDC/CI is enabled in your monitor's on-screen menu (and note that some USB-C/HDMI hubs block I2C/DDC traffic).

## License

MIT — see [LICENSE](LICENSE).
