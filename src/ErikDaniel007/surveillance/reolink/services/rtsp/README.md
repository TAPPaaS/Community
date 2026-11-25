# reolink:rtsp service

Auto-pinhole declaration (#173) for the 'rtsp' service. Standard RTSP ports — works with any RTSP-capable camera. Consumers that only need live streaming or HA generic_camera declare dependsOn: ["reolink:rtsp"].

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/554`: RTSP standard
  - `TCP/8554`: RTSP alt

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "reolink:rtsp"]
```

## Fields

`reolink:rtsp` declares no fields.
