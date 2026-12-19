# Interface map: 2013 Toyota Aurion (GSV50, 2GR-FE, U660E)

What this car answers over OBD-II, byte by byte: 463 rows covering the standard PIDs and Toyota's own `$21` data blocks on nine ECUs. The same table is available as a spreadsheet: [interface-map.csv](interface-map.csv) (GitHub can search it).

The same engine, transmission and electronics were used in other Toyota and Lexus models of these years (Camry V6, Highlander, RX 350, ES 350 …). Many rows should carry over, but nothing here was tried on another car.

This table and the CSV build on signal definitions from [OBDb](https://github.com/OBDb) and are available under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/), like the originals. See [NOTICE.md](../NOTICE.md).

## How it was made

1. A scan asked every ECU for every `$21` block (01–FF), using read requests only. Recordings of normal driving were added later, about 260,000 answers in all.
2. Each byte was compared with something independent: the standard PIDs (SAE J1979, public formulas), photos of the instrument cluster, clock time, or physics (gear ratios, the relation between speed, yaw and lateral acceleration).
3. Definitions from related cars in the [OBDb](https://github.com/OBDb) project were treated as hypotheses. They were kept only where this car's data agrees, and several of them turned out to be wrong for this car.

| Status | Rows | Meaning |
|---|---|---|
| **Verified** | 241 | Agrees with an independent yardstick on this car |
| **Reference** | 71 | A related car's definition gives plausible values here, but there was nothing independent to check against |
| **Inferred** | 25 | No definition exists; worked out from how the value behaves on this car |
| **Doubtful** | 5 | The related cars' definition does not fit this car's data |
| **Unknown** | 121 | Not known what it is |

## How to read it

- **Request**: the `$21` service and block number, sent to the ECU's request ID (`7E0`, `7C0` …) at 500 kbit/s, 11-bit IDs.
- **Bytes** are counted from 1, starting right after the `61 xx` that echoes the request. "4 bit 0x80" is the top bit of byte 4.
- **Formula**: A is that byte; N is several bytes put together, high byte first. No formula: the raw value is the value.
- **Seen on this car**: the range in the scans and recordings, not the range the signal can take. "Left out" marks figures that would point to this particular car, such as the odometer. The raw bytes of blocks nobody understands are left out too, because they might identify the car.
- "Same as standard PID …" was checked numerically; the figures in square brackets are the check.

## Worth knowing

- **Fuel level is not where it seems to be.** `7C0 21 29` is the panel fuel reading, a value the cluster works out for its gauge: 1 unit is about 0.7 L, it stops moving near the top, and it shifts by 2.8 units for each degree the car leans. The float sender's own reading is `7C0 21 C4` (float reading C4); it changes with the supply voltage. `7C0 21 64`, sometimes taken for fuel, is the outside temperature.
- **The instrument cluster keeps a refuel log**: `7C0 21 C1` holds the odometer and the tank sender value for the last three fills.
- **Real gear and lock-up** are in `7E1 21 85`, and again in `7E0 21 22` on the engine ECU, which saves switching between ECUs.
- **There is no engine oil temperature.** `7E0 21 51` byte 10 carries that name on related cars, but on this one it follows the transmission fluid.
- **Injection volume** (`7E0 21 3C`) gives fuel consumption directly, closer to the pump than the air flow does.
- The list of supported blocks is not complete on the instrument cluster: 18 blocks answer without being listed.

## ECUs

| ECU | Request → answer | Rows | Verified | Reference | Inferred | Doubtful | Unknown |
|---|---|---|---|---|---|---|---|
| [Standard OBD-II, engine ECU](#ecu-std0) | `7E0 → 7E8` | 56 | 56 |  |  |  |  |
| [Standard OBD-II, transmission ECU](#ecu-std1) | `7E1 → 7E9` | 20 | 20 |  |  |  |  |
| [Engine ECU](#ecu-7e0) | `7E0 → 7E8` | 179 | 89 | 45 | 8 | 3 | 34 |
| [Transmission ECU](#ecu-7e1) | `7E1 → 7E9` | 41 | 24 | 4 | 3 | 1 | 9 |
| [ABS / stability control](#ecu-7b0) | `7B0 → 7B8` | 48 | 19 | 6 | 5 |  | 18 |
| [Instrument cluster](#ecu-7c0) | `7C0 → 7C8` | 28 | 12 | 2 | 3 |  | 11 |
| [Air conditioning](#ecu-7c4) | `7C4 → 7CC` | 39 | 7 | 10 | 3 | 1 | 18 |
| [Electric power steering (inferred)](#ecu-7a0) | `7A0 → 7A8` | 24 | 3 |  | 1 |  | 20 |
| [Purpose not determined](#ecu-7b4) | `7B4 → 7BC` | 8 | 4 | 1 |  |  | 3 |
| [Airbag ECU](#ecu-780) | `780 → 788` | 10 | 3 | 1 |  |  | 6 |
| [Head unit / navigation (inferred)](#ecu-7d0) | `7D0 → 7D8` | 10 | 4 | 2 | 2 |  | 2 |

<a id="ecu-std0"></a>

## Standard OBD-II, engine ECU

`7E0 → 7E8`. International standard (SAE J1979), public formulas. Used as the yardstick for everything else. A, B, C, D are the data bytes in order.

| Status | Request | Bytes | Data | Formula | Seen on this car | Basis |
|---|---|---|---|---|---|---|
| Verified | `01 01` |  | Malfunction indicator lamp | top bit of A | 0 | SAE J1979 |
| Verified | `01 01` |  | Number of trouble codes | low 7 bits of A | 0 | SAE J1979 |
| Verified | `01 03` |  | Fuel system status (bank 1) | A: 1 open loop / 2 closed loop / 4 open loop (fuel cut or enrichment) | 0 … 4 | SAE J1979 |
| Verified | `01 03` |  | Fuel system status (bank 2) | B | 0 … 4 | SAE J1979 |
| Verified | `01 04` |  | Calculated load | A×100÷255 | 0 … 96.1 % | SAE J1979 |
| Verified | `01 05` |  | Coolant temperature | A−40 | 16 … 94 °C | SAE J1979 |
| Verified | `01 06` |  | Short-term fuel trim (bank 1) | (A−128)×100÷128 | -21.1 … 12.5 % | SAE J1979 |
| Verified | `01 07` |  | Long-term fuel trim (bank 1) | (A−128)×100÷128 | 0.78 … 9.38 % | SAE J1979 |
| Verified | `01 08` |  | Short-term fuel trim (bank 2) | (A−128)×100÷128 | -21.1 … 14.1 % | SAE J1979 |
| Verified | `01 09` |  | Long-term fuel trim (bank 2) | (A−128)×100÷128 | 0 … 7.81 % | SAE J1979 |
| Verified | `01 0C` |  | Engine speed | (256A+B)÷4 | 0 … 3,430 rpm | SAE J1979 |
| Verified | `01 0D` |  | Vehicle speed | A | 0 … 98 km/h | SAE J1979 |
| Verified | `01 0E` |  | Ignition advance | A÷2−64 | 3.5 … 43.0 ° | SAE J1979 |
| Verified | `01 0F` |  | Intake air temperature | A−40 | 16 … 60 °C | SAE J1979 |
| Verified | `01 10` |  | Air flow (mass air flow sensor) | (256A+B)÷100 | 0.4 … 67.0 g/s | SAE J1979 |
| Verified | `01 11` |  | Throttle position | A×100÷255 | 14.1 … 39.6 % | SAE J1979 |
| Verified | `01 13` |  | Oxygen sensors present | bitmap: 0x33 = two per bank |  | SAE J1979 |
| Verified | `01 15` |  | Oxygen sensor voltage (bank 1, downstream) | A÷200 | 0 … 0.85 V | SAE J1979 |
| Verified | `01 19` |  | Oxygen sensor voltage (bank 2, downstream) | A÷200 | 0 … 0.88 V | SAE J1979 |
| Verified | `01 1C` |  | OBD standard | A: 6 = EOBD | 6 | SAE J1979 |
| Verified | `01 1F` |  | Run time since engine start | 256A+B | 0 … 1600 s | SAE J1979 |
| Verified | `01 21` |  | Distance with the lamp on | 256A+B | 0 km | SAE J1979 |
| Verified | `01 24` |  | Lambda (bank 1, upstream) | (256A+B)×2÷65536 | 0.89 … 1.23 | SAE J1979 |
| Verified | `01 24` |  | Air-fuel sensor voltage (bank 1, upstream) | (256C+D)×8÷65536 | 2.6 … 5 V | SAE J1979 |
| Verified | `01 28` |  | Lambda (bank 2, upstream) | (256A+B)×2÷65536 | 0.89 … 1.23 | SAE J1979 |
| Verified | `01 28` |  | Air-fuel sensor voltage (bank 2, upstream) | (256C+D)×8÷65536 | 2.58 … 5 V | SAE J1979 |
| Verified | `01 2E` |  | Canister purge valve duty | A×100÷255 | 0 … 100 % | SAE J1979 |
| Verified | `01 30` |  | Warm-ups since codes cleared | A | 255 | SAE J1979 |
| Verified | `01 31` |  | Distance since codes cleared | 256A+B (km) | left out | SAE J1979 |
| Verified | `01 33` |  | Barometric pressure | A | 100 kPa | SAE J1979 |
| Verified | `01 34` |  | Lambda (bank 1, upstream, current type) | (256A+B)×2÷65536 | 0.81 … 1.23 | SAE J1979 |
| Verified | `01 34` |  | Air-fuel sensor current (bank 1, upstream) | (256C+D)÷256−128 | -0.69 … 1.6 mA | SAE J1979 |
| Verified | `01 38` |  | Lambda (bank 2, upstream, current type) | (256A+B)×2÷65536 | 0.81 … 1.23 | SAE J1979 |
| Verified | `01 38` |  | Air-fuel sensor current (bank 2, upstream) | (256C+D)÷256−128 | -0.62 … 1.59 mA | SAE J1979 |
| Verified | `01 3C` |  | Catalyst temperature (bank 1, upstream) | (256A+B)÷10−40 | 72.6 … 734 °C | SAE J1979 |
| Verified | `01 3D` |  | Catalyst temperature (bank 2, upstream) | (256A+B)÷10−40 | 72.6 … 734 °C | SAE J1979 |
| Verified | `01 3E` |  | Catalyst temperature (bank 1, downstream) | (256A+B)÷10−40 | 52.3 … 544 °C | SAE J1979 |
| Verified | `01 3F` |  | Catalyst temperature (bank 2, downstream) | (256A+B)÷10−40 | 52.3 … 544 °C | SAE J1979 |
| Verified | `01 42` |  | ECU supply voltage | (256A+B)÷1000 | 11.4 … 14.0 V | SAE J1979 |
| Verified | `01 43` |  | Absolute load | (256A+B)×100÷255 | 6.67 … 55.3 % | SAE J1979 |
| Verified | `01 44` |  | Commanded lambda | (256A+B)×2÷65536 | 0.89 … 1 | SAE J1979 |
| Verified | `01 45` |  | Relative throttle position | A×100÷255 | 0 … 10.6 % | SAE J1979 |
| Verified | `01 47` |  | Throttle position (sensor 2) | A×100÷255 | 46.7 … 61.2 % | SAE J1979 |
| Verified | `01 49` |  | Accelerator pedal position (sensor 1) | A×100÷255 | 15.7 … 40.0 % | SAE J1979 |
| Verified | `01 4A` |  | Accelerator pedal position (sensor 2) | A×100÷255 | 31.8 … 48.6 % | SAE J1979 |
| Verified | `01 4C` |  | Commanded throttle position | A×100÷255 | 15.3 … 26.7 % | SAE J1979 |
| Verified | `01 4D` |  | Run time with the lamp on | 256A+B | 0 min | SAE J1979 |
| Verified | `01 4E` |  | Time since codes cleared | 256A+B (min) | left out | SAE J1979 |
| Verified | `03` |  | Confirmed trouble codes |  | none | Standard service $03; none stored |
| Verified | `07` |  | Pending trouble codes |  | none | Standard service $07; none stored |
| Verified | `09 04` |  | Calibration ID (software version) | text | 333E6200A0C01000 | Standard service $09 |
| Verified | `09 0A` |  | ECU name | text | ECM-EngineControl | Standard service $09 |
| Verified | `09 02` |  | VIN | text | not written | Standard service $09; on this car the field was never written (all FF) |
| Verified | `06xx` |  | On-board monitor test results |  | 13 monitors: 01 02 05 06 21 22 A1 A2 A3 A4 A5 A6 A7 | Standard service $06 (test values and limits for catalyst, oxygen sensors, evaporative system, misfires per cylinder); not broken down here. A1 = all cylinders, A2–A7 = cylinders 1–6 |
| Verified | `22xxxx` |  | $22 data identifiers |  | not supported | Eleven identifiers known from newer Toyotas were tried (injection volume, oil temperature …); the engine ECU refuses them all with 7F 22 11 (service not supported) |
| Verified | `ATRV` |  | Battery voltage (measured by the adapter at the OBD port) | direct reading | 9.9 … 14.1 V | An adapter command, nothing goes onto the car's bus. Against standard PID 42: 0.13 V higher on average, at most 0.25 V |

<a id="ecu-std1"></a>

## Standard OBD-II, transmission ECU

`7E1 → 7E9`. The transmission ECU answers 15 standard PIDs itself; the values agree with the engine ECU's.

| Status | Request | Bytes | Data | Formula | Seen on this car | Basis |
|---|---|---|---|---|---|---|
| Verified | `01 01` |  | Malfunction indicator lamp | top bit of A | 0 | SAE J1979 |
| Verified | `01 01` |  | Number of trouble codes | low 7 bits of A | 0 | SAE J1979 |
| Verified | `01 04` |  | Calculated load | A×100÷255 | 19.6 … 83.9 % | SAE J1979 |
| Verified | `01 05` |  | Coolant temperature | A−40 | 46 … 93 °C | SAE J1979 |
| Verified | `01 0C` |  | Engine speed | (256A+B)÷4 | 614 … 2,090 rpm | SAE J1979 |
| Verified | `01 0D` |  | Vehicle speed | A | 0 … 73 km/h | SAE J1979 |
| Verified | `01 0F` |  | Intake air temperature | A−40 | 26 … 50 °C | SAE J1979 |
| Verified | `01 11` |  | Throttle position | A×100÷255 | 15.3 … 27.1 % | SAE J1979 |
| Verified | `01 1C` |  | OBD standard | A: 6 = EOBD | 6 | SAE J1979 |
| Verified | `01 1F` |  | Run time since engine start | 256A+B | 14 … 1615 s | SAE J1979 |
| Verified | `01 21` |  | Distance with the lamp on | 256A+B | 0 km | SAE J1979 |
| Verified | `01 30` |  | Warm-ups since codes cleared | A | 255 | SAE J1979 |
| Verified | `01 31` |  | Distance since codes cleared | 256A+B (km) | left out | SAE J1979 |
| Verified | `01 42` |  | ECU supply voltage | (256A+B)÷1000 | 13.2 … 13.9 V | SAE J1979 |
| Verified | `01 4D` |  | Run time with the lamp on | 256A+B | 0 min | SAE J1979 |
| Verified | `01 4E` |  | Time since codes cleared | 256A+B (min) | left out | SAE J1979 |
| Verified | `03` |  | Confirmed trouble codes |  | none | Standard service $03; none stored |
| Verified | `07` |  | Pending trouble codes |  | none | Standard service $07; none stored |
| Verified | `09 04` |  | Calibration ID (software version) | text | 895363325100 | Standard service $09 |
| Verified | `09 0A` |  | ECU name | text | TCM-TransmisCtrl | Standard service $09 |

<a id="ecu-7e0"></a>

## Engine ECU

`7E0 → 7E8` (also answers on 710 → 718). Names itself ECM-EngineControl.

| Status | Request | Bytes | Data | Formula | Seen on this car | Basis |
|---|---|---|---|---|---|---|
| Verified | `21 01` | 1 | Calculated load | A×100÷255 | 0 … 83.9 % | Same as standard PID 04 [point by point, n = 102: r = 0.991, mean difference 0.98, largest 9.8] |
| Verified | `21 01` | 2–3 | Absolute load | N×100÷255 | 0 … 58.4 % | Same as standard PID 43; agrees with the air flow and rpm of the same block (ratio 1.01–1.05) [point by point, n = 16: r = 0.975, mean difference 1.99, largest 7.06] |
| Verified | `21 01` | 4–5 | Air flow (mass air flow sensor) | N÷100 | 0.4 … 33.3 g/s | Same as standard PID 10; air flow × 120 ÷ (rpm × 3.456 L × 1.184) against absolute load is always 1.01–1.05 [distribution: n = 102, median 5.06, 10–90 % 3.07 to 17.1; standard PID n = 108, median 4.71, 3.21 to 16.3] |
| Verified | `21 01` | 6 | Intake air temperature | A−40 | 23 … 58 °C | Same as standard PID 0F [point by point, n = 90: r = 0.990, mean difference 0.5, largest 4] |
| Verified | `21 01` | 7 | Barometric pressure |  | 100 kPa | Same as standard PID 33 (both always 100 kPa, so there was no change to compare) [point by point, n = 102: mean difference 0, largest 0] |
| Verified | `21 01` | 8 | Coolant temperature | A−40 | 35 … 94 °C | Same as standard PID 05 [point by point, n = 90: r = 0.995, mean difference 0.36, largest 3] |
| Verified | `21 01` | 9–10 | Engine speed | N÷4 | 0 … 2,688 rpm | Same as standard PID 0C [point by point, n = 102: r = 0.995, mean difference 21.7, largest 177] |
| Verified | `21 01` | 11 | Vehicle speed |  | 0 … 75 km/h | Same as standard PID 0D [point by point, n = 102: r = 0.999, mean difference 0.38, largest 4] |
| Verified | `21 01` | 12–13 | Run time since engine start |  | 0 … 1605 s | Same as standard PID 1F [point by point, n = 28: r = 1.000, mean difference 0.34, largest 0.76] |
| Verified | `21 01` | 14 | Relative throttle position | A×100÷255 | 0 … 10.2 % | Same as standard PID 45 [point by point, n = 24: r = 0.994, mean difference 0.18, largest 1.18] |
| Verified | `21 01` | 15 | Throttle position (sensor 1) | A×100÷255 | 15.3 … 26.7 % | Same as standard PID 11 [point by point, n = 102: r = 0.982, mean difference 0.21, largest 2.35] |
| Verified | `21 01` | 16 | Throttle position (sensor 2) | A×100÷255 | 46.7 … 60.8 % | Same as standard PID 47 [point by point, n = 24: r = 0.981, mean difference 0.46, largest 1.96] |
| Verified | `21 01` | 17 | Accelerator pedal position (sensor 1) | A×100÷255 | 15.7 … 32.2 % | Same as standard PID 49 [point by point, n = 102: r = 0.982, mean difference 0.32, largest 5.49] |
| Verified | `21 01` | 18 | Accelerator pedal position (sensor 2) | A×100÷255 | 31.8 … 48.6 % | Same as standard PID 4A [point by point, n = 24: r = 0.928, mean difference 0.65, largest 8.63] |
| Verified | `21 01` | 19 | Commanded throttle position | A×100÷255 | 15.3 … 26.7 % | Same as standard PID 4C [point by point, n = 24: r = 0.983, mean difference 0.31, largest 1.57] |
| Verified | `21 01` | 20 | Warm-ups since codes cleared |  | 255 | Same as standard PID 30 (both at their limit, 255) [point by point, n = 2: mean difference 0, largest 0] |
| Verified | `21 01` | 21–22 | Distance since codes cleared | (km) | left out | Same as standard PID 31 |
| Verified | `21 01` | 23–24 | Time since codes cleared (engine running) | (min) | left out | Same as standard PID 4E [point by point, n = 18: r = 1.000, mean difference 3.8, largest 4.61] |
| Verified | `21 01` | 25–26 | ECU supply voltage | N÷1000 | 11.8 … 13.9 V | Same as standard PID 42 [point by point, n = 34: r = 0.978, mean difference 0.02, largest 0.14] |
| Verified | `21 03` | 1 | Fuel system status (bank 1) |  | 0 … 4 | Same as the first byte of standard PID 03: 1 open loop (cold) / 2 closed loop / 4 open loop (fuel cut or enrichment) [distribution: n = 101, median 2, 10–90 % 2 to 4; standard PID n = 108, median 2, 2 to 4] |
| Verified | `21 03` | 2 | Fuel system status (bank 2) |  | 0 … 4 | Same as the second byte of standard PID 03 [distribution: n = 101, median 2, 10–90 % 2 to 4; standard PID n = 108, median 2, 2 to 4] |
| Verified | `21 03` | 3 | Short-term fuel trim (bank 1) | (A−128)×100÷128 | -9.38 … 7.03 % | Same as standard PID 06 (changes fast, compared by distribution) [distribution: n = 101, median 0, 10–90 % -3.91 to 3.12; standard PID n = 436, median 0, -3.91 to 3.91] |
| Verified | `21 03` | 4 | Long-term fuel trim (bank 1) | (A−128)×100÷128 | 2.34 … 9.38 % | Same as standard PID 07 [point by point, n = 101: r = 0.831, mean difference 0.54, largest 6.25] |
| Verified | `21 03` | 5 | Short-term fuel trim (bank 2) | (A−128)×100÷128 | -8.59 … 8.59 % | Same as standard PID 08 (compared by distribution) [distribution: n = 101, median 0, 10–90 % -2.34 to 3.12; standard PID n = 436, median 0, -3.91 to 4.69] |
| Verified | `21 03` | 6 | Long-term fuel trim (bank 2) | (A−128)×100÷128 | 0 … 7.81 % | Same as standard PID 09 [point by point, n = 101: r = 0.788, mean difference 0.59, largest 4.69] |
| Verified | `21 03` | 7 | Ignition advance | A÷2−64 | 5 … 42.5 ° | Same as standard PID 0E (compared by distribution) [distribution: n = 101, median 31.5, 10–90 % 13.0 to 40.0; standard PID n = 108, median 28.0, 12.5 to 40.0] |
| Verified | `21 03` | 8 | Canister purge valve duty | A×100÷255 | 0 … 100 % | Same as standard PID 2E (compared by distribution; the reference definitions do not have this byte) [distribution: n = 101, median 0, 10–90 % 0 to 95.3; standard PID n = 103, median 0, 0 to 94.1] |
| Verified | `21 04` | 1–2 | Commanded lambda | N×2÷65536 | 0.84 … 1 λ | Same as standard PID 44 (compared by distribution) [distribution: n = 102, median 1, 10–90 % 0.92 to 1; standard PID n = 103, median 1, 0.92 to 1] |
| Verified | `21 04` | 3–4 | Lambda (bank 1, upstream) | N×2÷65536 | 0.83 … 1.23 λ | Same as the first half of standard PID 24; lambda against voltage falls on the same line as in the standard PID [distribution: n = 102, median 1, 10–90 % 0.95 to 1.03; standard PID n = 103, median 1, 0.94 to 1.05] |
| Verified | `21 04` | 5–6 | Air-fuel sensor voltage (bank 1, upstream) | N×8÷65536 | 2.13 … 5 V | Same as the second half of standard PID 24 [distribution: n = 102, median 3.31, 10–90 % 3.04 to 3.49; standard PID n = 103, median 3.32, 2.97 to 3.52] |
| Verified | `21 04` | 7–8 | Lambda (bank 2, upstream) | N×2÷65536 | 0.84 … 1.23 λ | Same as the first half of standard PID 28 [distribution: n = 102, median 1, 10–90 % 0.96 to 1.03; standard PID n = 103, median 1, 0.95 to 1.04] |
| Verified | `21 04` | 9–10 | Air-fuel sensor voltage (bank 2, upstream) | N×8÷65536 | 2.1 … 5 V | Same as the second half of standard PID 28 [distribution: n = 102, median 3.31, 10–90 % 3.01 to 3.48; standard PID n = 103, median 3.31, 2.93 to 3.44] |
| Verified | `21 04` | 11–12 | Lambda (bank 1, upstream, repeated) | N×2÷65536 | 0.83 … 1.23 λ | Identical to bytes 3–4 in all 105 reads (first half of standard PID 34) [distribution: n = 102, median 1, 10–90 % 0.95 to 1.03; standard PID n = 103, median 1, 0.94 to 1.05] |
| Verified | `21 04` | 13–14 | Air-fuel sensor current (bank 1, upstream) | N÷256−128 | -0.44 … 1.57 mA | Same as the second half of standard PID 34; lambda against current falls on the same line [distribution: n = 102, median 0, 10–90 % -0.09 to 0.07; standard PID n = 103, median 0.00391, -0.12 to 0.08] |
| Verified | `21 04` | 15–16 | Lambda (bank 2, upstream, repeated) | N×2÷65536 | 0.84 … 1.23 λ | Always identical to bytes 7–8 (first half of standard PID 38) [distribution: n = 102, median 1, 10–90 % 0.96 to 1.03; standard PID n = 103, median 1, 0.95 to 1.04] |
| Verified | `21 04` | 17–18 | Air-fuel sensor current (bank 2, upstream) | N÷256−128 | -0.45 … 1.59 mA | Same as the second half of standard PID 38 [distribution: n = 102, median 0, 10–90 % -0.11 to 0.06; standard PID n = 103, median 0.00391, -0.13 to 0.05] |
| Verified | `21 04` | 19 | Oxygen sensor voltage (bank 1, downstream) | A÷200 | 0 … 0.88 V | Same as the first byte of standard PID 15 (compared by distribution) [distribution: n = 102, median 0.15, 10–90 % 0 to 0.78; standard PID n = 108, median 0.14, 0 to 0.74] |
| Verified | `21 04` | 20 | Oxygen sensor trim (bank 1, downstream) |  | 255 | Always FF = not used for trim (the convention of standard PID 15) |
| Verified | `21 04` | 21 | Oxygen sensor voltage (bank 2, downstream) | A÷200 | 0 … 0.88 V | Same as the first byte of standard PID 19 (compared by distribution) [distribution: n = 102, median 0.2, 10–90 % 0 to 0.78; standard PID n = 108, median 0.17, 0 to 0.76] |
| Verified | `21 04` | 22 | Oxygen sensor trim (bank 2, downstream) |  | 255 | Always FF = not used for trim |
| Verified | `21 05` | 1–2 | Catalyst temperature (bank 1, upstream) | N÷10−40 | 113 … 684 °C | Same as standard PID 3C [distribution: n = 42, median 489, 10–90 % 392 to 557; standard PID n = 102, median 472, 110 to 543] |
| Verified | `21 05` | 3–4 | Catalyst temperature (bank 2, upstream) | N÷10−40 | 113 … 684 °C | Same as standard PID 3D; always identical to bytes 1–2 (the two banks are identical in the standard PIDs too: an ECU estimate) [distribution: n = 42, median 489, 10–90 % 392 to 557; standard PID n = 102, median 472, 110 to 543] |
| Verified | `21 05` | 5–6 | Catalyst temperature (bank 1, downstream) | N÷10−40 | 68.8 … 493 °C | Same as standard PID 3E [distribution: n = 42, median 374, 10–90 % 246 to 416; standard PID n = 102, median 341, 71.7 to 431] |
| Verified | `21 05` | 7–8 | Catalyst temperature (bank 2, downstream) | N÷10−40 | 68.8 … 493 °C | Same as standard PID 3F; always identical to bytes 5–6 [distribution: n = 42, median 374, 10–90 % 246 to 416; standard PID n = 102, median 341, 71.7 to 431] |
| Unknown | `21 06` | 1–10 | Unknown (constant) |  |  | Read 43 times, never changed; no reference definition |
| Verified | `21 20, 21 40, 21 60, 21 80, 21 A0, 21 C0, 21 E0` | 1–4 | Which data blocks are supported | bitmap: bit n = the n-th block after this one |  | Each list block covers the next 32 numbers (21 20, 21 40 …). Identical to what the scan could read |
| Verified | `21 21` | 1 | Vehicle speed (for cruise control) |  | 0 … 75 km/h | Agrees with standard PID 0D. The reference definition calls it "cruise set speed", but on this car it follows the actual speed with cruise off [point by point, n = 42: r = 0.998, mean difference 0.9, largest 4] |
| Verified | `21 21` | 4 bit 0x80 | In D |  | 0 / 1 (set in 33 of 45 reads) | Follows the D bit of 21 25: 1 in all 33 reads in D, 0 in all 9 reads in P or R. The reference definition calls it "cruise on", which does not fit this car |
| Verified | `21 21` | 5 bit 0x40, 0x20 | Brake pedal (two switches) | these two bits | 0 … 3 | Against the brake light switch of 21 25: set in all 10 reads with the brake pressed, 0 in 30 of 31 without |
| Reference | `21 21` | 5 bit 0x80 | Brake light switch 1 |  | 0 / 1 (set in 10 of 45 reads) | Reference definition; set in 9 of 10 reads with the brake pressed |
| Unknown | `21 21` | 2–3, 6–19 | Remaining bytes (reference: cruise set speed, cruise switches …) |  |  | Never changed. Cruise control was used too briefly to be caught by this block |
| Verified | `21 22` | 2–3 | ATF temperature | N÷256−40 | 25.6 … 85.0 °C | Against 7E1 21 82 (1,445 reads): same scale (0.625 °C steps), usually one step lower (median −0.625 °C, range −1.9…+0.6). Byte 3 is the fraction, not a set of flags. No reference definition |
| Verified | `21 22` | 4 | Current gear (stored as gear − 1) | A+1 | 1 … 6 | Against the gear in 7E1 21 85: 5,924 of 5,925 steady reads agree, gears 1–6. No reference definition. The app reads the gear here |
| Verified | `21 22` | 5 | Output shaft speed | A×50 | 0 … 2600 rpm | Proportional to vehicle speed (r = 0.997, 26.4 rpm per km/h); 6 % below the counter-shaft speed of 7E1 21 81 (one gear stage apart) |
| Verified | `21 22` | 6 | Turbine (input shaft) speed | A×50 | 0 … 2800 rpm | In 4th and 5th, engine speed ÷ this byte ≈ 50–52; divided by byte 5 it falls on the gear ratios |
| Verified | `21 22` | 7 bit 0x80 | Torque converter fully locked |  | 0 / 1 (set in 232 of 7230 reads) | Agrees with byte 2 bit 0x80 of 7E1 21 85 in all 6,634 reads (219 of them set). No reference definition |
| Unknown | `21 22` | 1, 7 other bits | Unknown |  |  | Always 0 |
| Unknown | `21 23` | 1–2 | Unknown (constant) |  |  | Read 45 times, never changed; no reference definition |
| Unknown | `21 24` | 1 | Unknown (constant) |  |  | Read 45 times, never changed; no reference definition |
| Verified | `21 25` | 1 bit 0x04 | Brake light switch |  | 0 / 1 (set in 6931 of 20634 reads) | 8,400 reads: set in 96 % when clearly decelerating, 3 % when accelerating, 84 % when standing in D |
| Verified | `21 25` | 1 bit 0x02 | Brake switch (second contact, for cruise cancel) |  | 0 / 1 (set in 5859 of 20634 reads) | Nearly in step with 0x04: 92 % when decelerating, 1 % when accelerating |
| Reference | `21 25` | 1 bit 0x08 | Power steering load signal |  | 0 / 1 (set in 531 of 20634 reads) | Reference definition; on this car only set now and then when manoeuvring slowly, no independent check |
| Reference | `21 25` | 3 bit 0x80 | Electrical load signal 1 |  | 0 / 1 (set in 9506 of 20634 reads) | Reference definition. Set for long stretches, mostly in the dark; which consumer it is (lights, rear defogger …) could not be told |
| Verified | `21 25` | 4 bit 0x80 | P |  | 0 / 1 (set in 2551 of 20634 reads) | The four position bits are never set together; highest speed in 975 reads in P: 3 km/h |
| Verified | `21 25` | 4 bit 0x40 | R |  | 0 / 1 (set in 507 of 20634 reads) | 177 reads, never above 6 km/h, all around pulling away or parking |
| Verified | `21 25` | 4 bit 0x20 | N |  | 0 / 1 (set in 9 of 20634 reads) | Only seen in passing while shifting |
| Verified | `21 25` | 4 bit 0x10 | D (including S) |  | 0 / 1 (set in 17512 of 20634 reads) | All 4,622 reads above 20 km/h have this bit |
| Reference | `21 25` | 5 bit 0x80 | S mode (manual) |  | 0 / 1 (set in 23 of 20634 reads) | Reference definition; seen in one stretch of about 11 seconds |
| Reference | `21 25` | 5 bit 0x40 | S mode upshift (+) |  | 0 / 1 (set in 2 of 20634 reads) | Reference definition; seen twice, both inside that stretch of S mode |
| Reference | `21 25` | 5 bit 0x20 | S mode downshift (−) |  | always 0 | Reference definition; never seen on 7E0 (once in 7E1 21 25) |
| Verified | `21 25` | 6 bit 0x80 | Cruise control active |  | 0 / 1 (set in 20 of 20634 reads) | Set only while cruise was really on: the pedal was fully released while the throttle opened from 16 to 23 % and the speed rose from 57 to 64 km/h. The reference definitions do not have this bit |
| Verified | `21 25` | 7 bit 0x04 | Neutral start switch (P or N) |  | 0 / 1 (set in 2607 of 20634 reads) | 1 in all 975 reads in P, 0 in all 7,233 in D and all 177 in R |
| Verified | `21 25` | 9 bit 0x80 | A/C compressor |  | 0 / 1 (set in 7663 of 20634 reads) | While set, warm idle in P rose from 657 to 700 rpm and load from 25 to 28 %; the A/C compensation in 21 51 follows it as well |
| Unknown | `21 25` | 9 bit 0x40 | Unknown (related to the A/C?) |  | 0 / 1 (set in 38 of 20634 reads) | Set in one stretch of 76 seconds only: 33 °C outside, A/C switched on 16 s earlier, engine running for 3 minutes, coolant at 59 °C |
| Unknown | `21 25` | 2, 8 | Unknown (reference: starter signal etc.) |  |  | Always 00 in 20,634 reads; never read while the starter was turning |
| Unknown | `21 26` | 1–9 | Unknown (almost constant) |  |  | Only bit 0x80 of byte 6 is set now and then (4 of 45 reads); no reference definition |
| Verified | `21 28` | 1–3 | Odometer | (km) | left out | Only ever goes up; the difference to the distance since codes cleared (standard PID 31) stays constant, and it matches photos of the instrument cluster |
| Unknown | `21 33` | 1, 2 | Unknown (two bytes, always in pairs) |  |  | Only four values seen; no reference definition |
| Unknown | `21 33` | 3–4, 5–6 | Unknown (two 10-bit numbers, in pairs) |  |  | Values 859–1023, upper bits all 1 with the engine running; no reference definition |
| Verified | `21 37` | 1 | Coolant temperature at this engine start | A×531÷850−40 | 16.8 … 94.3 °C | Against standard PID 05 at the moment the engine caught, 20 starts from 16 to 92 °C: off by −1.2…+1.8 °C |
| Verified | `21 37` | 2 | Intake air temperature at this engine start | A×5÷8−40 | 16.9 … 61.2 °C | Against standard PID 0F at the moment the engine caught, 20 starts from 16 to 60 °C: 0–3.2 °C higher |
| Reference | `21 37` | 3–4 | Knock correction learned value | N÷32−1024 | 12.2 … 16.4 ° | Reference definition; plausible on this car |
| Reference | `21 37` | 5–6 | Knock adjustment | N×2048÷65535−1024 | -4.67 … 0.02 ° | Reference definition; plausible on this car |
| Reference | `21 37` | 7–8 | Knock feedback | N×2048÷65535−1024 | -11.5 … 5.14 ° | Reference definition; plausible on this car |
| Reference | `21 37` | 9–10 | Canister purge flow | N×25÷4096 | 0 … 8 % | Reference definition; 0–8 % on this car |
| Verified | `21 37` | 11–12 | Engine-off time before this start | N×10 | 0 … 2540 min | Agrees with the gaps between recordings (steps of 10 minutes; stops under 10 minutes read 0). Stops at 2,540 minutes (42 h 20 min) however long the car stands |
| Reference | `21 37` | 13–14 | Distance since battery disconnect |  | 65,535 km | Reference definition; always at its limit here, 65,535 |
| Verified | `21 37` | 16 bit 0x04 | Closed-throttle contact (pedal released) |  | 0 / 1 (set in 4120 of 8442 reads) | 1 in all 20 reads with the pedal released, in only 3 of 22 with it pressed |
| Verified | `21 37` | 16 bit 0x40 | Fuel cut |  | 0 / 1 (set in 710 of 8442 reads) | Against fuel system status 4 of standard PID 03 (8,398 reads): 98 % agree. The two are not read at the same moment, and status 4 also covers enrichment |
| Reference | `21 37` | 16 bit 0x80 | Immobiliser communication OK |  | 0 / 1 (set in 8441 of 8442 reads) | Reference definition; practically always 1 |
| Unknown | `21 37` | 15, 17 and other bits | Unknown |  |  | Bytes 15 and 17 are always 00 |
| Reference | `21 39` | 2 bit 0x10 | Canister purge valve active (reference definition) |  | 0 / 1 (set in 17 of 44 reads) | Reference definition; set in 17 of 44 reads in earlier recordings. [Clue, not confirmed] In three later recordings 333 of the 334 reads with this bit set had a canister purge duty (standard PID 2E, the nearest read within 2 s) above 0; the remaining one may be down to the reads being at different moments. Mostly set at larger duty (median 69 % when set, 20 % when the duty is above 0 but the bit is not set) |
| Reference | `21 39` | 3 bit 0x02 | Variable valve timing (VVT) control active (reference definition) |  | 0 / 1 (set in 4 of 44 reads) | Reference definition; in earlier recordings set only when accelerating (4 reads). [Clue, not confirmed] Over 1,904 reads in three later recordings it almost always comes together with byte 2 bit 0x40 (together 137 times, only one of the two 4 times), and only at high load (lowest 58 %, median 72 % when set). There is no evidence that it is VVT |
| Reference | `21 39` | 5 bit 0x20 | Radiator fan running |  | 0 / 1 (set in 6 of 44 reads) | Reference definition; set in 6 of 44 reads in earlier recordings; never set in three later recordings |
| Inferred | `21 39` | 2 bit 0x40 | Unknown (set together with byte 3 bit 0x02, at high load) |  | 0 / 1 (set in 4 of 44 reads) | [Clue, not confirmed] Almost always set together with byte 3 bit 0x02, and only at high load (58 % or more); this bit is not in the reference definitions |
| Unknown | `21 39` | 1, 4 and other bits | Unknown (reference: intake resonance valve, fuel pump speed, torque converter …) |  |  | 5 bytes in all. Never changed on this car: over 1,904 reads in three later recordings everything except byte 2 bits 0x10 and 0x40 and byte 3 bit 0x02 was 0 |
| Doubtful | `21 3A` | 1–2 | Unknown |  | 0 … 7443 | The reference definition calls it "Valvematic target angle", a mechanism the 2GR-FE does not have; values 0–7443 |
| Unknown | `21 3A` | 3 | Unknown |  |  | 0–252, changes a lot |
| Inferred | `21 3A` | 4–5, 6–7 | Air-fuel sensor heater duty (bank 1, bank 2) | N×25÷4096 | 0 … 21.9 % | Two values that change together, 0–22 %; among the reference cars only the pre-2013 layout fits (a four-cylinder with one bank) |
| Inferred | `21 3A` | 8–9, 10–11 | Downstream oxygen sensor heater current (bank 1, bank 2) | N÷13107 | 0 … 1.09 A | Two values that change together, 0–1.09 A, only with a warm engine; again only the pre-2013 layout fits |
| Unknown | `21 3A` | 12–14 | Unknown |  |  | Bits 0x08 and 0x04 of byte 12 are set once the engine is warm (perhaps heater-active flags) |
| Reference | `21 3C` | 1–2 | Injection volume, cylinder 1 (per 10 injections) | N÷32000 | 0 … 0.67 mL | Reference definition (the same for 41 models). Plausible: the slope against injection time corresponds to a 324 mL/min injector. Consumption from it is 9–16 % above the figure from the air flow, and one refuel measured at the pump came out another 4–7 % higher, so it is the closer of the two but reads slightly low. The value freezes during deceleration fuel cut |
| Reference | `21 3C` | 3–4 | Injection time, cylinder 1 | N÷1000 | 0 … 47.4 ms | Reference definition; 2.5 ms at idle, follows the load closely (r = 0.96); up to 47 ms while cranking |
| Reference | `21 3C` | 5 | Total fuel trim (bank 1) | A×100÷256−50 | -1.95 … 11.3 % | Reference definition; median 6.2 %, roughly like short-term + long-term trim of the standard PIDs (4.7 %) |
| Inferred | `21 3C` | 6 | Total fuel trim (bank 2) | A×100÷256−50 | -3.12 … 11.7 % | Not in the reference definitions. The difference to byte 5 goes the same way as the trim difference between the banks (7,842 reads, r = 0.42; low because the two are not read at the same moment), and the distribution roughly matches bank 2 |
| Verified | `21 3C 25` | all | Two data blocks in one request (send 21 3C 25) |  |  | [Confirmed] The engine computer accepts two block numbers in one $21 request: for 21 3C 25 the answer carries the 21 3C block (61 3C + 6 bytes) and then the 21 25 block (25 + 9 bytes), 18 bytes in three frames, decoding the same as the two read separately. Tried twice on the car (51 and 76 ms; the two separate reads take 91 ms). The app reads injection and P/R/N/D this way every 0.5 s. Whether other blocks can be combined like this, and how many at most, has not been tried |
| Reference | `21 41` | 1 | Throttle fully open learned value (sensor 1) | A×5÷256 | 0.92 … 0.94 V | Reference definition; 0.92–0.94 V on this car |
| Reference | `21 41` | 2 | Throttle fully open learned value (sensor 2) | A×5÷256 | 2.03 V | Reference definition; always 2.03 V on this car |
| Reference | `21 41` | 3 | Accelerator released learned value (sensor 1) | A×125÷256 | 19.5 … 20.0 ° | Reference definition; 19.5–20.0 on this car |
| Reference | `21 41` | 4 | Accelerator released learned value (sensor 2) | A×125÷256 | 39.6 … 40.0 ° | Reference definition; 39.6–40.0 on this car |
| Verified | `21 41` | 5 | Throttle target position | A×5÷256 | 0.76 … 1.21 V | Follows throttle position, standard PID 11 (r = 0.97) |
| Verified | `21 41` | 6–7 | Accelerator pedal opening | N×25÷4096 | 0 … 28.3 % | Follows pedal position, standard PID 49 (r = 0.97); 0 when released |
| Reference | `21 41` | 8–9 | Throttle motor supply voltage (+BM) | N×5÷4096 | 12.1 … 14.0 V | Reference definition; 12.1–14.1 V on this car |
| Verified | `21 41` | 10 | Accelerator pedal sensor 1 voltage | A×5÷256 | 0.78 … 1.46 V | Follows standard PID 49 (r = 0.98) |
| Verified | `21 41` | 11 | Accelerator pedal sensor 2 voltage | A×5÷256 | 1.58 … 2.25 V | Follows standard PID 49 (r = 0.98) |
| Verified | `21 41` | 12 | Throttle sensor 1 voltage | A×5÷256 | 0.76 … 1.21 V | Follows standard PID 11 (r = 0.97) |
| Verified | `21 41` | 13 | Throttle sensor 2 voltage | A×5÷256 | 2.32 … 2.89 V | Follows standard PID 11 (r = 0.96) |
| Verified | `21 41` | 14 | Throttle requested position | A×5÷256 | 0.76 … 1.21 V | Follows standard PID 11 (r = 0.97) |
| Reference | `21 41` | 15 | Throttle fully closed learned value | A×5÷256 | 0.68 V | Reference definition; always 0.68 V on this car |
| Reference | `21 41` | 16 | Throttle motor duty (opening) |  | 0 … 18 % | Reference definition; 0–18 on this car |
| Reference | `21 41` | 17 | Throttle motor duty (closing) |  | 0 … 24 % | Reference definition; 0–24 on this car |
| Reference | `21 41` | 18 | Throttle motor current | A×5÷64 | 0 … 1.56 A | Reference definition; 0–1.56 A on this car |
| Verified | `21 41` | 19 bit 0x08 | Accelerator at idle position |  | 0 / 1 (set in 19 of 42 reads) | Set in 0 % of reads with the pedal pressed, 94 % with it released |
| Verified | `21 41` | 19 bit 0x04 | Throttle at idle position |  | 0 / 1 (set in 17 of 42 reads) | Set in 0 % of reads with the pedal pressed, 94 % with it released |
| Reference | `21 41` | 19 bit 0x80, 0x20 | System guard / actuator supply | top 3 bits | 0 … 5 | Reference definition |
| Unknown | `21 44` | 1–24 | Unknown (constant) |  |  | Read 41 times, never changed; no reference definition |
| Reference | `21 45` | 2 | Engine speed at misfire | A×25 | 0 rpm | Reference definition; always 0 in the reads of this block |
| Reference | `21 45` | 3 | Load at misfire | A×4÷256 | 0 | Reference definition; always 0 in the reads of this block |
| Reference | `21 45` | 4–9 | Misfire count, cylinders 1–6 |  | 0 | Reference definition (six-cylinder layout); all 0 in the reads of this block |
| Reference | `21 45` | 10 | Misfire count, all cylinders |  | 0 | Reference definition (six-cylinder layout); always 0 in the reads of this block |
| Reference | `21 45` | 11–12 | Ignition count |  | 0 … 589 | Reference definition (six-cylinder layout); counts 0–589 and starts over |
| Reference | `21 45` | 13 | Misfire margin | A−128 | 42 … 127 % | Reference definition (six-cylinder layout); 42–127 on this car |
| Unknown | `21 45` | 1 | Unknown |  |  | Always 01 |
| Reference | `21 51` | 3–4 | Engine speed when the starter was released | N×100÷128 | 0 … 1,089 rpm | Reference definition. 0 with the ignition on and the engine not started, written once it runs; 598–1,089 rpm in 24 starts |
| Verified | `21 51` | 5 bit 0x01 | Engine has been started since ignition on |  | 0 / 1 (set in 1522 of 1541 reads) | 1 in all 1,514 reads with the engine running; 0 before the start, and still 1 after the engine is stopped with the ignition on. The reference calls it "number of starts", but it was never above 1 here |
| Verified | `21 51` | 6–7 | Distance since this engine start | N÷100 | 0 … 32.2 km | Against distance integrated from speed (52 checks): off by at most 0.02 km. The reference definition calls it "previous trip distance", which is wrong here |
| Inferred | `21 51` | 8 | Estimated engine oil temperature (for VVT) | A−40 | 37 … 94 °C | The reference calls it "VVT oil temperature"; on this car it practically equals coolant temperature (mean difference 1.2 °C), apart from keeping the previous trip's value for a minute or two after a start |
| Verified | `21 51` | 9 | Intake air temperature | A−40 | 16 … 56 °C | Agrees with standard PID 0F (mean difference 1.2 °C). The reference definition calls it "previous trip intake temperature", which is wrong here |
| Doubtful | `21 51` | 10 | "Engine oil temperature" in the reference, in fact ATF temperature | A−40 | 15 … 85 °C | Against the ATF temperature of 7E1 21 82 (705 reads): mean difference 1.2 °C, at most 3.1 °C, cold engine included; 22 °C away from coolant on average. This car has no readable engine oil temperature |
| Doubtful | `21 51` | 11 | As above, updated more slowly | A−40 | 20 … 85 °C | Same course as byte 10, keeps the old value right after a start |
| Verified | `21 51` | 12 | Outside temperature (raw value at the engine ECU) | A−40 | 8 … 60 °C | Against the instrument cluster's 7C0 21 64 (409 reads): mean difference 0.0 °C; reads high right after a start because of heat under the bonnet |
| Verified | `21 51` | 13 | Outside temperature (filtered) | A−40 | 8 … 41 °C | Against the instrument cluster's 7C0 21 64 (409 reads): mean difference −0.5 °C, steadier than byte 12 |
| Verified | `21 51` | 14–15 | Throttle opening | N×125÷16384 | 0 … 23.6 ° | Follows standard PIDs 4A / 47 (r = 0.98–0.99) |
| Reference | `21 51` | 16–17 | Idle control flow | N×10÷8192 | 3.14 … 14.8 | Reference definition; plausible on this car |
| Reference | `21 51` | 18–19 | Idle control opening | N×125÷16384 | 1.78 … 7.65 ° | Reference definition; plausible on this car |
| Reference | `21 51` | 22–23 | Idle control feedback | N×10÷8192−40 | -0.73 … 0.72 | Reference definition |
| Reference | `21 51` | 24–25 | Idle control learned value | N×10÷8192−40 | 2.86 … 3.49 | Reference definition |
| Reference | `21 51` | 26–27 | Electrical load compensation | N×10÷8192−40 | 0 … 0.78 | Reference definition |
| Verified | `21 51` | 28–29 | A/C load compensation | N×10÷8192−40 | 0 … 1.58 | Against the A/C compressor bit of 21 25: 0 in all 769 reads with the compressor off, above 0 in 464 of 468 with it on (up to 1.58) |
| Verified | `21 51` | 30 bit 0x80 | In P or N |  | 0 / 1 (set in 222 of 1541 reads) | Against the selector in 21 25: 1 in all 55 reads in P, 0 in 338 of 339 in D |
| Inferred | `21 51` | 20–21 | An idle load figure (name unknown) |  | 0 … 7977 raw | 0 right after a start; only updated while idling at a standstill (never changed in 680 stretches of driving). Medians: P/N 150 with A/C off and 176 with A/C on, D 263 and 351. No reference definition |
| Unknown | `21 51` | 1–2, 5 other bits, 31 | Unknown (reference: cranking time etc.) |  |  | Always 0, before and after starts too |
| Reference | `21 52` | 1–4 | Idle ignition advance control 1–4 | A÷16 | 0 … 6 ° | Reference definition; plausible on this car |
| Reference | `21 52` | 5–6 | Lowest engine speed | N×25÷32 | 0 … 125 rpm | Reference definition; 0–125 on this car |
| Inferred | `21 52` | 11–12 | Idle control correction (inferred, zero at 0x8000) | N−32768 | 0 … 1161 raw | 0 before the engine is started, highest after a cold start (1,161 at 20 °C), mostly 730–850 once warm; moves with idle control flow and opening (r = 0.77, 620 reads). No reference definition |
| Unknown | `21 52` | 7–10 | Unknown (reference: stall prevention, fuel cut time) |  |  | Never changed |
| Unknown | `21 54` | 1–14 | Unknown (constant) |  |  | Read 43 times, never changed; no reference definition |
| Verified | `21 55` | 1–5, 6–10 | Long-term fuel trim learned values by load range (bytes 1–5 bank 1, 6–10 bank 2) | (raw (0x80 = zero)) |  | [Structure confirmed] 10 bytes: bytes 1–5 are the learned long-term fuel trims of bank 1, bytes 6–10 those of bank 2, five load ranges each (range 1 = idle and the lowest load, higher numbers for higher load); 0x80 is zero. At low load the count of standard PID 07 / 09 (long-term trim, bank 1 / 2) = (range value − 0x80) ÷ 2 as a whole number, which makes one raw unit about 0.39 % (worked back from the data, not a definition). While learning it changes by 1 every 1–3 s; kept with the ignition off (identical after five days parked) |
| Unknown | `21 55` | 1–10 | Long-term fuel trim learned values: load limits of the ranges |  |  | [Open] How much load each of the five ranges covers has not been worked out from the data yet; bytes 3, 5, 8 and 10 did not change in three later recordings, so the ranges of those are even harder to see |
| Unknown | `21 A1` | 2, 8 | Unknown (two small values in a pair) |  |  | Bytes 2 and 8 move by a few steps, the rest is constant; no reference definition |
| Unknown | `21 A4` | 1–6 | Unknown (constant) |  |  | Read 41 times, never changed; no reference definition |
| Unknown | `21 A7` | 2, 8 | Unknown (two small values in a pair) |  |  | Bytes 2 and 8 move by a few steps, the rest is constant; no reference definition |
| Unknown | `21 A8` | 1–27 | Unknown (constant) |  |  | Read 41 times, never changed; no reference definition |
| Unknown | `21 AC` | 1–2 | Unknown (constant) |  |  | Read 41 times, never changed; no reference definition |
| Inferred | `21 AD` | 2–13, 15–26 | 12 two-byte values in two groups (guess: target / actual / drive of the dual VVT-i) |  |  | [Clue, not confirmed] 26 bytes. Apart from bytes 1 and 14 they are 12 two-byte values, high byte first (the low byte wraps past FF/00 when the high byte changes by 1), in two groups: bytes 2–13 and 15–26. Each group has three values per bank (2–3 against 8–9 and so on), which looks like target / actual / drive, possibly the control of the dual VVT-i (variable timing of the intake and exhaust camshafts). Which group is intake and which exhaust, and the scales, are not known. In earlier recordings bytes 15–16, 17–18, 21–22 and 23–24 ranged over 0–3,700, followed the load (r ≈ 0.9) and were near 0 at idle |
| Unknown | `21 AD` | 1, 14 | Unknown (always 0) |  |  | Always 00 in three later recordings; no reference definition |
| Unknown | `21 B1` | 1–8 | Unknown (constant) |  |  | Read 41 times, never changed; no reference definition |
| Unknown | `21 B5` | 1–30 | Unknown (constant) |  |  | Read 41 times, never changed; no reference definition |
| Reference | `21 C1` | 1–19 | Model / version text | text | GSV50# 2GRFE | Readable text, never changes (model code + engine or transmission type) |
| Reference | `21 C2` | 1–13 | Model / version text | text |  | Readable text, never changes |
| Unknown | `21 C4` | 1–7 | Unknown (constant) |  |  | Read 43 times, never changed; no reference definition |
| Unknown | `21 C9` | 1–6 | Unknown (constant) |  |  | Read 43 times, never changed; no reference definition |
| Unknown | `21 D1` | 8–9, 11 | Unknown |  |  | Only two different contents seen; no reference definition |
| Reference | `21 E1` | 1 | Number of stored trouble codes (history included) |  | left out | Reference definition (45 models) |
| Verified | `21 E1` | 3–4 | Ignition cycle counter |  | left out | Goes up by 1 with every ignition on; all ECUs give the same number |
| Verified | `21 E1` | 5–8 | Time since ignition on | N÷10 | 24.8 … 1,534 s | Goes up by exactly 10 a second; a few to a dozen seconds ahead of the engine run time (standard PID 1F), because the ignition is on before the engine starts |
| Unknown | `21 E1` | 2 | Unknown |  | 1 | Constant |
| Unknown | `21 E2` | 1–5 | Unknown (constant) |  |  | Read 43 times, never changed; no reference definition. 21 E2 has the same format on every ECU, probably ECU identification |
| Unknown | `21 E3` | 1–2 | Unknown (constant) |  |  | Read 43 times, never changed; no reference definition |

<a id="ecu-7e1"></a>

## Transmission ECU

`7E1 → 7E9` (also on 711 → 719). U660E six-speed automatic.

| Status | Request | Bytes | Data | Formula | Seen on this car | Basis |
|---|---|---|---|---|---|---|
| Verified | `21 01` | 1 | Calculated load | A×100÷255 | 0 … 83.9 % | Same as standard PID 04 (answered by the transmission ECU) [point by point, n = 12: r = 0.984, mean difference 1.01, largest 11.4] |
| Verified | `21 01` | 2 | Intake air temperature | A−40 | 23 … 59 °C | Same as standard PID 0F [point by point, n = 35: r = 0.994, mean difference 0.43, largest 2] |
| Verified | `21 01` | 3 | Coolant temperature | A−40 | 35 … 93 °C | Same as standard PID 05 [point by point, n = 35: r = 0.998, mean difference 0.26, largest 1] |
| Verified | `21 01` | 4–5 | Engine speed | N÷4 | 0 … 1,836 rpm | Same as standard PID 0C [point by point, n = 12: r = 0.994, mean difference 28.2, largest 99.2] |
| Verified | `21 01` | 6 | Vehicle speed |  | 0 … 59 km/h | Same as standard PID 0D [point by point, n = 12: r = 1.000, mean difference 0.25, largest 2] |
| Verified | `21 01` | 7–8 | Run time since engine start |  | 0 … 1606 s | Same as standard PID 1F [point by point, n = 7: mean difference 0.26, largest 0.82] |
| Verified | `21 01` | 9 | Throttle position | A×100÷255 | 15.3 … 27.8 % | Same as standard PID 11 [point by point, n = 10: r = 0.937, mean difference 0.16, largest 1.57] |
| Verified | `21 01` | 10 | Warm-ups since codes cleared |  | 255 | Same as standard PID 30 (always 255) [point by point, n = 10: mean difference 0, largest 0] |
| Verified | `21 01` | 11–12 | Distance since codes cleared | (km) | left out | Same as standard PID 31 [point by point, n = 10: r = 1.000, mean difference 0, largest 0] |
| Verified | `21 01` | 13–14 | Time since codes cleared | (min) | left out | Same as standard PID 4E [point by point, n = 3: mean difference 0.02, largest 0.07] |
| Verified | `21 01` | 15–16 | ECU supply voltage | N÷1000 | 11.8 … 14.0 V | Same as standard PID 42 [point by point, n = 22: r = 0.989, mean difference 0.03, largest 0.08] |
| Unknown | `21 06` | 1–9 | Unknown (constant) |  |  | Read 52 times, never changed; no reference definition |
| Verified | `21 20, 21 40, 21 60, 21 80, 21 A0, 21 C0, 21 E0` | 1–4 | Which data blocks are supported | bitmap: bit n = the n-th block after this one |  | Each list block covers the next 32 numbers (21 20, 21 40 …). Compared with what the scan could read: listed but refused by the ECU: 21 83; otherwise identical |
| Inferred | `21 22` | 1 | Accelerator opening (as used by the transmission) |  | 0 … 43 raw | Proportional to pedal position (r = 0.955), 0 when released; scale not known |
| Inferred | `21 22` | 2 | Throttle opening (as used by the transmission) |  | 0 … 38 raw | Proportional to throttle position (r = 0.977), 0 at idle; scale not known |
| Verified | `21 25` | 1 bit 0x04 | Brake light switch |  | 0 / 1 (set in 13 of 51 reads) | Set in 80 % of reads when decelerating, 19 % otherwise (51 reads); same position as in 7E0 21 25 |
| Verified | `21 25` | 3 bit 0x80/0x40/0x20/0x10 | P / R / N / D |  | 16 … 128 | Agrees with byte 4 of 7E0 21 25 in all 47 reads (note: byte 3 here, byte 4 on 7E0) |
| Doubtful | `21 25` | 5 bit 0x20 | S mode downshift (−)? |  | 0 / 1 (set in 1 of 51 reads) | Seen once, in D; position taken from the reference definition, too little evidence |
| Verified | `21 25` | 6 bit 0x04 | Neutral start switch (P or N) |  | 0 / 1 (set in 8 of 51 reads) | 1 in all 5 reads in P, 0 in all 41 in D |
| Unknown | `21 25` | 2, 4, 7 | Unknown |  |  | Always 00 |
| Unknown | `21 26` | 1–7 | Unknown (constant) |  |  | Read 48 times, never changed; no reference definition |
| Verified | `21 28` | 1–3 | Odometer | (km) | left out | Same as 7E0 21 28 |
| Unknown | `21 39` | 1 | Unknown (constant) |  |  | Read 48 times, never changed; no reference definition |
| Verified | `21 81` | 1 | Turbine (input shaft) speed NT | A×50 | 0 … 2750 rpm | In 4th, engine speed ÷ this byte = 50.8; divided by byte 4 it falls on the U660E ratios: 0.70, 1.00, 1.43, 1.9, 3.25 |
| Reference | `21 81` | 2–3 | Turbine speed sensor voltage | N÷13107 | 0.66 … 1.41 V | Reference definition; 0.67–1.41 V on this car, no independent check |
| Verified | `21 81` | 4 | Counter shaft (gear set output) speed NC | A×50 | 0 … 2750 rpm | Proportional to vehicle speed (28.4 rpm per km/h); turbine speed ÷ this = the gear ratio. The reference definition calls it "input shaft speed", which does not fit this car |
| Inferred | `21 81` | 5–6 | Counter shaft speed sensor voltage | N÷13107 | 0.66 … 1.42 V | Same structure as bytes 2–3, 0.66–1.42 V; the reference definition reads byte 5 as "output shaft speed × 50", which does not fit this car |
| Verified | `21 82` | 1–2 | ATF temperature | N÷256−40 | 16.2 … 85.6 °C | Reference definition (the same for 37 models). Independent check: after six stops of more than 12 hours it was within 1.3 °C of the coolant (16–30 °C), and then rose more slowly. 7E0 21 22 bytes 2–3 carry the same value |
| Verified | `21 85` | 1 | Current gear |  | 1 … 6 | Always 1 when parked; the gears appear at rising speeds; rpm ÷ speed of 3rd against 4th is 1.39 (ratio 1.42). Gears 1–6 all seen |
| Verified | `21 85` | 2 bit 0x20 and 3 bit 0x08 | Lock-up clutch engaging (slip control) |  | 0 / 1 (set in 7398 of 17016 reads) | In 330 switch-ons within one gear (3rd and up), slip (engine speed − turbine speed) fell from a median of about 335 rpm to about 35 rpm within two or three reads. Seen in every gear. Slip does not have to reach 0, so this is not full lock-up (that is 0x80). The two bits move together; 0x20 sometimes comes first |
| Verified | `21 85` | 2 bit 0x80 | Torque converter fully locked |  | 0 / 1 (set in 463 of 17016 reads) | Agrees with the reference definition. Set in 463 of 17,016 reads, all in 6th at 82–98 km/h; slip was within ±60 rpm in all 231 reads where it could be worked out |
| Unknown | `21 85` | 3 bit 0x10 | Unknown |  | always 1 | Always 1 (17,016 reads) |
| Reference | `21 C1` | 1–19 | Model / version text | text | GSV50# U660E | Readable text, never changes (model code + engine or transmission type) |
| Reference | `21 C2` | 1–13 | Model / version text | text |  | Readable text, never changes |
| Unknown | `21 C9` | 1–2 | Unknown (constant) |  |  | Read 43 times, never changed; no reference definition |
| Reference | `21 E1` | 1 | Number of stored trouble codes (history included) |  | left out | Reference definition (45 models) |
| Verified | `21 E1` | 3–4 | Ignition cycle counter |  | left out | Goes up by 1 with every ignition on; all ECUs give the same number |
| Verified | `21 E1` | 5–8 | Time since ignition on | N÷10 | 29.8 … 1,633 s | Goes up by exactly 10 a second; a few to a dozen seconds ahead of the engine run time (standard PID 1F), because the ignition is on before the engine starts |
| Unknown | `21 E1` | 2 | Unknown |  | 0 | Constant |
| Unknown | `21 E2` | 1–5 | Unknown (constant) |  |  | Read 41 times, never changed; no reference definition. 21 E2 has the same format on every ECU, probably ECU identification |
| Unknown | `21 E3` | 1 | Unknown (constant) |  |  | Read 40 times, never changed; no reference definition |

<a id="ecu-7b0"></a>

## ABS / stability control

`7B0 → 7B8` (also on 730 → 738). Identified by its contents: four wheel speeds, acceleration, yaw rate, steering angle.

| Status | Request | Bytes | Data | Formula | Seen on this car | Basis |
|---|---|---|---|---|---|---|
| Verified | `21 03` | 1 | Wheel speed: front right | A×1.28 | 0 … 66.6 km/h | All four follow standard vehicle speed (r ≈ 0.997). Which wheel: in turns bytes 1 and 3 are on the same side, and byte 1 is faster than byte 3 (front wheels run the wider arc); left and right from "positive steering angle = left" [point by point, n = 60: r = 0.998, mean difference 1.11, largest 5.68] |
| Verified | `21 03` | 2 | Wheel speed: front left | A×1.28 | 0 … 66.6 km/h | See front right [point by point, n = 60: r = 0.997, mean difference 1.28, largest 5.68] |
| Verified | `21 03` | 3 | Wheel speed: rear right | A×1.28 | 0 … 65.3 km/h | See front right [point by point, n = 60: r = 0.997, mean difference 1.26, largest 5.68] |
| Verified | `21 03` | 4 | Wheel speed: rear left | A×1.28 | 0 … 65.3 km/h | See front right [point by point, n = 60: r = 0.996, mean difference 1.4, largest 5.68] |
| Unknown | `21 04` | 1 | Unknown |  | 14 … 33 | Values 14–33, changes slowly; no reference definition |
| Verified | `21 05` | 1 | Lateral acceleration (second source) | A×36.36÷255−18.18 | -1.92 … 2.21 m/s² | Against the lateral acceleration of 21 47: r = 0.96 within 0.6 s (35 reads), 0.91 within 1.5 s (1,064 reads); unrelated to the fore-aft one (r = 0.06). The reference definition calls it "deceleration", which is the wrong axis here. Scale from the reference; the fit gives 0.0125 g per step (definition 0.0145 g) |
| Verified | `21 05` | 2 | Fore-aft acceleration (second source) | A×36.36÷255−18.18 | -2.35 … 3.07 m/s² | Against the fore-aft acceleration of 21 47: r = 0.98 within 0.6 s (35 reads), 0.0146 g per step, which agrees with the reference scale (0.0145 g); unrelated to the lateral one (r = 0.12) |
| Verified | `21 05` | 3–4 | Engine speed (as received by the ABS) |  | 0 … 2293 rpm | Agrees with standard PID 0C; no reference definition [point by point, n = 1106: r = 0.995, mean difference 8.91, largest 465] |
| Inferred | `21 05` | 5 | Accelerator opening (as received by the ABS) |  | 0 … 76 raw | Proportional to pedal position (r = 0.96), 0 when released; scale not known |
| Inferred | `21 05` | 6–7 | Signed value that follows engine load (perhaps engine torque) | N (signed)÷256 | -5.25 … 23.4 raw | Follows calculated load (r = 0.86); no reference definition, scale unknown. Only the top 3 bits of byte 7 are used, as the fraction: at idle two successive readings differ by just 0.125 (median of 584) |
| Verified | `21 06` | 1 | Yaw rate (sensor 1) | A−128 | -31 … 20 °/s | Same values as the yaw rate in 21 47 byte 3 |
| Reference | `21 06` | 2 | Yaw rate (sensor 2) | A−128 | -22 … 12 °/s | Reference definition; −22–+12 on this car, similar course to sensor 1 |
| Unknown | `21 06` | 3 | Unknown |  | 0 … 241 | 0–241, changes a lot |
| Unknown | `21 08` | 1 | Unknown (constant) |  |  | Always the same value |
| Unknown | `21 0A` | 1 | Unknown (constant) |  |  | Read 53 times, never changed; no reference definition |
| Inferred | `21 0C` | 1 | ABS ECU supply voltage (inferred) | A×0.08 | 12.2 … 14.2 V | Raw 153–178; at 0.08 V per step that is 12.2–14.2 V, about 0.4 V above the engine ECU's voltage. The scale is a guess |
| Unknown | `21 1C` | 1–2 | Unknown |  |  | Low 4 bits of byte 1 are 7 (8 once), high 4 bits 1–8; bit 0x80 of byte 2 toggles |
| Verified | `21 1D` | 1 bit 0x20 | Accelerator released (idle) signal |  | 0 / 1 (set in 33 of 53 reads) | Set in 0 % of reads with the pedal pressed, 94 % with it released; the reference definition has the same name (Main idle) |
| Verified | `21 1F` | 1 bit 0x80 | Brake light switch |  | 0 / 1 (set in 17 of 53 reads) | Against the brake light switch of 7E0 21 25: set in 12 of 13 reads with the brake pressed, 0 in 34 of 36 without |
| Reference | `21 1F` | 1 bit 0x40 | Parking brake |  | 0 / 1 (set in 10 of 53 reads) | Reference definition; on this car mostly set in P only |
| Unknown | `21 1F` | 1 bit 0x20 | Unknown |  | 0 / 1 (set in 2 of 53 reads) | Seen twice |
| Verified | `21 20, 21 40, 21 60, 21 80, 21 A0, 21 C0, 21 E0` | 1–4 | Which data blocks are supported | bitmap: bit n = the n-th block after this one |  | Each list block covers the next 32 numbers (21 20, 21 40 …). Identical to what the scan could read |
| Verified | `21 21` | 1 | Vehicle speed (ABS) | A×1.28 | 0 … 65.3 km/h | Agrees with standard vehicle speed (r = 0.992). The reference definitions have both × 1.28 and × 1.35; this car fits × 1.28 [point by point, n = 46: r = 0.992, mean difference 1.76, largest 7.8] |
| Unknown | `21 39` | 1 | Unknown (constant) |  |  | Read 48 times, never changed; no reference definition |
| Unknown | `21 3A` | 1 | Unknown flag |  | 0 … 8 | 00 / 08 |
| Unknown | `21 3D` | 1–2 | Unknown (constant) |  |  | Read 47 times, never changed; no reference definition |
| Unknown | `21 3F` | 1–2 | Unknown flags |  |  | Bit 0x80 of byte 1 and bits 0x20 / 0x01 of byte 2 toggle |
| Unknown | `21 41` | 1–2 | Unknown |  |  | Byte 1 is 10–55, byte 2 is 1D / 1E |
| Reference | `21 42` | 1–4 | Wheel acceleration (front right, front left, rear right, rear left) | A (signed)×1.56906 | -3.14 … 0 m/s² | Reference definition; only −2…+1 steps seen on this car |
| Verified | `21 43` | 1 | Vehicle speed (ABS, second place) | A×1.28 | 0 … 61.4 km/h | Agrees with standard vehicle speed (r = 0.993); no reference definition [point by point, n = 45: r = 0.993, mean difference 1.66, largest 10.0] |
| Inferred | `21 43` | 2 | Vehicle acceleration (signed) | A (signed)×0.0149 | -0.22 … 0.12 g | Follows acceleration derived from speed (r = 0.82), about 0.015 g per step (fitted); no reference definition |
| Reference | `21 46` | 1–3 | Deceleration / yaw sensor zero points |  |  | Reference definition; constant on this car |
| Unknown | `21 46` | 4–6 | Unknown (constant) |  |  | Never changed |
| Verified | `21 47` | 1 | Lateral acceleration (signed) | A (signed)÷50 | -0.42 … 0.42 g | While driving ≈ 0.96 × speed × yaw rate (r = 0.83). Positive = to the left. One step is 0.02 g ≈ 1.15° of tilt |
| Verified | `21 47` | 2 | Fore-aft acceleration (signed) | A (signed)÷50 | -0.48 … 0.34 g | ≈ 0.88 × acceleration derived from speed (r = 0.77, n = 2,759). Positive = accelerating [point by point, n = 5167: r = 0.713, mean difference 0.04, largest 0.28] |
| Verified | `21 47` | 3 | Yaw rate | A−128 | -48 … 37 °/s | ≈ 1.01 × speed × steering angle (r = 0.97); 0 when standing. Positive = turning left |
| Verified | `21 47` | 4–5 | Steering angle | N÷10−3276.8 | -555 … 590 ° | Median 0.0° when driving straight at speed; range −555…+590° (about 1.5 turns, full lock). Positive = left (Toyota convention; nothing here contradicts it) |
| Unknown | `21 59` | 1 | Unknown (constant) |  |  | Read 46 times, never changed; no reference definition |
| Inferred | `21 5A` | 1 bit 0x10 | Accelerator released signal |  | 0 / 1 (set in 31 of 47 reads) | Set in 12 % of reads with the pedal pressed, 93 % with it released; not in the reference definitions |
| Reference | `21 5A` | 1 bit 0x80/0x40/0x20, byte 2 | Traction / stability control intervention flags |  |  | Reference definition; never triggered in the recordings, always 0 |
| Unknown | `21 5F` | 1–2 | Unknown (constant) |  |  | Read 45 times, never changed; no reference definition |
| Unknown | `21 A4` | 1–8 | Unknown (constant) |  |  | Read 47 times, never changed; no reference definition |
| Unknown | `21 A6` | 1–2 | Unknown (constant) |  |  | Read 47 times, never changed; no reference definition |
| Unknown | `21 BE` | 1–2 | Unknown (constant) |  |  | Read 47 times, never changed; no reference definition |
| Reference | `21 E1` | 1 | Number of stored trouble codes (history included) |  | left out | Reference definition (45 models) |
| Verified | `21 E1` | 2–3 | Ignition cycle counter |  | left out | Goes up by 1 with every ignition on; all ECUs give the same number |
| Verified | `21 E1` | 4–7 | Time since ignition on | N÷10 | 30.0 … 1,625 s | Goes up by exactly 10 a second; a few to a dozen seconds ahead of the engine run time (standard PID 1F), because the ignition is on before the engine starts |
| Unknown | `21 E2` | 1–5 | Unknown (constant) |  |  | Read 47 times, never changed; no reference definition. 21 E2 has the same format on every ECU, probably ECU identification |

<a id="ecu-7c0"></a>

## Instrument cluster

`7C0 → 7C8`. Identified by its contents: speed, rpm, coolant, fuel float, outside temperature.

| Status | Request | Bytes | Data | Formula | Seen on this car | Basis |
|---|---|---|---|---|---|---|
| Reference | `21 12` | 5 bit 0x10 | Oil pressure switch |  | 0 / 1 (set in 2 of 58 reads) | Reference definition; rarely set (the engine was running in nearly all recordings) |
| Unknown | `21 12` | 1, 5 other bits | Unknown switches (reference: tail light cancel, seat belt, warning lamps …) |  |  | Bit 0x01 of byte 1 and bits 0x01 / 0x02 of byte 5 toggle; meaning not checked |
| Verified | `21 13` | 1 | Battery voltage (measured by the instrument cluster) | A÷10 | 12.2 … 14.2 V | About 0.25 V above the engine ECU's voltage (standard PID 42), same course; same as the reference definition [point by point, n = 3: mean difference 0.25, largest 0.28] |
| Verified | `21 20, 21 40, 21 60, 21 80, 21 A0, 21 C0, 21 E0` | 1–4 | Which data blocks are supported | bitmap: bit n = the n-th block after this one |  | Each list block covers the next 32 numbers (21 20, 21 40 …). Compared with what the scan could read: 18 blocks are readable without being listed (21 81, 21 82, 21 92, 21 93, 21 C1, 21 C2, 21 C3, 21 C4, 21 C6, 21 C7, 21 CB, 21 CC, 21 CD, 21 CE, 21 D2, 21 D4, 21 D5, 21 D7), so every number has to be tried |
| Verified | `21 21` | 1 | Vehicle speed (instrument cluster) |  | 0 … 74 km/h | Agrees with standard vehicle speed (r = 0.995, slope 1.006) [point by point, n = 46: r = 0.995, mean difference 1.35, largest 7] |
| Verified | `21 22` | 1 | Engine speed (instrument cluster) | A×50 | 0 … 1850 rpm | Agrees with standard engine speed (r = 0.97), steps of 50 rpm; no reference definition [point by point, n = 42: r = 0.968, mean difference 48.1, largest 376] |
| Verified | `21 23` | 1 | Coolant temperature (instrument cluster) | A÷2 | 51.5 … 94.5 °C | Agrees with standard coolant temperature (r = 0.997, 1 °C higher on average) [point by point, n = 37: r = 0.997, mean difference 1.08, largest 2.5] |
| Verified | `21 29` | 1 | Panel fuel reading (the value the cluster works out for the fuel gauge) | A÷2 | 11.5 … 64.0 units | Renamed: this row used to be called the tank float, but the float sender's own reading is 21 C4 (float reading C4). [Confirmed] It is not the same quantity as C4: the raw value stops at 128 (64 units) and changes slowly; "worked out by the cluster" is a name taken from this behaviour. After 30 L of fuel it jumped from 38 to 64 units and stayed there; it falls by about 1.4 units per litre burned by injection (1 unit ≈ 0.7 L, not 1 L) and is strongly affected by the tilt of the body (2.8 units per degree sideways). The reference definitions read it as litres, litres ÷ 2 or gallons; none of them fits |
| Verified | `21 64` | 1 | Outside temperature (the one on the display) | A÷2−40 | 11.0 … 25.0 °C | Matches a photo of the display (16 °C at raw 112) and the engine ECU's outside temperature (7E0 21 51 byte 13, 409 reads, mean difference 0.5 °C); changes in steps of 1 °C. No reference definition. It is not a fuel value |
| Unknown | `21 81` | 1–4 | Unknown (constant) |  |  | Never changed; parts of it may be related to the odometer |
| Unknown | `21 82, 21 CB` | 1–12 | Unknown (constant) |  |  | Multi-frame answer; the scans only received the first 11 bytes |
| Unknown | `21 92, 21 93, 21 C7, 21 CC, 21 CD, 21 CE, 21 D2, 21 D4, 21 D5` | all | Unknown (constant, alternating 00 and FF) |  |  | Looks like empty record slots; the scans only received the first 11 bytes |
| Unknown | `21 A1` | 1 | Unknown (constant) |  |  | Read 44 times, never changed; no reference definition |
| Unknown | `21 A7` | 1 | Unknown (constant) |  |  | Read 44 times, never changed; no reference definition |
| Verified | `21 C1` | 6–8 | Refuel log of the instrument cluster: odometer at the fill (oldest of three records) | N + 65536 × k (km) | left out | The cluster keeps the last three refuels, 8 bytes each, all in the same layout (bytes 1–8, 9-16, 17-24, newest last); a new fill pushes out the oldest. Only the low 16 bits of the odometer are stored, so add the multiple of 65,536 that fits. Four records were checked against a fuel log: all within 1 km. No reference definition |
| Inferred | `21 C1` | 2–3 | Refuel log: tank sender before the fill | N÷256 | left out | The larger this value, the more fuel went in, in the same order for all four records. The same kind of figure as 21 C4 (higher = less fuel); whether the scale is exactly the same is not known |
| Inferred | `21 C1` | 4–5 | Refuel log: tank sender after the fill | N÷256 | left out | 17–19 after filling to click-off, close to the lowest value seen with a full tank |
| Unknown | `21 C1` | 1, 9, 17 | Unknown |  |  | First byte of each record, always C0 |
| Unknown | `21 C2` | 1–4 | Unknown (constant) |  |  | Read 44 times, never changed; no reference definition |
| Unknown | `21 C3` | 1–3 | Unknown (constant) |  |  | Read 46 times, never changed; no reference definition |
| Verified | `21 C4` | 1 | Float reading (C4): the tank sender's own reading (1 byte, higher = less fuel) |  | 11 … 117 raw | Renamed (used to be called the raw tank sender value). [Confirmed] Against the panel fuel reading 21 29 over 123 reads (21 29 unchanged for 4 s either side): r = −0.98, 21 29 ≈ 68.8 − 0.249 × this value (between 46 and 62 units); below 46 units the relation is not a straight line and cannot be converted like this. With the engine running it stays at about 12–13 after filling up (21 29 is then stuck at 64 units, so 21 29 does not show the part above that stop); once off the stop it starts from 24, with no readings in between. While driving the fuel moves and every read differs. No reference definition. The app corrects the fuel level only with readings taken with the engine running and the car in P |
| Verified | `21 C4` | 1 (with voltage) | Float reading (C4) changes in proportion to the supply voltage |  | 11 … 117 raw | [Effect confirmed, factor open] Same spot, same fuel: 39 with the ignition on and the engine off at 12.2 V, 44 with the engine running at 13.6 V; in four before/after-start comparisons all were within 1 of what proportional scaling gives. Whether it is exactly proportional, and the factor, are not settled: the evidence is only these four and three stops at high voltage, and there are no stops at 12.5–13.2 V or above 14.1 V. The app scales every reading to 13.5 V before using it (C4 × 13.5 ÷ adapter voltage ATRV); this correction is preliminary |
| Inferred | `21 C6` | 1 | Temperature inside the instrument cluster (inferred, lower = warmer) |  | 77 … 159 raw | [Not confirmed] Changes very slowly, mostly by 1 at a time, a median of 3 minutes apart. While driving with the A/C on, 39 of 48 changes went up (cooler); with it off, 36 of 46 went down (warmer). Highest just after switching on on cold mornings (159, 137), lowest just after getting in after a day parked (77–79). In three later recordings (336 readings) it is negatively correlated with the intake air temperature (r = −0.94; outside temperature r = −0.55, coolant r = −0.29), but within each recording it changes by only 1–7, so the correlation comes mostly from differences between recordings and shows no more than a correlation. The inference "temperature inside the cluster" is neither proven nor ruled out; with no temperature reference it cannot be turned into degrees |
| Unknown | `21 D7` | 1–3 | Unknown (constant) |  |  | Read 44 times, never changed; no reference definition |
| Reference | `21 E1` | 1 | Number of stored trouble codes (history included) |  | left out | Reference definition (45 models) |
| Verified | `21 E1` | 2–3 | Ignition cycle counter |  | left out | Goes up by 1 with every ignition on; all ECUs give the same number |
| Verified | `21 E1` | 4–7 | Time since ignition on | N÷10 | 16.1 … 1,577 s | Goes up by exactly 10 a second; a few to a dozen seconds ahead of the engine run time (standard PID 1F), because the ignition is on before the engine starts |
| Unknown | `21 E2` | 1–5 | Unknown (constant) |  |  | Read 46 times, never changed; no reference definition. 21 E2 has the same format on every ECU, probably ECU identification |

<a id="ecu-7c4"></a>

## Air conditioning

`7C4 → 7CC` (also on 7C6 → 7CE). Identified by its contents: cabin and outside temperature, sunlight, evaporator, doors.

| Status | Request | Bytes | Data | Formula | Seen on this car | Basis |
|---|---|---|---|---|---|---|
| Verified | `21 20, 21 40, 21 60, 21 80, 21 A0, 21 C0, 21 E0` | 1–4 | Which data blocks are supported | bitmap: bit n = the n-th block after this one |  | Each list block covers the next 32 numbers (21 20, 21 40 …). Identical to what the scan could read |
| Reference | `21 21` | 1 | Cabin temperature | A×63.75÷255−6.5 | 25.8 … 31.8 °C | Reference definition; around 31 °C with the A/C off, down to 26 °C after 25 minutes with it on |
| Verified | `21 22` | 1 | Outside temperature (raw sensor value) | A×89.25÷255−23.3 | 16.2 … 27.4 °C | Against the display's outside temperature (47 reads): 1.1 °C higher on average; up to 8 °C high right after a start (heat under the bonnet) |
| Reference | `21 24` | 1 | Sunlight sensor (driver side) |  | 0 … 62 | Reference definition; falls from 32 in the afternoon to 0 at dusk |
| Inferred | `21 25` | 1 | Sunlight sensor (passenger side) |  | 0 … 60 | Same course as the driver side; not in the reference definitions |
| Verified | `21 26` | 1 | Coolant temperature (as received by the A/C) | A×89.25÷255+1.3 | 51.3 … 90.5 °C | Agrees with standard coolant temperature (r = 0.993) [point by point, n = 37: r = 0.993, mean difference 0.74, largest 2.5] |
| Doubtful | `21 29` | 1 | Set temperature (driver side) |  | 10 … 13 raw | The reference definition reads it as °C, but values of 10–13 are clearly not degrees; looks like a step number |
| Inferred | `21 2A` | 1 | Set temperature (passenger side) |  | 10 … 13 raw | Always the same as 21 29; not in the reference definitions |
| Unknown | `21 2B, 21 2C` | 1–2 | Unknown (two similar 16-bit numbers) | N−32768 | 248 … 1814 | Minus 32768 they are 320–1,640, nearly equal in both blocks and changing slowly; no reference definition |
| Reference | `21 3C` | 1 | Blower level |  | 0 … 1 | Reference definition; normally 0, 1 while the A/C was on |
| Verified | `21 3D` | 1 | Outside temperature (corrected, as used for the display) | A×81.6÷255−30.8 | 15.0 … 23.0 °C | Against the instrument cluster's 7C0 21 64 (44 reads): mean difference 0.0 °C, at most 0.8 °C |
| Reference | `21 41` | 1, 2 | Air mix door (driver side), target / actual |  | 65 … 105 pulses | Reference definition; normally 105, 72–83 with the A/C on; the two bytes are always equal |
| Inferred | `21 42` | 1, 2 | Another door, target / actual (inferred: passenger side air mix) |  | 5 … 45 pulses | Normally 5, 27–39 with the A/C on, moving opposite to 21 41; no reference definition |
| Reference | `21 43` | 1, 2 | Air outlet door, target / actual |  | 8 pulses | Reference definition; always 8 / 8 here |
| Reference | `21 44` | 1, 2 | Recirculation door, target / actual |  | 7 pulses | Reference definition; always 7 / 7 here |
| Reference | `21 4B` | 1 | Evaporator temperature | A×89.25÷255−29.7 | 3.2 … 31.2 °C | Reference definition; 25–31 °C normally, down to 9 °C with the A/C on |
| Reference | `21 4C` | 1–2 | Evaporator target temperature | N÷100−327.68 | 1 … 6.21 °C | Reference definition; 1.0 normally, 6.2 with the A/C on |
| Reference | `21 53` | 1 | Refrigerant pressure | A×375105÷25500−456.68 | 544 … 985 kPa | Reference definition; plausible on this car |
| Unknown | `21 55` | 1 | Unknown (changes with the A/C) |  | 0 … 137 | Normally 00, 60 with the A/C on |
| Unknown | `21 61` | 1 | Unknown (constant) |  |  | Read 46 times, never changed; no reference definition |
| Unknown | `21 76` | 1–2 | Unknown |  | 788 … 854 | Around 845 normally, 813 with the A/C on |
| Unknown | `21 7C` | 1 | Unknown (constant) |  |  | Read 46 times, never changed; no reference definition |
| Unknown | `21 7E` | 1 | Unknown (constant) |  |  | Read 46 times, never changed; no reference definition |
| Unknown | `21 81` | 1–3 | Unknown (constant) |  |  | Read 46 times, never changed; no reference definition |
| Unknown | `21 82` | 1–3 | Unknown (constant) |  |  | Read 46 times, never changed; no reference definition |
| Unknown | `21 84` | 1 | Unknown (constant) |  |  | Read 47 times, never changed; no reference definition |
| Unknown | `21 85` | 1 | Unknown (constant) |  |  | Read 46 times, never changed; no reference definition |
| Unknown | `21 89` | 1 | Unknown (constant) |  |  | Read 46 times, never changed; no reference definition |
| Unknown | `21 98, 21 9A` | 1 | Unknown flags |  | 0 … 8 | 21 9A changed from 00 to C0 when the A/C was first switched on, and stayed there |
| Unknown | `21 D1` | 1 | Unknown (constant) |  |  | Read 45 times, never changed; no reference definition |
| Verified | `21 D2` | 1 | Ignition cycle counter, low byte |  | left out | Always equal to the low 8 bits of the ignition cycle counter in 21 E1 |
| Unknown | `21 D2` | 2–3 | Timer (inferred) |  | left out | Counts up from a small number after every ignition on |
| Unknown | `21 D3` | 1–4 | Unknown (constant) |  |  | Read 44 times, never changed; no reference definition |
| Unknown | `21 D4` | 1–4 | Unknown (constant) |  |  | Read 44 times, never changed; no reference definition |
| Reference | `21 E1` | 1 | Number of stored trouble codes (history included) |  | left out | Reference definition (45 models) |
| Verified | `21 E1` | 3–4 | Ignition cycle counter |  | left out | Goes up by 1 with every ignition on; all ECUs give the same number |
| Verified | `21 E1` | 5–8 | Time since ignition on | N÷10 | 27.9 … 1,616 s | Goes up by exactly 10 a second; a few to a dozen seconds ahead of the engine run time (standard PID 1F), because the ignition is on before the engine starts |
| Unknown | `21 E1` | 2 | Unknown |  | 0 | Constant |
| Unknown | `21 E2` | 1–5 | Unknown (constant) |  |  | Read 44 times, never changed; no reference definition. 21 E2 has the same format on every ECU, probably ECU identification |

<a id="ecu-7a0"></a>

## Electric power steering (inferred)

`7A0 → 7A8` (also on 7A1 → 7A9). Not in the reference data. Has speed, rpm and several paired sensor readings.

| Status | Request | Bytes | Data | Formula | Seen on this car | Basis |
|---|---|---|---|---|---|---|
| Verified | `21 03` | 1–2 | Vehicle speed | N÷10 | 0 … 75.8 km/h | Agrees with standard vehicle speed (r = 1.00, slope 0.0993) [point by point, n = 48: r = 0.997, mean difference 1.25, largest 5.8] |
| Verified | `21 06` | 1–2 | Engine speed |  | 0 … 1807 rpm | Agrees with standard engine speed (r = 0.99, slope 0.99) [point by point, n = 48: r = 0.992, mean difference 22.1, largest 234] |
| Unknown | `21 07` | 1–2 | Unknown |  | 0 … 4218 | 0–4,218 |
| Unknown | `21 08` | 1–2 | Unknown (signed, both directions) | N (signed) | -3808 … 5854 | −3,808…+5,854; in a power steering ECU a value that swings both ways is usually steering torque or motor current, which could not be checked |
| Unknown | `21 09` | 1–2 | Unknown (signed) | N (signed) | -457 … 336 | −457…+336 |
| Unknown | `21 0A` | 1–2 | Unknown |  | 850 … 920 | 850–920, changes very little |
| Unknown | `21 0B` | 1–2 | Unknown |  | 615 … 720 | 615–720 |
| Unknown | `21 0C` | 1–2 | Unknown |  | 613 … 717 | 613–717, close to 21 0B (like a redundant pair of sensors) |
| Unknown | `21 15` | 1–2 | Unknown (signed) | N (signed) | -342 … 367 | −342…+367 |
| Unknown | `21 16` | 1–2 | Unknown |  | 0 … 16,203 | 0–16,203 |
| Unknown | `21 19` | 1–2 | Unknown |  | 247 … 288 | 247–288 |
| Unknown | `21 1A, 21 1B, 21 1C` | 1–2 | Unknown (three similar values) |  | 116 … 172 | 116–172; the three phases of a motor often look like this, which could not be checked |
| Verified | `21 20, 21 40, 21 60, 21 80, 21 A0, 21 C0, 21 E0` | 1–4 | Which data blocks are supported | bitmap: bit n = the n-th block after this one |  | Each list block covers the next 32 numbers (21 20, 21 40 …). Identical to what the scan could read |
| Unknown | `21 21, 21 22` | 1 | Unknown (two similar values) |  | 108 … 150 | 108–152 |
| Unknown | `21 41` | 1–2 | Unknown (constant) |  |  | Read 48 times, never changed; no reference definition |
| Unknown | `21 42` | 1 | Unknown (constant) |  |  | Read 48 times, never changed; no reference definition |
| Unknown | `21 44` | 1 | Unknown (constant) |  |  | Read 48 times, never changed; no reference definition |
| Unknown | `21 45` | 1 | Unknown (constant) |  |  | Read 47 times, never changed; no reference definition |
| Unknown | `21 47` | 1 | Unknown (constant) |  |  | Read 47 times, never changed; no reference definition |
| Unknown | `21 48` | 1–2 | Unknown (constant) |  |  | Read 46 times, never changed; no reference definition |
| Inferred | `21 51` | 1 | Supply voltage (inferred) | A÷10 | 12.4 … 14.4 V | Raw 124–144; at 0.1 V per step that is 12.4–14.4 V. The scale is a guess |
| Unknown | `21 57` | 1 | Unknown flag |  | 0 … 1 | 00 / 01 |
| Unknown | `21 E1` | 1 | Unknown (constant) |  |  | Read 47 times, never changed; no reference definition |
| Unknown | `21 E2` | 1–5 | Unknown (constant) |  |  | Read 47 times, never changed; no reference definition. 21 E2 has the same format on every ECU, probably ECU identification |

<a id="ecu-7b4"></a>

## Purpose not determined

`7B4 → 7BC` (also on 7B5 → 7BD). Not in the reference data; only engine speed was recognised.

| Status | Request | Bytes | Data | Formula | Seen on this car | Basis |
|---|---|---|---|---|---|---|
| Unknown | `21 01, 21 04, 21 07, 21 08` | 1 | Unknown (constant) |  |  | Always 00, 00, 00 and 01 |
| Unknown | `21 03` | 1 | Unknown flag |  | 0 … 1 | 00 / 01 |
| Verified | `21 09` | 1–2 | Engine speed | N÷4 | 0 … 2,376 rpm | Agrees with standard engine speed (r = 0.99, slope 0.247) [point by point, n = 46: r = 0.994, mean difference 25.5, largest 142] |
| Verified | `21 20, 21 40, 21 60, 21 80, 21 A0, 21 C0, 21 E0` | 1–4 | Which data blocks are supported | bitmap: bit n = the n-th block after this one |  | Each list block covers the next 32 numbers (21 20, 21 40 …). Identical to what the scan could read |
| Reference | `21 E1` | 1 | Number of stored trouble codes (history included) |  | left out | Reference definition (45 models) |
| Verified | `21 E1` | 2–3 | Ignition cycle counter |  | left out | Goes up by 1 with every ignition on; all ECUs give the same number |
| Verified | `21 E1` | 4–7 | Time since ignition on | N÷10 | 53.8 … 1,619 s | Goes up by exactly 10 a second; a few to a dozen seconds ahead of the engine run time (standard PID 1F), because the ignition is on before the engine starts |
| Unknown | `21 E2` | 1–5 | Unknown (constant) |  |  | Read 45 times, never changed; no reference definition. 21 E2 has the same format on every ECU, probably ECU identification |

<a id="ecu-780"></a>

## Airbag ECU

`780 → 788` (also on 784 → 78C). Toyota's usual address. Practically constant; 23 blocks need security access.

| Status | Request | Bytes | Data | Formula | Seen on this car | Basis |
|---|---|---|---|---|---|---|
| Unknown | `21 01, 21 05, 21 06, 21 0A, 21 0B, 21 EC` | 1 | Unknown (constant) |  |  | Always 00 or 01 |
| Unknown | `21 03` | 1–27 | A text string (airbag ECU configuration) |  |  | Readable text that never changes; the text itself is left out here |
| Verified | `21 20, 21 40, 21 60, 21 80, 21 A0, 21 C0, 21 E0` | 1–4 | Which data blocks are supported | bitmap: bit n = the n-th block after this one |  | Each list block covers the next 32 numbers (21 20, 21 40 …). Identical to what the scan could read |
| Unknown | `21 61 to 21 74, 21 A5, 21 A6, 21 21` |  | These blocks exist, but need security access |  |  | The ECU answers 7F 21 33 (security access denied), 23 blocks in all |
| Reference | `21 E1` | 1 | Number of stored trouble codes (history included) |  | left out | Reference definition (45 models) |
| Verified | `21 E1` | 3–4 | Ignition cycle counter |  | left out | Goes up by 1 with every ignition on; all ECUs give the same number |
| Verified | `21 E1` | 5–8 | Time since ignition on | N÷10 | 181 … 1,510 s | Goes up by exactly 10 a second; a few to a dozen seconds ahead of the engine run time (standard PID 1F), because the ignition is on before the engine starts |
| Unknown | `21 E1` | 2 | Unknown |  | 0 | Constant |
| Unknown | `21 E2` | 1–5 | Unknown (constant) |  |  | Read 5 times, never changed; no reference definition. 21 E2 has the same format on every ECU, probably ECU identification |
| Unknown | `21 E3` | 1 | Unknown (constant) |  |  | Read 5 times, never changed; no reference definition |

<a id="ecu-7d0"></a>

## Head unit / navigation (inferred)

`7D0 → 7D8`. The reference data only has the parking brake here.

| Status | Request | Bytes | Data | Formula | Seen on this car | Basis |
|---|---|---|---|---|---|---|
| Verified | `21 20, 21 40, 21 60, 21 80, 21 A0, 21 C0, 21 E0` | 1–4 | Which data blocks are supported | bitmap: bit n = the n-th block after this one |  | Each list block covers the next 32 numbers (21 20, 21 40 …). Identical to what the scan could read |
| Unknown | `21 21, 21 52, 21 61, 21 63` | all | Unknown (constant) |  |  | Almost all 00 |
| Inferred | `21 42` | 1 | Supply voltage (inferred) | A÷10 | 12.8 … 14.9 V | Raw 128–149; at 0.1 V per step that is 12.8–14.9 V. The scale is a guess |
| Reference | `21 62` | 1 bit 0x02 | Parking brake (or P) |  | 0 / 1 (set in 8 of 45 reads) | The reference definition calls it parking brake; 1 in all 5 reads in P, 0 in all 31 in D |
| Inferred | `21 62` | 1 bit 0x08, 0x10 | Unknown (perhaps side lights / headlights) | (A>>3)&3 | 0 … 3 | The two bits were set one after the other at dusk and stayed set; dimming a screen needs the light signal, so this may be it. No evidence |
| Verified | `21 62` | 2 | Vehicle speed |  | 0 … 64 km/h | Agrees with standard vehicle speed; not in the reference definitions [point by point, n = 37: r = 0.991, mean difference 1.78, largest 10.0] |
| Reference | `21 E1` | 1 | Number of stored trouble codes (history included) |  | left out | Reference definition (45 models) |
| Verified | `21 E1` | 2–3 | Ignition cycle counter |  | left out | Goes up by 1 with every ignition on; all ECUs give the same number |
| Verified | `21 E1` | 4–7 | Time since ignition on | N÷10 | 17.0 … 1,590 s | Goes up by exactly 10 a second; a few to a dozen seconds ahead of the engine run time (standard PID 1F), because the ignition is on before the engine starts |
| Unknown | `21 E2` | 1–5 | Unknown (constant) |  |  | Read 43 times, never changed; no reference definition. 21 E2 has the same format on every ECU, probably ECU identification |
