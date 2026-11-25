# synology:photos service

Auto-pinhole declaration (#173) for the 'photos' service (Synology Photos web portal).

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/5080`: Synology Photos portal (HTTP)
  - `TCP/5443`: Synology Photos portal (HTTPS)

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "synology:photos"]
```

## Fields

`synology:photos` declares no fields.
