# synology:surveillance service

Auto-pinhole declaration (#173) for the 'surveillance' service (Synology Surveillance Station).

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/9900`: Surveillance Station portal (HTTP)
  - `TCP/9901`: Surveillance Station portal (HTTPS)
  - `TCP/554`: Surveillance Station RTSP live view

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "synology:surveillance"]
```

## Fields

`synology:surveillance` declares no fields.
