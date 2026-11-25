# synology:activebusiness service

Auto-pinhole declaration (#173) for the 'activebusiness' service (Synology Active Backup for Business).

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/5510`: Active Backup for Business agent communication
  - `TCP/8001`: Active Backup for Business portal (HTTP)
  - `TCP/8002`: Active Backup for Business portal (HTTPS)

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "synology:activebusiness"]
```

## Fields

`synology:activebusiness` declares no fields.
