# OBD Meter

An iPhone dashboard and data recorder for one particular car, a **2013 Toyota Aurion** (GSV50, 2GR-FE 3.5 L V6, U660E six-speed automatic), together with a **byte-by-byte map of what the car answers over OBD-II**.

It shows the things the car does not: the real gear and torque-converter lock-up, coolant and transmission fluid temperature, battery voltage, litres in the tank, and a range worked out from the fuel actually injected. Everything it reads is also recorded raw, so that new questions can be answered from old drives.

It only ever sends read requests. It does not clear codes, change settings or write to any ECU.

<p align="center">
  <img src="docs/dashboard.svg" alt="Layout of the main screen: gear D4 in a lock-up box, coolant 91 °C, ATF 86 °C, fuel 57 + 8 litres, range 470 + 70 km" width="300">
</p>
<p align="center"><sub>Layout drawing with sample values, not a screenshot.</sub></p>

## The interface map

**[docs/interface-map.md](docs/interface-map.md)** lists 463 signals on nine ECUs: request, bytes, formula, and how sure each one is. 241 of them are verified against something independent. The table is also available [as CSV](docs/interface-map.csv).

If you have a related Toyota or Lexus with the same V6 (Camry, Highlander, RX 350, ES 350 …), this is probably the most useful part of the repository, even without the app.

## What the app does

- **Gear**: P / R / N / D / S and the actual gear 1–6, with a box around the number while the torque converter is locked.
- **Temperatures**: coolant and ATF, with colours and a short blink when they leave their normal range.
- **Fuel**: an estimate in litres and the range, each split into "above the reserve" and "reserve". Refuels are found from the data; there is nothing to enter.
- **Dynamic Island and Lock Screen**: the same figures while another app is in front. It pops open with a tone when something is out of range.
- **Recording**: starts by itself when the adapter connects, survives the app being closed by the system, and loses at most the last second.
- **Engine starts**: voltage and rpm in quick succession while the starter turns, with one summary line per start.
- **Misfires**: the car forgets its per-cylinder counts at the next start, so the app adds them up.
- **Vehicle scan**: asks every ECU for every block and builds the reading plan from what the car really has.

## How the fuel level works

The fuel gauge's sender is not good enough on its own, so the app combines two sources:

1. **Fuel burned** is injection volume (`7E0 21 3C`) × engine speed, read twice a second with the engine running. The level counts down by it all the time, × 1.07 because injection volume reads low against the pump. During deceleration fuel cut it counts as zero.
2. **The float reading** (`7C0 21 C4`, the tank sender's own value) is used only while the car stands in P with the engine running. Each reading is first scaled to 13.5 V with the adapter's voltage reading, then corrected for the slope the car stands on (from the ABS acceleration sensors), and each such stop pulls the estimate back.

After a fill the float sits at its top stop and says nothing, so the level simply counts down from 70 L. Once the float comes off the stop, each stop in P corrects the estimate a little.

The cluster's own fuel figure, the **panel fuel reading** (`7C0 21 29`, the value the cluster works out for its gauge), is recorded but not used.

Not settled yet: the factor 1.07 rests on one rough comparison with the pump; the voltage correction is preliminary (simple proportion, based on only a few comparisons); the float reading is only calibrated in the top 21 L of the tank (down to about 49 L); and the reserve (8 L) and low-fuel lamp (10 L) are provisional figures.

## Where the figures come from

| Figure | Request | Formula |
|---|---|---|
| Selector | `7E0 21 25` | byte 4, top four bits: P / R / N / D; byte 5, top bit: S (read together with injection volume as one request, `21 3C 25`) |
| Gear | `7E0 21 22` | byte 4 + 1 (fallback: `7E1 21 85` byte 1, then rpm ÷ speed) |
| Lock-up | `7E1 21 81` | engine speed − byte 1 × 50 stays within 60 rpm |
| Coolant | `01 05` | A − 40 °C |
| ATF | `7E1 21 82` | bytes 1–2 ÷ 256 − 40 °C |
| Injection volume | `7E0 21 3C` | bytes 1–2 ÷ 32000 mL per 10 injections of one cylinder |
| Float reading (C4) | `7C0 21 C4` | byte 1, raw (higher = less fuel), × 13.5 ÷ adapter voltage |
| Body tilt | `7B0 21 05` | bytes 1 and 2, (A − 128) × 0.0146 g (fallback: `7B0 21 47`, signed, ÷ 50 g) |
| Odometer | `7E0 21 28` | bytes 1–3, km |
| Voltage | `ATRV` | measured by the adapter |

## Hardware

- iPhone with iOS 17 or later.
- A Bluetooth LE ELM327 adapter. Developed with a VEEPEAK OBDCheck BLE (ELM327 v2.2); the app also knows the Bluetooth layouts of similar adapters, but those have not been tried.
- A Mac with Xcode to build it.

One request takes about 45 ms on this adapter, and switching to another ECU about 90 ms. The reading plan keeps the adapter busy for roughly half of the time and never more than 70 %.

## Build and install

1. Open `OBDMeter/OBDMeter.xcodeproj` in Xcode.
2. For both targets, **OBDMeter** and **OBDMeterLive**, choose your own team under *Signing & Capabilities*. Change the bundle identifier `dev.obdmeter.recorder.k7q2` to one of your own; the second target's must be the same plus `.live`.
3. Connect the iPhone and run.

With a free Apple ID the signature lasts 7 days. `sh tools/phone-sync.sh --install` builds and installs again without losing data, and copies the recordings to the Mac (set `BUNDLE` in the script to your identifier).

Close other OBD apps first, since the adapter accepts one connection at a time.

## Recordings

Plain CSV, one line per event: `epoch_ms,type,ecu,cmd,data,ms`

| Type | Content |
|---|---|
| `raw` | one request and every CAN frame of the answer, in hex |
| `val` | a decoded value (`rpm`, `gear`, `coolant`, `fuel_est`, `lambda` …) |
| `evt` | events: connection, engine start, stop observation, refuel, misfires |
| `stat` | once a minute: read rates and adapter load |
| `info` | adapter and reading plan |

Recordings contain the odometer, times and, on many cars, the VIN. Think before you share one. `data/` and `private/`, where the sync script puts things, are in `.gitignore`.

## Tests

The core has no iOS dependencies and is tested on the Mac, with a simulated car and adapter on a virtual clock:

```bash
sh OBDMeter/Tests/run.sh
```

It takes about a minute and includes decoding 9,783 real signal values from related cars in OBDb.

## Code

| Folder | Content |
|---|---|
| `OBDMeter/App/Core` | protocol, decoding, scheduling, fuel model, recording; no iOS code |
| `OBDMeter/App/Platform` | Bluetooth, app state, Live Activity |
| `OBDMeter/App/UI` | SwiftUI screens |
| `OBDMeter/Live`, `OBDMeter/Shared` | the Dynamic Island widget |
| `OBDMeter/Tests` | core tests and the simulated car's test bench |
| `docs` | the interface map |
| `tools` | install and sync script |

## Using it on another car

The standard PIDs work on any OBD-II car. Gear, ATF, fuel and tilt rely on Toyota's `$21` blocks and on calibration for this tank and body, so expect to adapt them: run *Scan vehicle…* first and compare with the interface map. The float table and the tilt factors are at the top of `OBDMeter/App/Core/FuelLevel.swift`; tank size, reserve and warning limits are in `Economy.swift` next to it.

## Please note

This is a personal project, not a product, and comes without any warranty. It is not affiliated with or endorsed by Toyota. Do not operate the phone while driving, and do not rely on the fuel estimate to reach the next petrol station.

## Licence and credits

The source code is available under the [MIT licence](LICENSE). The interface map and one test file are the exception, because they build on other people's data.

The positions and formulas of many `$21` signals were first looked up in **[OBDb](https://github.com/OBDb)**, licensed under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/). The interface map and `OBDMeter/Tests/Fixtures/obdb_cases.json` build on that data and are available under CC BY-SA 4.0 instead. Details are in [NOTICE.md](NOTICE.md).
