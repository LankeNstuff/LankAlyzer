# Sensor protocol

How an optional, separate Wi-Fi sensor sends what it hears to LankAlyzer over Bluetooth LE. iOS does not let an app listen to other networks, so a second device has to do it.

**Status:** the app side is implemented. No sensor firmware exists yet, and the app has not been tested with real hardware. The demo sends its invented data through the same messages.

The code is the reference: `Core/Sources/LankCore/SensorProtocol.swift` and `App/Engine/SensorLink.swift`.

## Rules for a sensor

- Only listen. A sensor must never transmit on Wi-Fi: no deauthentication, no probe requests, no other injected frames.
- Report only the fields below. Do not capture, store or forward message contents.
- Learn hidden names only by overhearing a device that joins on its own.
- Stop listening when the phone disconnects.

## Bluetooth

| | UUID | Use |
|---|---|---|
| Service | `7C1A0001-5B6E-4C41-9D2F-4C414E4B0001` | Must be in the advertisement |
| Events | `7C1A0002-5B6E-4C41-9D2F-4C414E4B0001` | Sensor to phone, notify |
| Control | `7C1A0003-5B6E-4C41-9D2F-4C414E4B0001` | Phone to sensor, write (with response if offered) |

The sensor needs an MTU of at least 48 bytes, because each notification carries exactly one whole message of up to 45 bytes. The app shows the sensor's Bluetooth name. It connects to the first sensor it finds and reconnects by itself while the person wants a sensor.

The link has no pairing or encryption of its own. Anyone nearby could imitate a sensor, so the app treats every message as untrusted.

## Encoding

- The first byte is the message type.
- Integers are little-endian. RSSI is a signed byte in dBm.
- A MAC address is 6 bytes in the usual written order.
- Text is one length byte followed by that many bytes of UTF-8, at most 32.
- Band: `0` 2.4 GHz, `1` 5 GHz, `2` 6 GHz.
- The app ignores unknown types and messages that are cut short, and ignores extra bytes at the end.

## Events

| Type | Fields after the type byte |
|---|---|
| `0x01` Network | BSSID (6), channel (1), band (1), width (1), RSSI (1), security (1), name (text) |
| `0x02` Device | BSSID (6), device MAC (6), RSSI (1), frames since the last report (2) |
| `0x03` Status | current channel (1), battery percent (1, `255` if unknown), firmware version (text) |
| `0x04` Hidden name | BSSID (6), name (text, not empty) |

- **Width:** `0` 20, `1` 40, `2` 80, `3` 160, `4` 320 MHz.
- **Security:** `0` unknown, `1` open, `2` WEP, `3` WPA, `4` WPA2, `5` WPA2/WPA3, `6` WPA3, `7` enterprise, `8` Enhanced Open.
- **Hidden networks:** send an empty name, or the zero bytes from the beacon.
- **Order:** send a network before its devices. The app drops a device whose network it does not know.
- **Devices:** multicast addresses are rejected.

One report per network per second is plenty: the app updates its screens four times a second.

## Commands

| Bytes | Meaning |
|---|---|
| `0x10` | Listen on all channels in turn |
| `0x11`, BSSID (6), channel (1), band (1) | Stay on one channel and report only this network |
| `0x12` | Stop |

The app sends the current command again after every reconnection.

## What the app keeps

Networks not heard for five minutes are dropped, except while the sensor is listening to a single one. At most 600 networks and 250 devices per network are held. Nothing is saved unless the person saves the scan.
