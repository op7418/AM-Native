# Angry Miao AM INFINITY 8K MOUSE (AM30) — HID Feature Report Protocol Specification

## 1. Sources & Verification Status

All protocol details below are classified into two explicit tiers:

- **[VERIFIED — AM30 Official]** Directly extracted from Angry Miao's official production WebHID configurator JS bundle (`https://ammaster.angrymiao.com/mouse/assets/index-2fcfd48b.js`, internal codename **AM30**, product **AM Infinity .100 / AM INFINITY 8K**), which explicitly targets `VID 0x3151`, `PID 0x5007` (2.4GHz dock/dongle) and `PID 0x402A` (wired mouse).
- **[VERIFIED — Hardware/Linux Driver]** Cross-verified against the open-source Linux kernel driver [`TsFreddie/powermiao8k`](https://github.com/TsFreddie/powermiao8k/blob/main/src/powermiao8k.c) specifically built and tested on `0x3151:0x5007`.
- **[UNVERIFIED — Opcode Only / Needs Read-Only Probe]** Commands whose request opcodes exist in the AM30 bundle's command table (`ar` / `Go`), but whose response layouts are not parsed by the web UI (or behavior on `0x3151:0x5007` vs `0x3151:0x402A` should be confirmed via read-only probing first).

> **Important Note on Sibling `0x3151` Royuan Mice:** Other `0x3151` (Yichip / Royuan) mice (e.g., Ajazz AJ-series in `Aiacos/ajazz-control-center`) use a *different* command numbering scheme (`0x21` DPI, `0x22` polling, `0x30` RGB, Report ID `0x05`). **Do NOT use generic Ajazz/Royuan `0x3151` opcodes on the AM INFINITY 8K** — Angry Miao's AM30 firmware uses its own dedicated command set documented below.

---

## 2. USB Identifiers & HID Transport

**[VERIFIED — AM30 Official & `powermiao8k`]**

| Device Mode | VID | PID | Internal Role (`target`) | Notes |
|---|---|---|---|---|
| 2.4GHz Dock / Dongle (Normal) | `0x3151` (`12625`) | `0x5007` (`20487`) | `dongle` | Supports direct dock commands + 6-step RF forwarding to mouse |
| Mouse Wired (Normal) | `0x3151` (`12625`) | `0x402A` (`16426`) | `mouse` | Direct mouse commands; `powermiao8k` notes `0xF7` dock telemetry is not exposed here |
| Mouse USB Bootloader | `0x3151` (`12625`) | `0x402B` (`16427`) | `mouse` (boot) | Firmware upgrade only |
| Dongle USB Bootloader | `0x3151` (`12625`) | `0x402E` (`16430`) | `dongle` (boot) | Firmware upgrade only |

### HID Interface Selection
Preferred vendor collections (in order):
1. `UsagePage = 0xFFFF` (`65535`), `Usage = 0x02` *(primary vendor Feature Report interface — HID interface 2 / `input2`)*
2. `UsagePage = 0xFFFF` (`65535`), `Usage = 0x01`
3. `UsagePage = 0xFF01` (`65281`), `Usage = 0x01`

### Transport Rules
- **Report Type:** HID Feature Report (`SET_FEATURE` / `GET_FEATURE`), **64-byte payload** (`Rr = 64`), **Report ID `0x00`** (unnumbered report).
- **OS Buffer Framing (`hidapi` / macOS IOKit / Linux `hidraw`):**
  - When calling `hid_send_feature_report` / `hid_get_feature_report` (or Linux `hid_hw_raw_request`), prepend `0x00` as byte 0 for a 65-byte buffer (`[0x00, b0, b1, ..., b63]`).
  - When reading back: if 65 bytes are returned and `buf[0] === 0x00`, strip `buf[0]` so the protocol payload is indexed `0..63`. (In Linux `powermiao8k.c`, `GET_FEATURE` with reportNum `0xF7` returns the 64 wire bytes starting at `buf[0]` directly, so offsets match 0-indexed payload offsets.)
- **Timing & Retries:**
  - Wait `30 ms` (default; `50 ms` in `powermiao8k`) between `SET_FEATURE` and `GET_FEATURE`.
  - If `GET_FEATURE` returns all zeros (`64 × 0x00`), retry up to 3 times with `30 ms × attempt` backoff.
  - Wait `5 ms` after each completed transaction before issuing the next command.
- **Unsolicited Flash Busy Input Report:**
  - The device may send an Input Report where `buf[0] === 0x0F && buf[2] === 0x00`:
    - `buf[1] === 0x01`: Flash operation started (busy) — pause writes until ready.
    - `buf[1] === 0x00`: Flash operation finished (ready).

---

## 3. Packet Framing & Checksum Formulas

**[VERIFIED — AM30 Official]**

All payloads are zero-padded to exactly **64 bytes** (`bytes[0..63]`). The checksum helper is:
```text
checksum(slice) = (0xFF - (sum(slice) & 0xFF)) & 0xFF
```
There are **5 distinct framing formats** depending on the command:

| Format | Used By | Header / Payload Layout | Checksum Position & Range |
|---|---|---|---|
| **A. Standard Command (`Nt`)** | All read commands, `SET_PROFILE (0x05)`, `SET_CHARGE_LIGHT (0x07)`, `SET_FPS (0x62)`, `SET_DPI_BUTTON (0x63)`, `SET_PROFILE_BUTTON (0x64)`, `SET_ANGLE (0x65)`, `RESET (0x02)`, `CLEAR_BLUETOOTH (0x61)`, `GET_KEYMAP (0xD0)`, `SET_MACRO_OFFSET (0x57)` | `b[0] = cmd`<br>`b[1..6] = args` (0-padded)<br>`b[8..63] = 0x00` | `b[7] = checksum(b[0..6])` |
| **B. Read-Modify-Write 64B (`bd`)** | `SET_MOUSE_INFO (0x53)` (from `0xD3`), `SET_MOUSE_DPI (0x54)` (from `0xD4`) | Start from full 64B read response.<br>Set `b[0] = writeCmd`.<br>Mutate desired fields in `b[1..63]`. | `b[7] = checksum(b[0..6])` *(covers bytes `0..6` ONLY)* |
| **C. Extended Payload** | `CHANGE_KEY (0x50)`, `SET_MACRO (0x16)` | `b[0..6] = header`<br>`b[8..N] = data` | `b[7] = checksum(b[0..6])` |
| **D. Dongle Light (`y0`)** | `SET_DONGLE_LIGHT (0x08)` | `b[0..7] = [0x08, effect, speed, brightness, option, R, G, B]`<br>`b[9..63] = 0x00` | **`b[8] = checksum(b[0..7])`** *(NOTE: byte 8, NOT byte 7!)* |
| **E. Raw Dongle Control** | `0xF6`, `0xF7`, `0xFE`, `0xFC` | `b[0] = cmd`, optional `b[1] = arg`, rest `0x00` | **None** |

---

## 4. 2.4GHz Dock (`0x3151:0x5007`) — 6-Step Mouse Forwarding Protocol

**[VERIFIED — AM30 Official]**

When connected to the **2.4GHz dock (`0x3151:0x5007`)**:
- Commands with **`scope = dongle`** are sent **directly** to the dock (`SET_FEATURE` + optional `GET_FEATURE`).
- Commands with **`scope = mouse`** (DPI, keymap, mouse parameters, mouse battery `0xD6`, profiles, sensor angle, macros, etc.) **MUST** be forwarded through the dock using this exact 6-step sequence:

1. **Request forwarding channel:**
   `SET_FEATURE`: `[0xF6, 0x05, 0x00 × 62]` (no `GET_FEATURE`)
2. **Wait for mouse route ready (poll `0xF7` every `100 ms`, timeout `3000 ms`):**
   Send `SET_FEATURE [0xF7, 0x00 × 63]` -> wait `30 ms` -> `GET_FEATURE`.
   Ready condition:
   ```text
   resp[5] === 0x01  OR  (resp[0] === 0x00 && resp[4] === 0x00 && resp[6] === 0x02)
   ```
   - If `resp[4] === 0x01`, the mouse is **offline / asleep** — abort forwarding.
3. **Set next forwarded packet length (`64` = `0x40`):**
   `SET_FEATURE`: `[0xFE, 0x40, 0x00 × 62]` (no `GET_FEATURE`)
4. **Send the 64-byte mouse command packet:**
   `SET_FEATURE`: `<64B mouse packet>` (no immediate `GET_FEATURE`)
5. **Wait for completion / response (poll `0xF7` every `100 ms`):**
   - If **`expectResponse == false`** (write command): poll up to `3000 ms` until `routeReady(resp)` is true -> **done**.
   - If **`expectResponse == true`** (read command): poll up to `5000 ms` until:
     ```text
     resp[0] === 0x01  OR  resp[0] === mousePacket[0]
     ```
6. **Read forwarded mouse response (if `expectResponse == true`):**
   Wait `10 ms`, then send `SET_FEATURE`: `[0xFC, 0x00 × 63]` -> wait `30 ms` -> `GET_FEATURE` -> returns the 64-byte mouse response!

**Error Recovery:** Retry the whole 6-step sequence up to 3 times (`100 ms` delay between attempts). If all attempts fail, clear the channel with `SET_FEATURE`: `[0xF6, 0x00, 0x00 × 62]`.

---

## 5. Battery & Dock Spare Battery Read

**[VERIFIED — AM30 Official & `powermiao8k`]**

### 5.1 Direct Dock Status (`0xF7`, Scope: `dongle`, Format E)
- **Request:** `[0xF7, 0x00 × 63]` (no checksum)
- **Response (64 bytes, 0-indexed):**
  - `resp[0]`: status / echoed command byte during forwarding (`0x01` or echoed cmd when RF response is ready)
  - `resp[2]`: **Main mouse battery percentage (`0–100`)** *(verified in `powermiao8k.c`: `BATTERY_MAIN_OFFSET = 2`; `>100` = unknown)*
  - `resp[4]`: **Mouse RF online status** (`0x00` = online, `0x01` = offline/asleep)
  - `resp[5]`: **Forwarding route ready flag** (`0x01` = ready)
  - `resp[6]`: Secondary route state (`0x02` when ready with `resp[0]==0 && resp[4]==0`)
  - `resp[7]`: `devMode` (`0x01` when in SoC RF Boot mode)
  - `resp[8]`: `rfMode` (`0x01` when in SoC RF Boot mode)
  - `resp[10]`: **Dock spare battery percentage (`0–100`)** *(verified in both `ammaster_index.js` `a$()` and `powermiao8k.c` `BATTERY_SPARE_OFFSET = 10`; `0` or `>100` = not present/unknown; `100` = full, `1..99` = charging)*

### 5.2 Live Mouse Battery & Charging State (`0xD6`, Scope: `mouse`, Format A)
- **Request:** `Nt(0xD6)` = `[0xD6, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x29, 0x00 × 56]`
  *(Over dock `0x5007`: send via 6-step forwarding ONLY if `0xF7` reports `resp[4] === 0x00` mouse online. Over wired `0x402A`: send directly.)*
- **Response:**
  - `resp[0]`: `0xD6` (`214`)
  - `resp[1]`: Charging status — `0` = discharging/normal, `1` = charging, `2` = full
  - `resp[2]`: Valid flag (`!== 0` means battery reading is valid)
  - `resp[3]`: Mouse battery percentage (`0–100`)

---

## 6. Firmware Version & Device Info Read

**[VERIFIED — AM30 Official]**

| Command | Opcode | Scope | Format | Response Parsing | Status |
|---|---|---|---|---|---|
| `dongleUsbVersion` | `0xF0` (`240`) | `dongle` | A (`Nt(0xF0)`) | `uint16_le` at `resp[1..2]` -> `0x%04X` | Verified |
| `dongleRfVersion` | `0xFB` (`251`) | `dongle` | A (`Nt(0xFB)`) | `resp[3]` -> `RF <dec>`. *(Note: wait `500 ms` after `0xF0`; do not require `resp[0] === 0xFB`)* | Verified |
| `dongleLedVersion` | `0xAE` (`174`) | `dongle` | A (`Nt(0xAE)`) | `uint16_le` at `resp[1..2]` -> `0x%04X` | Verified |
| `mouseUsbVersion` | `0xAD` (`173`) | `mouse` | A (`Nt(0xAD)`) | `uint16_le` at `resp[1..2]` -> `0x%04X` | Verified |
| `mouseSocVersion` | `0x80` (`128`) | `mouse` | A (`Nt(0x80)`) | `uint16_le` at `resp[1..2]` -> `0x%04X` | Verified |
| `mouseId` | `0x8F` (`143`) | `mouse` | A (`Nt(0x8F)`) | Layout not parsed in web UI | Unverified payload |
| `mouseSerial` | `0xD8` (`216`) | `mouse` | A (`Nt(0xD8)`) | Layout not parsed in web UI | Unverified payload |
| `dongleSerial` | `0xD9` (`217`) | `dongle` | A (`Nt(0xD9)`) | Layout not parsed in web UI | Unverified payload |

---

## 7. DPI Read & Write

**[VERIFIED — AM30 Official]**

### 7.1 Read DPI Block (`0xD4`, Scope: `mouse`, Format A)
- **Request:** `Nt(0xD4, [profile])` where `profile` is `0..7` (AM30 UI uses `0..1`, i.e., 2 profiles).
- **Response (64 bytes, cached as RMW template for writes):**
  - `resp[0]`: `0xD4` (`212`)
  - `resp[1]`: profile index
  - `resp[2]`: **Active DPI stage index** (`0 .. dpiMax - 1`)
  - `resp[3]`: **Max enabled DPI stages** (`1 .. 8`)
  - `resp[8 + i*2 .. 9 + i*2]` (`i = 0..7`): **Stage `i` X-DPI** (`uint16_le`, range `50–26000`, step `50`)
  - `resp[24 + i*2 .. 25 + i*2]` (`i = 0..7`): **Stage `i` Y-DPI** (`uint16_le`, range `50–26000`, step `50`; equals X-DPI when X/Y sync is enabled)
  - `resp[40 + i*3 .. 42 + i*3]` (`i = 0..7`): **Stage `i` indicator LED RGB** (`R, G, B`, each `0..255`)

### 7.2 Write DPI Block (`0x54` / `SET_MOUSE_DPI`, Scope: `mouse`, Format B — Read-Modify-Write)
- **Safety Rule:** MUST read the 64-byte `0xD4` response first and mutate it in-place (`bd(prevDpi64, 0x54, mutator)`), recomputing `buf[7] = checksum(buf[0..6])`. Never send a zero-initialized `0x54` packet (would overwrite unknown header bytes).
- **Response:** None (`expectResponse = false`).

### 7.3 DPI Hardware Button Toggle (`0xE3` Read / `0x63` Write, Scope: `mouse`, Format A)
- **Read:** `Nt(0xE3)` -> `resp[1] === 1` means DPI shortcut button enabled.
- **Write:** `Nt(0x63, [enabled ? 1 : 0])` (`expectResponse = false`).

---

## 8. Mouse Performance Parameters, Polling Rate & Toggles

**[VERIFIED — AM30 Official]**

### 8.1 Performance Block (`0xD3` Read / `0x53` Write, Scope: `mouse`)
- **Read:** `Nt(0xD3)` -> returns 64-byte block (cache as RMW template).
- **Write:** `bd(prevParams64, 0x53, mutator)` (`Format B`, recompute `buf[7] = checksum(buf[0..6])`, `expectResponse = false`).

| Byte Offset | Type | Field | Values / Notes |
|---|---|---|---|
| `8` | `u8` | `currentProfile` | `0..1` (clamped to `ProfileMax - 1`) |
| `9` | `u8` | **Polling Rate** | `0x08` = 125 Hz, `0x04` = 250 Hz, `0x02` = 500 Hz, `0x01` = 1000 Hz, `0x84` (`132`) = 2000 Hz, `0x82` (`130`) = 4000 Hz, `0x81` (`129`) = 8000 Hz |
| `10` | `u8` | `usbDebounce` | Wired key debounce (ms, presets `0, 5, 10, 15, 20, 25, 30`) |
| `12` | `u8` | `rippleCorrection` | Ripple control (`0` = off, `1` = on) |
| `14` | `u8` | `buttonChangeTime` | Button change time |
| `15` | `u8` | `wheelToButton` | Wheel-to-button delay |
| `16` | `u8` | `buttonToWheel` | Button-to-wheel delay |
| `17`, `18` | `u8` | `profileMax` | Max profile index (used during factory default restore) |
| `40..41` | `u16_le` | `sleepBt` | BT stage-1 sleep time in seconds (`15–65535`; `65535` = never) |
| `42..43` | `u16_le` | `sleepBt2` | BT stage-2 deep sleep time in seconds |
| `44..45` | `u16_le` | `sleep24G` | 2.4GHz stage-1 sleep time in seconds (`15–65535`; `65535` = never) |
| `46..47` | `u16_le` | `sleep24G2` | 2.4GHz stage-2 deep sleep time in seconds |
| `52` | `u8` | `lod` (Lift-Off Distance) | Lift-off distance level (`0`, `1`, `2`, etc.) |
| `53` | `u8` | `angleSnap` | Bit 0 (`val & 1`): Angle snapping (`0`/`1`) |
| `54..56` | `u8[3]` | `charLight` (Mouse LED) | Mouse charging LED color `(R, G, B)` |
| `57..59` | `u8[3]` | `charEndLight` (Mouse LED) | Mouse charged/full LED color `(R, G, B)` |
| `60` | `u8` | `charLightSwitch` | Mouse LED switch (`0` = off, `1` = on) |
| `61` | `u8` | `rfDebounce` | 2.4GHz wireless debounce (ms) |
| `62` | `u8` | `btDebounce` | Bluetooth debounce (ms) |
| `63` | `u8` | `motionSync` | Bit 0 (`val & 1`): Motion Sync (`0`/`1`) |

### 8.2 Standalone Mouse Settings (Scope: `mouse`, Format A)

| Setting | Read Cmd | Write Cmd | Payload / Value |
|---|---|---|---|
| **Active Profile** | `Nt(0x85)` -> `resp[1]` = profile, `resp[2]` = max | `Nt(0x05, [profile, profileMax])` | `profile`: `0..7` (`< profileMax`), `profileMax`: `1..8` (UI uses `2`). After switching profile, AM Master polls `0x85` at `250/400/600 ms` to verify, then sends `Nt(0x62, [0])` to turn off FPS mode. |
| **Sensor Angle** | `Nt(0xE5)` -> `int8(resp[1])` | `Nt(0x65, [angle & 0xFF])` | Signed int8 `-90 .. +90` degrees |
| **FPS / Performance Mode** | `Nt(0xE2)` -> `resp[1] === 1` | `Nt(0x62, [on ? 1 : 0])` | `0` = off, `1` = on |
| **Profile Combo Button** | `Nt(0xE4)` -> `resp[1] === 1` | `Nt(0x64, [on ? 1 : 0])` | Forward + Back + Middle combo to switch profile |
| **Factory Reset** | — | `Nt(0x02)` | Resets mouse settings (`writeAttempts = 1`) |
| **Clear Bluetooth Pairing** | — | `Nt(0x61)` | Clears BT pairings |

---

## 9. Button Mapping Read & Write

**[VERIFIED — AM30 Official]**

### 9.1 Physical Key IDs & Keymap Offsets
- **Read Keymap (`GET_KEYMAP = 0xD0`, Scope: `mouse`, Format A):**
  - **Request:** `Nt(0xD0, [profile, matrixIndex])` where `profile` is `0..7` and `matrixIndex` is `0` (`0..3`).
  - **Response:** 64-byte raw keymap table (do NOT require `resp[0] === 0xD0` — byte 0 is already key 0's first byte!).
  - Each physical button occupies **4 consecutive bytes** at fixed offset `d$[keyId]`:

| `keyId` | Button | Offset in `0xD0` Response | Default 4-Byte Action |
|---|---|---|---|
| `0` (`0x00`) | Left Click | `0..3` | `[0x01, 0x00, 0xF0, 0x00]` |
| `1` (`0x01`) | Right Click | `4..7` | `[0x01, 0x00, 0xF1, 0x00]` |
| `2` (`0x02`) | Middle Click | `8..11` | `[0x01, 0x00, 0xF2, 0x00]` |
| `3` (`0x03`) | Forward | `12..15` | `[0x01, 0x00, 0xF4, 0x00]` |
| `4` (`0x04`) | Back | `16..19` | `[0x01, 0x00, 0xF3, 0x00]` |
| `14` (`0x0E`) | Scroll Up | `56..59` | `[0x01, 0x00, 0xF5, 0x01]` |
| `15` (`0x0F`) | Scroll Down | `60..63` | `[0x01, 0x00, 0xF5, 0xFF]` |

### 9.2 Write Single Button (`CHANGE_KEY = 0x50`, Scope: `mouse`, Format C)
- **Packet (64 bytes):**
  - `b[0..6] = [0x50, profile & 0xFF, keyId & 0xFF, 0x00, 0x00, 0x00, 0x00]`
  - `b[7] = checksum(b[0..6])`
  - `b[8..11] = action[0..3]`
  - `b[12..63] = 0x00`
- **Safety & Verification:**
  - Never disable the last remaining Left Click (`[0x01, 0x00, 0xF0, 0x00]`).
  - AM Master verifies by reading back `0xD0` after `250 / 400 / 600 ms` (note: firmware may report scroll wheel as either `0xF5` or `0xF9` in `action[2]`, both are equivalent).

### 9.3 4-Byte Action Encodings (`action[0..3]`)

| Action Type | `action[0]` | `action[1]` | `action[2]` | `action[3]` | Notes |
|---|---|---|---|---|---|
| **Disabled** | `0x00` | `0x00` | `0x00` | `0x00` | — |
| **Mouse Button** | `0x01` | `0x00` | `0xF0`–`0xF4` | `0x00` | `0xF0`=Left, `0xF1`=Right, `0xF2`=Middle, `0xF3`=Back, `0xF4`=Forward |
| **Scroll Wheel** | `0x01` | `0x00` | `0xF5` (or `0xF9`) | `0x01` / `0xFF` | `0x01`=Up, `0xFF`=Down |
| **Single Keyboard Key** | `0x00` | `hidKey` (`0x04`–`0xE7`) | `0x00` | `0x00` | Standard USB HID Keyboard Usage ID |
| **Key + 1 Modifier** | `0x00` | `0x00` | `mod1` (`0xE0`–`0xE3`) | `hidKey` (`0x04`–`0xE7`) | `0xE0`=Ctrl, `0xE1`=Shift, `0xE2`=Alt, `0xE3`=Win/Cmd |
| **Key + 2 Modifiers** | `0x00` | `mod1` (`0xE0`–`0xE3`) | `mod2` (`0xE0`–`0xE3`) | `hidKey` (`0x04`–`0xE7`) | Modifiers must be distinct |
| **Media / Consumer** | `0x03` | `0x00` | `usage` | `0x00` | `0xE9`=Vol+, `0xEA`=Vol-, `0xE2`=Mute, `0xCD`=Play/Pause, `0xB6`=Prev, `0xB5`=Next, `0xB7`=Stop, `0x83`=Player, `0x92`=Calc, `0x8A`=Mail, `0x94`=MyPC, `0x27`=Refresh, `0x21`=Search, `0x23`=Home, `0x6F`=Bright+, `0x70`=Bright- |
| **DPI Control** | `0x14` (`20`) | `0x00` | `0x00`/`0x01`/`0x02` | `0x00` | `0x00`=Cycle, `0x01`=Up, `0x02`=Down |
| **Fire / Rapid Click** | `0x0B` (`11`) | `keyCode` | `intervalMs` (`1–255`) | `repeat` (`1–255`) | `keyCode`: HID key `0x04–0xE7` or mouse `0xF0–0xF4` |
| **Macro Trigger** | `0x09` | `playMode` (`0..2`) | `macroId` (`0..19`) | `0x00` | `playMode`: `0`=repeat N times, `1`=toggle loop, `2`=while held |

---

## 10. Macros (Read/Write)

**[VERIFIED — AM30 Official]**

- **Write Macro (`SET_MACRO = 0x16`, Scope: `mouse`, Format C):**
  - Payload buffer (max 256 bytes, max 62 steps):
    - First 2 bytes: `repeatCount` (`uint16_le`, `1–65535`).
    - Each step:
      - If `delay === 0 || delay >= 128`: 4 bytes `[code, pressed ? 0x80 : 0x00, delay_lo, delay_hi]`
      - Else (`1 <= delay <= 127`): 2 bytes `[code, delay | (pressed ? 0x80 : 0x00)]`
      - `code`: HID keycode `4..244`.
  - Split buffer into 56-byte pages (`pageIdx = 0..N-1`), wait `500 ms` between pages:
    - `b[0..6] = [0x16, macroId (0..19), pageIdx, chunkLen, isLast ? 1 : 0, 0x00, 0x00]`
    - `b[7] = checksum(b[0..6])`
    - `b[8..8+chunkLen-1] = chunkData`
- **Macro Offsets (`0xD7` Read / `0x57` Write, Scope: `mouse`, Format A):**
  - Read: `Nt(0xD7)` -> `timeOffset = uint16_le(resp[1..2])`, `xyOffset = uint16_le(resp[3..4])`.
  - Write: `Nt(0x57, [time_lo, time_hi, xy_lo, xy_hi])`.
- **Read Macro (`GET_MACRO = 0x96`, Scope: `mouse`):** Opcode defined in `Go`, response framing **[UNVERIFIED]**.

---

## 11. Lighting Read & Write (Dock & Mouse)

**[VERIFIED — AM30 Official]**

### 11.1 Dock RGB Light Effect (`0x88` Read / `0x08` Write, Scope: `dongle`)
- **Read (`0x88`, Format A):**
  - Request: `Nt(0x88)`
  - Response:
    - `resp[1]`: `effect` (`0`=Off, `1`=Always On, `2`=Breathing, `3`=Neon, `4`=Light Wave, `5`=Marquee, `6`=Ring, `7`=Buffer, `8`=Chase)
    - `resp[2]`: `speed` (`0..4`, protocol is inverted vs UI speed `1..5`: `0` = fastest, `4` = slowest; set to `0` for effects `0` and `1`)
    - `resp[3]`: `brightnessLevel` (`0..4`, maps linearly to `0%..100%`)
    - `resp[4]`: `option` (color preset index `0..6`, or `7` for custom RGB: `0`=Red `#FF0000`, `1`=Orange `#FF8800`, `2`=Yellow `#FFFF00`, `3`=Green `#00FF00`, `4`=Cyan `#00FFFF`, `5`=Blue `#0000FF`, `6`=Purple `#8800FF`, `7`=Custom RGB)
    - `resp[5..7]`: `(R, G, B)` custom color
- **Write (`0x08`, Format D — WATCH THE CHECKSUM BYTE!):**
  - `b[0..7] = [0x08, effect, speed, brightnessLevel, option, R, G, B]`
  - **`b[8] = checksum(b[0..7])`** *(8-byte header, checksum at byte 8!)*
  - `b[9..63] = 0x00`

### 11.2 Dock Charge / Indicator Light Switch (`0x87` Read / `0x07` Write, Scope: `dongle`, Format A)
- **Read:** `Nt(0x87)` -> `resp[1] === 1` means dock light enabled.
- **Write:** `Nt(0x07, [enabled ? 1 : 0])` (`expectResponse = false`).

### 11.3 Mouse Charging LED
- Controlled inside the `0xD3` / `0x53` Mouse Parameters block (`bytes[54..60]`):
  - `bytes[54..56]`: Charging RGB (`charLight`)
  - `bytes[57..59]`: Fully charged RGB (`charEndLight`)
  - `byte[60]`: Switch (`0` = off, `1` = on)

---

## 12. Verification Matrix Summary

| Feature | Command(s) | Scope | Verification Status |
|---|---|---|---|
| Transport, 64B Feature Report, Report ID 0, UsagePage `0xFFFF` Usage `0x02` | — | Both | **Verified** (`ammaster` + `powermiao8k`) |
| 6-step Dock-to-Mouse RF Forwarding (`F6 05` -> `F7` -> `FE 40` -> cmd -> `F7` -> `FC`) | `0xF6, 0xF7, 0xFE, 0xFC` | `dongle` | **Verified** (`ammaster`) |
| Dock Status & Spare Battery + Cached Mouse Battery | `0xF7` | `dongle` | **Verified** (`ammaster` + `powermiao8k`) |
| Live Mouse Battery & Charging State | `0xD6` | `mouse` | **Verified** (`ammaster`) |
| Firmware Versions (Dock USB/RF/LED, Mouse USB/SoC) | `0xF0, 0xFB, 0xAE, 0xAD, 0x80` | Both | **Verified** (`ammaster`) |
| DPI Read & RMW Write (8 stages X/Y/RGB, active, max) + DPI Button | `0xD4 / 0x54`, `0xE3 / 0x63` | `mouse` | **Verified** (`ammaster`) |
| Performance Params & Polling Rate (`125–8000 Hz`) + Mouse LED | `0xD3 / 0x53` | `mouse` | **Verified** (`ammaster`) |
| Profile Switch, Sensor Angle, FPS Mode, Profile Combo | `0x85/0x05`, `0xE5/0x65`, `0xE2/0x62`, `0xE4/0x64` | `mouse` | **Verified** (`ammaster`) |
| Button Mapping Read & Write (7 keys, 4B actions) | `0xD0 / 0x50` | `mouse` | **Verified** (`ammaster`) |
| Dock RGB Lighting & Charge Light Switch | `0x88 / 0x08` (b[8] cksum), `0x87 / 0x07` | `dongle` | **Verified** (`ammaster`) |
| Macro Write & Offsets | `0x16`, `0xD7 / 0x57` | `mouse` | **Verified** (`ammaster`) |
| Mouse ID, Serials, Macro Read | `0x8F`, `0xD8`, `0xD9`, `0x96` | Both | **Opcode verified; response layout unverified** (probe read-only first) |
| Firmware Upgrade / Bootloader (`0x7F`, `0xF8`, `0x40`, `0xBA`, etc.) | `0x7F, 0xF8, 0x40, 0xC0, 0x41, 0xC1, 0xBA` | Both | **Verified** (`ammaster`) — **DO NOT invoke unless intentionally flashing firmware** |
