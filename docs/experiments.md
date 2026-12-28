# Experiments

Flashes performed on a real TRVZB, in order. Each entry records the image, how
it differs from stock, and the outcome.

## 1. Version-strings-only image (1.4.5 / MCU 1.3.2)

**Question:** does the device accept a self-supplied OTA, and does the
application-MCU part of it actually get written?

**Image:** stock 1.4.4 with 9 bytes changed, built by
`python3 -I tools/build_ota.py work/trvzb_v1.4.5-verstest.ota --mcu-version 1.3.2
--file-version 0x1405` (reproduced byte for byte by the golden test):

- outer header: file version `0x1404` → `0x1405`; header string
  `vers:00001404,00001301` → `vers:00001405,00001302`
- both slots: the three `1.3.1` version strings → `1.3.2`

No code byte changed. SHA-512:

```
cc146b65c5056c0aefc009a282b70ff4dc297424431be420043af8a398384396
024b1a5c761aa66e7e7041230d18f06c39ff288cb36d538ee1a1e03499820f56
```

Built with the tools at commit `ef0a73b`.

**Delivery:** served from the Zigbee2MQTT data directory through
`ota.zigbee_ota_override_index_location: ota/local-index.json`. Zigbee2MQTT
offered it (`update_available: true`) and started the transfer on 2026-11-12
at 12:47 UTC, estimated at 1661 s (6645 chunks).

**Device before:** installed version 5124, battery 69 %, valve opening and
closing degree 100, idle steps 297, closing steps 343, setpoint pinned at 35 °C.

**Outcome: accepted.** Zigbee2MQTT reported the upgrade complete with status
`ok` at 13:38:50 UTC, about 51 minutes after starting: the transfer took about
30 minutes, then the Zigbee SoC installed and rejoined the network at 13:34.
Zigbee2MQTT now shows installed version 5125, but that is the header of the
image it served, not a value read from the device. The SoC's own OTA client
attribute `currentFileVersion` still reads 5124, and `software_build_id`
stays `1.4.4`: the SoC application is stock and carries its version built in.

**Device after:** all settings kept (setpoint 35 °C, opening and closing degree
100, child lock on): data flash was not touched. Battery 69 % → 65 %: one
flash costs about 4 %.

**Was the MCU part written? Unknown.** Zigbee2MQTT exposes no
application-MCU version. The motor calibration values changed (idle steps
297 → 314, closing steps 343 → 342), which shows the MCU restarted and re-ran
its travel calibration, but both outcomes restart it: on a transfer failure
(`0x53d2`–`0x53e6`) the MCU sets settings `+5`, saves, and reaches the same
reset (`0x1d9c`) as the success path. So the device runs either `1.3.1` (stock,
checksum rejected) or `1.3.2`. Until that is known, plan the next MCU version
above `1.3.2`, and do not assume stock `1.3.1` would be refused or accepted.
The knob patch's visible behaviour will be the first real observable.

The transfer itself very likely happened. After the last image block (14:22:23
local time) the valve was nearly silent for 12 minutes, rebooted at 14:34:00
and sent its first `UpgradeEndRequest` at 14:38:35. That matches Sonoff's own
account of the SoC updating the MCU between the last block and that request
(see `update-and-recovery.md`). The checksum is less likely to have failed than
first thought: the OTA file carries no checksum for the MCU part, so the SoC must
compute the sum it notifies from the stored bytes.

**Candidate observable (2026-11-12, after the loop was cleared and a power
cut):** ZCL Discover Attributes on endpoint 1 found one undocumented attribute:
`0xfc11`/`0x0011`, a character string, here the bytes `01 02 13 02`. Neither
zigbee-herdsman-converters nor the ZHA quirk defines it. `13 02` matches MCU
1.3.2 in Sonoff's header notation (`vers:…,00001302`). It is not yet known
whether the SoC fills it from the MCU or from the image header it forwarded.
The MCU can report its version live: it answers the version query `0x0B`
with the packed version parsed from its own version string (`0x4dfe`), and its
update-success report `0x0e` carries the new version (`0x53e8`–`0x5402`). The
value survived the power cut, which favours a live readout. Nothing else on
`genBasic` (`swBuildId` 1.4.4 is the SoC), client-side `genOta` or `0xfc11`
carries a version. Read it with Zigbee2MQTT's `read` converter on cluster
`0xfc11`, attribute 17.

**Still open:** whether `0xfc11`/`0x0011` reflects the running MCU. The next
accepted or refused flash settles it.

**Aftermath: an update retry loop (found the same day).** From the moment the
update installed (14:34) valve-1 rejoined the network every 1–5 minutes; no
other device rejoined, and it had not rejoined once in the 14 hours before.
Each rejoin wakes the screen (the network-status handler `0x5688` calls
`display_wake`) and the battery fell about 2 % an hour.

A debug capture shows the cycle: the valve sends `UpgradeEndRequest` for 5125
with status success, about 13 s later it reboots and rejoins, then after one
to five minutes asks again. Its ZCL transaction number is 14 every time, so
each cycle is a full reboot. Zigbee2MQTT had no update session left to answer
in. Pulling the batteries did not stop it, so the state is in flash.

A temporary Zigbee2MQTT extension then answered three requests with exactly
the `upgradeEndResponse` zigbee-herdsman sends (`currentTime` 0,
`upgradeTime` 1, the request's transaction number). The valve rebooted ~13 s
after each answer and asked again, as before.

While looping the valve ignored every update offer ("device didn't respond"),
never sent an image query of its own, and a factory reset (knob held while
inserting the batteries, `FA`) cleared the application MCU's settings but left
the Zigbee SoC's network and the loop untouched.

**Cause: the image header's version differs from the SoC's built-in one.**
The SoC runs Silicon Labs' standard OTA client (gecko_sdk
`plugin/ota-client/ota-client.c`). Every time the network comes up,
`determineDownloadFileStatus()` inspects the stored image: a fully downloaded
image whose header version **differs** from the running version (a constant
built into the SoC application, 5124 here) is verified and installed again
via `UpgradeEndRequest`. The image's header says 5125 while its SoC
application is stock 1.4.4, so every install boots into the same mismatch.
This explains every symptom: the fixed 5125 in each request, a full reboot per
cycle, offers ignored (Image Notify is dropped in that state, and the client
never reaches the query state), and no effect from answering or resetting.
The same loop is reported on a SONOFF ZBMINIR2 (no application MCU) after a
header-only version bump, so it says nothing about the application-MCU
transfer: **whether the MCU accepted 1.3.2 is still unknown.**

**Fix: a ZCL Default Response with status ABORT (`0x95`) to the
`UpgradeEndRequest`.** In the client, a non-success default response in
`WAITING_FOR_UPGRADE_MESSAGE` reaches `upgradeEndResponseParse()` →
`downloadAndVerifyFinish(SERVER_ABORTED)` and returns to querying instead of
installing. zigbee-herdsman sends nothing outside an update session (the
command declares a response, so no automatic default response either). A
temporary Zigbee2MQTT external extension sent the ABORT at 18:18:13 local
time; the reboots stopped (the last was 18:13:56), and the OTA client then read
`imageUpgradeStatus` 0 (normal) and `currentFileVersion` 5124. **The abort
survives a power cut:** after a battery pull (rejoin at 18:39:32) the valve
sent no `UpgradeEndRequest` for 10 minutes, where the loop always asked within
1–5 minutes of booting. So the SoC discards the stored image on a server
abort, as the ZBMINIR2 report describes, and the extension was removed.

The planned recovery, `1.4.6-recovery` (stock content, header 5126), would
have restarted the loop at 5126 and was cancelled. Re-sending stock 1.4.4
cannot clean the storage either: the client skips an offer whose version
equals its running one.

Settings lost to the factory reset were written back from the snapshot taken
before it; the motor calibration values (idle and closing steps, limit
voltages) were re-measured by the device itself.

## 2. Letter-L canary (1.4.7 / MCU 1.3.3)

**Question:** does the application MCU accept and run a modified image
delivered by OTA on the stock 1.4.4 SoC firmware?

**Image:** release `1.4.7-canary` (tag `release/1.4.7-canary`): stock 1.4.4
with the MCU version raised to 1.3.3, file version `0x1407`, and patch set
`patches/canary-letter-l`, which draws the letter L with every segment lit.
No code byte changed; 11 bytes differ from stock in total. SHA-512:

```
310cbcd53861b692b0a2ce2b1a3d41ffa957971ad4b0efaf943b2b2b13a1987b
5246a09cdfa2ca6eff6ba391da781f05de88156134c9a3c399d5803a4a7471e3
```

**Delivery:** local index entry from `just index 1.4.7-canary`, with the ABORT
extension (`abort-stale-ota-end.mjs`, armed for file version `0x1407`) loaded
first. `ota_update/update` at 19:11:04 local time on 2026-11-12.

**Device before:** battery 61 %, mode heat, setpoint 35 °C, child lock off.

**Timeline:** last image block 19:45:40; 11.5 minutes of silence while the
SoC fed the MCU; reboot and rejoin 19:57:19; `UpgradeEndRequest` for 5127 at
19:59:40, answered by the extension's ABORT in the same second and by
zigbee-herdsman's own `upgradeEndResponse`. No reboot followed, so the ABORT
won and the SoC did not re-install; zigbee-herdsman gave up waiting for the
announce and logged "updated from 5124 to 5127", which only echoes the header.
No further request or rejoin came.

**Outcome: accepted.** Holding the knob for child lock shows `8C` instead of
`LC`. So the application MCU accepts a modified payload: the SoC computes the
notified checksum from the stored bytes, and the version gate passed (1.3.3
over whatever experiment 1 left). Delivery on the stock SoC firmware works
with the ABORT extension in place.

**Device after:** settings kept (mode heat, setpoint 35 °C, frost protection
7 °C). The MCU re-ran its travel calibration after restarting, with clearly
different results: closing steps 631 (340 after the factory reset), idle steps
20 (314), opening and closing limit voltages 2928 and 3131 mV (2060 and 2946).
The code is stock, so this is a physical re-measurement; watch whether the
valve still regulates normally.

`0xfc11`/`0x0011` read empty from the reboot until at least 20:01 (it held
`01 02 13 02` long after the previous boot), so the SoC fills it some time
after booting. That points to a live readout from the MCU; the value should
become `01 02 13 03`.

## 3. Knob patch (1.4.8 / MCU 1.3.4)

**Image:** release `1.4.8-knob` (tag `release/1.4.8-knob`): stock 1.4.4, MCU
version 1.3.4, file version `0x1408`, patch set `patches/knob-valve-percent`.
SHA-512:

```
c5284248aba199667a763457612907673255bd222bc1f06c621d8e5553b4fb38
f49584e461cee980d1c1ca9d9b8cefbda107c47b4567fd7fd9ea42557a509a32
```

**Delivery:** as for the canary, with the ABORT extension armed for `0x1408`.
`ota_update/update` at 20:08:14 local time on 2026-11-12; last block about
20:45:20; reboot 20:56:55; `UpgradeEndRequest` for 5128 at 20:57:57, aborted
in the same second, no reboot after it. The extension was removed and the local
index emptied at 21:00.

**Device before:** battery 61 %, mode heat, setpoint 35 °C, opening 76 % (set by
the Home Assistant thermostat), child lock off.

**Outcome: accepted.** The woken screen shows the valve opening (52) instead of
the setpoint, and each detent steps it by 10 %. Zigbee2MQTT received every step
as a `valve_opening_degree` report (52 → 62 → 72 → 52), so the patch's
datapoint 119 report reaches Home Assistant.

**Device after:** settings kept. The post-update travel calibration came out
normal again (closing steps 335, idle steps 313, limit voltages 1808 and
2713 mV), so the canary's 631 / 20 was a one-off measurement.

**Home Assistant side (from 21:35):** the blueprint described in
`docs/operating-model.md` replaced the old automations, which forced heat mode
and wrote the opening in every mode. Tested on the valve the same evening:
- a detent switches to manual and Home Assistant leaves the opening alone;
- a short press returns to auto and the thermostat's value is applied at once;
- turning down to `OF` switches the thermostat off, and turning up from `OF`
  returns to auto with the thermostat on;
- an opening set remotely while in auto (as the slider does) switches to
  manual and keeps the value.

## 4. Version-strings-only image on SoC 1.4.9 (1.4.10 / MCU 1.3.2)

**Question:** does a valve on SoC 1.4.9 accept a self-supplied image, and does
the ABORT end the update there as on 1.4.4?

**Image:** release `1.4.10-verstest`: stock 1.4.9 with 10 version bytes changed
and no code byte. SHA-512:

```
81482586e0e609302daea9ab658d0a9bffec5552a603d5936f811d69e6c98b13
a983f540a6102e53e2a60e3155dc380e6076d1c9681ed8a7eb958a7465d0d786
```

**Delivery:** Zigbee2MQTT 2.14.3, `ezsp` adapter, ABORT extension armed for
`0x1410`. The index went into the request itself (`"url": "ota/<index>.json"` in
`bridge/request/device/ota_update/update`), so neither the configuration nor
Zigbee2MQTT's own index was touched. Started at 21:39:13 local time on
2026-12-27, last block about 22:12:45, `UpgradeEndRequest` for 5136 at
22:34:56, aborted in the same second. No further request and no rejoin until the
extension was removed at 22:46:30. No power cut was tested.

**Outcome: accepted.** `0xfc11`/`0x0011` went from `01 02 13 01` to
`01 02 13 02`.

**Device before:** battery 100 %, mode off, screen direction 2, temperature
calibration -1.2, accuracy -0.6, idle steps 218, closing steps 562.

**Device after:** the valve lay loose, off the radiator, and the travel
calibration after the restart failed: the screen showed `F5` (Sonoff's FAQ: no
valve detected), and idle steps, closing steps and all three voltages read 0.
Screen direction, temperature calibration and accuracy read as defaults too
(0, 0, -1.0), but only in the SoC's copies: after two presses of the knob
(`F5` -> `iN` -> `Ad`) they read 2, -1.2 and -0.6 again, so the MCU kept its
settings. Calibration in the air gave idle steps 30 and closing steps 750.

## 5. The valve-zero patch on SoC 1.4.9 (1.4.11 / MCU 1.3.3)

**Question:** does the patched image boot, and does the SoC pass a screen
direction of 3 (and so 100-150) to the MCU unchanged?

**Image:** release `1.4.11-valve-zero`: stock 1.4.9 with `patches/valve-zero`
and the version strings, 198 bytes changed. SHA-512:

```
55035e3be7943b61b4dc9bf0f2fb00b682107306b1e22c388a4c295a73bf7b50
54145e460772f2a659b0ee253c7b6d50f3c546cc3b27ffec59d094963db0f603
```

**Before (valve-5, mounted, MCU 1.3.2):** battery 100 %, mode heat, setpoint 22
°C, opening and closing degree 100, idle steps 53, closing steps 358, limit
voltages 2744 / 2781. Flow, judged by ear with 69 °C supply: silent at 7, 8 and
9 %, a faint hiss from 10 %; a second run after 100 % -> 0 %, at 9 and 10 %
only, gave the same. Smart temperature control (`0x6017` = 2) had to be off:
with it on, the valve ignores the opening and closing degree.

**Delivery:** as in experiment 4, ABORT extension armed for `0x1411`. Started
at 23:23 local time on 2026-12-27, last block about 23:56:40, MCU restart about
00:08:14, `UpgradeEndRequest` for 5137 at 00:10:30, aborted in the same second.
No further request until the extension was removed at 00:22:58.

**Outcome: accepted and running.** `0xfc11`/`0x0011` reads `01 02 13 03`. The
calibration after the restart passed by itself (idle 49, closing 366, limit
voltages 1803 / 2608), battery 100 %, and all settings were kept. A write of 3
at 00:21:43 started the calibration: the owner saw `CA`, so **the SoC passes the
value through**. Two more requests, through the converter at 00:39:23 and
00:43:06, gave no visible `CA`, though the owner heard the motor. The screen was
asleep at the second and may have been at the first: the `CA` screen (`0x2924`)
draws without waking the display (from the image).

The reported steps and limit voltages stayed as after the restart all three
times. A normal move flags only datapoint 116 for sending (`0x4b5a`), and no
call of the report function `0x4bb8` found by static search flags 112-115, so
after a calibration on request these readings are probably old.

**Margin of 20 steps:** it drives the motor against more load: the motor voltage
while closing went from 1417-1434 to 1761-2003. Flow by ear, supply cooling from
55 to 48 °C: from 14 % after the two calibrations, 14 % again after one more
closing, 16 % after eleven more (0 % -> 12 % -> 0 %). So the margin does not add
up in full (that would be about 70 points); a slow drift is possible but within
what this method can miss. The step from 10 to 14 % probably comes from the
calibration, not the margin (inferred, by ear): after one more calibration the
owner found 14 % again going from 100 % straight to 13 %, with no closing to 0 %
and so no margin, and the calibration itself does not use it. The start of flow
shifts a little with every calibration.

**Not tested yet:** a margin other than the default (writes of 100-150 very
probably pass like 3, but none was seen to take effect), the threshold after
many cycles without a calibration, and a restart after a write of 3.

`tools/zigbee2mqtt/valve-zero-converter.mjs` adds both controls to Zigbee2MQTT.
