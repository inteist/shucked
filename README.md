<p align="center">
  <img src="shucked.png" alt="Shucked Logo" width="400">
</p>

# Shucked

`shucked` is a lightweight macOS command-line utility written in Swift that allows you to programmatically toggle your Macbook's built-in display on or off.

It is designed for users who want to run their Macbooks in "clamshell mode" but with the lid open (hence "**shucked**") to keep your Macbook cool, use the built-in keyboard/trackpad, or use the FaceTime camera) while directing all windows, workspace spaces, and desktop rendering exclusively to external monitors.

---

## Features

- **Toggle Display State**: Seamlessly disable or enable your built-in display.
- **Safety Checks**: Automatically refuses to disable the built-in screen if no active external display is detected, preventing accidental blackouts.
- **State Persistence**: Saves the last known display ID to handle display disappearance when disabled.
- **Easy Recovery**: Built-in fallback mechanisms and command-line overrides to recover your screen state.

---

## Installation & Deployment

### Quick Compilation

You can compile the Swift source file directly using the Swift compiler:

```bash
swiftc shucked.swift -o shucked
```

### Automation with Nash

If you use [Nash](https://nashterm.com), you can use the configured tasks in `.nash.toml`:

---

## Usage

```text
Usage:
  shucked [toggle|on|off|status] [--display-id <id>]
  shucked <command> [display-id]
  shucked --help
  shucked --usage
  shucked --version
```

### Commands

| Command  | Description                                                                                     |
| :------- | :---------------------------------------------------------------------------------------------- |
| `toggle` | Toggles the built-in display state. (Default command if none provided)                          |
| `on`     | Reconnects/enables the built-in display.                                                        |
| `off`    | Disconnects/disables the built-in display. _Refuses to run without an active external monitor._ |
| `status` | Prints the current state of the built-in display.                                               |

### Options

- `-d, --display-id <id>`: Override the built-in display ID.
- `-h, --help`: Show help text.
- `-v, --version`: Show version details.

### Examples

```bash
# Toggle the built-in display
shucked

# Check display status
shucked status

# Turn the display off (requires an active external display)
shucked off

# Turn the display back on
shucked on

# Force reconnect using display ID 1
shucked on 1
```

---

## How It Works

macOS does not provide a public, documented API to disable individual displays. To achieve this, `shucked` dynamically loads private functions from macOS system frameworks at runtime:

1. **Private APIs**: It loads `CGSConfigureDisplayEnabled` (from CoreGraphics/SkyLight) or `SLSConfigureDisplayEnabled` (from SkyLight) using dynamic loading (`dlopen`/`dlsym`).
2. **Display Configuration**: It opens a configuration session using `CGBeginDisplayConfiguration`, applies the enabled/disabled state via the private function, and commits it using `CGCompleteDisplayConfiguration` for the current session.

---

## Nuances & Pitfalls

> [!IMPORTANT]
> **1. Display Disappearance from APIs**
> When a display is disabled via `CGSConfigureDisplayEnabled`, macOS removes it entirely from the list of online displays returned by `CGGetOnlineDisplayList`. Because of this:
>
> - `shucked` cannot query the disabled screen's ID using standard APIs once it is off.
> - To solve this, `shucked` writes the active built-in display's ID to `~/.shucked_builtin_id` whenever it is visible.
> - If that file is missing or you need to recover a disabled display on a fresh system, `shucked` will fall back to display ID `1` or allow you to pass the ID manually (e.g., `shucked on 1`).

> [!WARNING]
> **2. Private API Stability & macOS Updates**
> `shucked` relies on private, undocumented macOS APIs (`CGSConfigureDisplayEnabled` / `SLSConfigureDisplayEnabled`). Apple regularly modifies private frameworks:
>
> - In older macOS versions, `CoreDisplay_Display_SetUserEnabled` was the standard method; this is no longer exported.
> - While `CGSConfigureDisplayEnabled` is currently stable, future macOS updates may rename, deprecate, or restrict access to this symbol. If this happens, the tool will exit with an error.

> [!WARNING]
> **3. Display ID Instability**
> macOS display IDs are not guaranteed to be persistent. They can change after:
>
> - Rebooting the system.
> - Reconnecting monitors or changing cables/dongles.
> - macOS system updates.
>
> If the display ID changes while your built-in display is disabled, the cached ID in `~/.shucked_builtin_id` will be stale. The toggle command might behave unexpectedly. In this case, use the explicit recovery command:
>
> ```bash
> shucked on 1
> ```
>
> _(Or supply the actual current display ID if known)._

> [!CAUTION]
> **4. Screen Blackout Risk & Emergency Recovery**
> Although `shucked` includes safety logic to prevent turning off the built-in display if no external monitors are active, you could still experience a blackout if:
>
> - The external display goes into deep sleep or disconnects immediately after running the command.
> - The private API call succeeds but causes display subsystem confusion.
>
> **How to recover if your screens go black:**
>
> 1. **Lid Close/Open**: Close your MacBook lid to force clamshell mode, then reopen it. macOS should re-detect and re-enable the built-in panel.
> 2. **Blind Command**: Press `Command + Space` (Spotlight), type `terminal`, press `Enter`, and blind-type:
>    ```bash
>    shucked on
>    ```
>    or
>    ```bash
>    shucked on 1
>    ```
> 3. **Disconnect External Monitors**: Unplug all external monitors. macOS should automatically re-enable the built-in display as a fail-safe.
> 4. **SSH Access**: If you have SSH enabled, log in from another device and run `shucked on` or `shucked on 1` remotely.

## All Else Fails

You can use:

```bash
sudo killall -HUP WindowServer
```

This will force the WindowServer to restart, which should reinitialize all displays. However, this is a last resort, it will force a logout but in most cases, it will get you back to where you were upon login.
