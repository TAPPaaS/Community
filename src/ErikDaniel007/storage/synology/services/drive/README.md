# synology:drive service

Auto-pinhole declaration (#173) for the 'drive' service (Synology Drive web portal and sync client).

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/10002`: Synology Drive portal (HTTP)
  - `TCP/10003`: Synology Drive portal (HTTPS)
  - `TCP/6690`: Synology Drive desktop client sync

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "synology:drive"]
```

## Fields

`synology:drive` declares no fields.
