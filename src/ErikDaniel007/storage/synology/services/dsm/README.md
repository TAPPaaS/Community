# synology:dsm service

Auto-pinhole declaration (#173) for the 'dsm' service (Synology DSM administrative web UI).

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/5000`: DSM web UI (HTTP)
  - `TCP/5001`: DSM web UI (HTTPS)

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "synology:dsm"]
```

## Fields

`synology:dsm` declares no fields.
