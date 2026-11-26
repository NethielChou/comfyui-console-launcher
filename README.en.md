# ComfyUI Console Launcher

[![](https://img.shields.io/badge/powered_by-dsh-4D6BFE?style=flat-square&logo=deepseek&logoColor=white)](https://github.com/deepseek-ai/deepseek-harness)

[中文说明](README.md) · **English**

A desktop control panel for [ComfyUI](https://github.com/comfyanonymous/ComfyUI) that **hides the black console window** behind a dark WPF UI. Start / stop / restart the server, open the web UI, watch logs, and switch to low-VRAM mode — all with buttons.

Zero third-party dependencies — only **Windows PowerShell 5.1 + WPF** that ship with Windows.

![Running](screenshots/running.png)

---

## Why

ComfyUI's official launch script leaves a black console window open:

- Closing the window kills the server — easy to do by accident.
- Reading logs means scrolling in that console.
- Switching to low-VRAM mode means editing the `.bat` by hand.
- No clear signal whether the server is actually up.

This launcher hides the console entirely and puts everything behind one panel.

## Features

| Feature | Description |
|---|---|
| Hidden background start | Server runs in a hidden `cmd.exe`; no black window, closing the panel won't stop it |
| Start / stop / restart | One click, with automatic cleanup of stale processes |
| Readiness detection | Polls `127.0.0.1:8188` until listening, up to 300 s, with a live progress bar |
| Low-VRAM mode | Dropdown toggles `--lowvram`; the choice is remembered |
| Live log | Last 28 lines refreshed every 3 s, colourised by INFO / WARN / ERROR |
| VRAM monitor | Reads `nvidia-smi` and shows a progress bar |
| Queue status | Live count of running / pending tasks |
| Open web UI | One click to `http://127.0.0.1:8188` |
| CLI mode | `-Action start/stop/restart/status/open/log` for scripting |

### Three safety features

1. **Queue check before stopping** — if tasks are running or queued, a confirmation dialog appears first, so you never kill a render by accident.
2. **Single-instance protection** — double-clicking repeatedly won't spawn multiple panels; the second launch brings the existing window to front.
3. **External instance warning** — if the server was started some other way (so its log isn't visible here), an amber banner appears with a "restart and take over" button.

## Screenshots

| Stopped | Low-VRAM mode |
|---|---|
| ![Stopped](screenshots/stopped.png) | ![Low VRAM](screenshots/lowvram.png) |

| Queue confirmation | External instance warning |
|---|---|
| ![Queue confirm](screenshots/queue-confirm.png) | ![External instance](screenshots/external-banner.png) |

## Requirements

- Windows 10 / 11
- Windows PowerShell 5.1 (built in)
- A working ComfyUI install (typically with `main\run_nvidia_gpu.bat`)

## Installation

1. Download `ComfyUI-Console.ps1` and `ComfyUI-Console.bat` from the [latest release](https://github.com/NethielChou/comfyui-console-launcher/releases)
   (or grab the Chinese-named `ComfyUI控制台.ps1` / `ComfyUI控制台.bat` straight from the repo — the ASCII names exist purely for cross-platform download compatibility; the script does not depend on its own filename)
2. Put both files in your **ComfyUI root directory** — the folder that contains `main\run_nvidia_gpu.bat`.

```
Your ComfyUI\
├── main\
│   └── run_nvidia_gpu.bat      ← your existing launch script (left untouched)
├── ComfyUI控制台.ps1            ← put here
└── ComfyUI控制台.bat            ← put here
```

3. Double-click `ComfyUI控制台.bat`.

> The filenames are Chinese by design (the UI is Chinese). The `.bat` is the entry point; keep both files together.

### Output directory (optional)

The launcher resolves your output directory in this order:

1. `output_dir=` in `logs\console_config.txt`
2. Parsed from the `--output-directory` argument in `main\run_nvidia_gpu.bat` (supports `%VAR%` expansion)
3. Falls back to `main\ComfyUI\output`

To set it explicitly, create `logs\console_config.txt`:

```ini
output_dir=D:\MyComfyOutput
```

### How low-VRAM mode works

The first time you pick low-VRAM mode, the launcher generates `main\run_nvidia_gpu_lowvram.bat` — a copy of your existing launch script with exactly one change: `--lowvram` added to the python line.

Your original `run_nvidia_gpu.bat` is never modified.

## Command-line mode

```powershell
# Status (read-only, safe)
powershell -NoProfile -ExecutionPolicy Bypass -File "ComfyUI控制台.ps1" -Action status

# Start / stop / restart
... -Action start   -Mode normal
... -Action start   -Mode lowvram
... -Action restart -Mode lowvram
... -Action stop

# Open web UI / open log
... -Action open
... -Action log
```

Machine-readable output lines:

```
port8188=True
pid=19704
mode=lowvram
url=http://127.0.0.1:8188
output=Z:\...\ComfyUI-成品
log=E:\...\logs\comfyui_console.log
```

Exit codes: `0` success, `1` failure. In CLI mode errors go to stderr — nothing blocks waiting for a dialog.

## FAQ

**Double-click does nothing / window flashes and closes?**
Make sure the `.ps1` and `.bat` sit side by side, and that this folder contains `main\run_nvidia_gpu.bat`.

**It says the server was started by an external launcher?**
The server was started some other way, so its log isn't visible here. Click "restart and take over" in the panel.

**Startup timed out?**
Click the log button and read the last few dozen lines of `logs\comfyui_console.log`. Common causes: model/node loading failure, insufficient VRAM, port already in use. For large models, try low-VRAM mode.

**Does closing the panel stop the server?**
No. The panel is only a UI. Use "stop" to shut the server down.

**Log location:** `logs\comfyui_console.log` (rotated to `.old` before startup once it exceeds 50 MB)

## Implementation notes

- **UI**: WPF / XAML, dark theme, DPI-aware, 1 s `DispatcherTimer` polling, long operations never block the UI thread
- **Backend**: hidden `cmd.exe` runs the launch script with output redirected to a log; `< nul` makes the trailing `pause` exit immediately
- **Log decoding**: ComfyUI writes UTF-8 while the bat file's own Chinese is GBK — the same file mixes both encodings, so each line is sniffed individually and ANSI colour codes are stripped
- **Readiness**: the only criterion is that `127.0.0.1:8188` is listening

## Known limitations

- Windows only (requires PowerShell 5.1 + WPF)
- Port is fixed at 8188 (the ComfyUI default)
- Log rotation is checked at startup only, never while running
- No long-running soak test performed yet

## License

[MIT](LICENSE)

---

> Not affiliated with the ComfyUI project. This is an independent wrapper.