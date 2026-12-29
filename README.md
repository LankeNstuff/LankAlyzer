# LankAlyzer

Wi-Fi analyser for iPhone (iOS 26). Built entirely on GitHub's Macs.

## Get the app

Every push builds an unsigned `LankAlyzer.ipa` and attaches it to the **Test build** release. Sign and install it with your usual sideloading tool.

## What it does

| Screen | Shows | Needs |
|---|---|---|
| scan | Devices on the Wi-Fi you have joined, passively or actively | Nothing |
| air | Nearby and hidden networks, channel congestion; nearby Bluetooth devices | Networks: a scan pasted from Apple's AirPort Utility, or a sensor (which also shows clients). Bluetooth: nothing |
| live | Signal, traffic and router delay graphs, signal by room, Wi-Fi or provider check | Signal needs a Shortcut (guide in the app) |
| log | Saved scans, changes between scans, CSV and JSON export | Nothing |
| setup | Shortcut guide, sensor, new-device alerts, demo | Nothing |

iOS does not let apps list nearby networks, listen to raw Wi-Fi traffic or read hardware addresses. That is why live results on the `air` screen need a sensor. The app side is ready and [documented](docs/SENSOR_PROTOCOL.md); the sensor's own software is not written yet.

The connection check contacts Cloudflare's public speed test (up to 400 MB) and only runs when started by hand.

**Passive** scans only send the standard Bonjour query and never contact a device directly. **Active** scans contact every address on the network. Use them on networks you own or may test.

## Layout

- `Core/`: logic with no iOS dependencies. Test it on any machine with `swift test --package-path Core`.
- `App/`: the iOS app.
- `project.yml`: turned into an Xcode project by [XcodeGen](https://github.com/yonaskolb/XcodeGen).
