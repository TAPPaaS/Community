# synology:media service

Auto-pinhole declaration (#173) for the 'media' service (Synology DLNA/media server).

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `UDP/1900`: DLNA/SSDP media discovery
  - `TCP/50001`: DLNA media streaming

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "synology:media"]
```

## Fields

`synology:media` declares no fields.
