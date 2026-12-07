---
version: 1
slug: camera-phone-hotspot
primary_target: cross-platform/app/lib/camera_hotspot_view.dart
related_targets:
  - cross-platform/app/lib/camera.dart
  - cross-platform/app/lib/camera_connection_view.dart
  - cross-platform/app/lib/camera_hotspot_discovery.dart
  - cross-platform/native/ios/Classes/HueviaCameraDiscovery.m
  - cross-platform/app/android/app/src/main/java/cc/huevia/sharedapp/NativeCameraDiscovery.java
---

# Phone hotspot connection contract

MODE: Operate. Preserve Huevia's incumbent paper-white / charcoal palette, top Wi-Fi / USB choice, native typography and LegacyGlassSheet material. The user approved [V2](../../docs/design/nikon-phone-hotspot-review-20261129/v2/README.md) by replying “开始” on 2026-11-29.

FLOW: Within Nikon Wi-Fi show two stacked choices, camera hotspot / phone hotspot. The phone-hotspot path gives setup help and automatically searches; discovered cameras remain unconnected until the user selects and connects. Multiple candidates require an explicit choice. Only a real Nikon identity and capability handshake establishes success, then return to the invoking page without loading photos here.

ADVANCED: No address field in the main phone-hotspot view. The quiet Advanced row opens one frosted sheet with optional manual local IPv4 input. Empty / invalid input cannot submit. Failure to discover does not force manual entry or mark any camera as connected.

OWNERSHIP: Discovery has its own bounded request and cancellation channel, never opens PTP or cancels a camera session. Leaving, backgrounding and changing methods retire old results. Hotspot sockets bind to a verified local source; direct camera Wi-Fi and USB retain their existing guards. Use actual service endpoints, never the phone's gateway or an assumed camera IP.

EVIDENCE: See [implementation and validation](../../docs/validation/phone-hotspot-v2-20261129/README.md). Fixture screenshots are explicitly distinguished from device screenshots and camera interoperability evidence. Z6 II infrastructure pairing and real Android/iPhone hotspot compatibility still require physical-camera testing.
