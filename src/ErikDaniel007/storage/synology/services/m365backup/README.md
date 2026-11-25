# synology:m365backup service

Auto-pinhole declaration (#173) for the 'm365backup' service (Active Backup for Microsoft 365 portal).

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/28003`: Active Backup for Microsoft 365 portal (HTTP)
  - `TCP/28004`: Active Backup for Microsoft 365 portal (HTTPS)

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "synology:m365backup"]
```

## Fields

`synology:m365backup` declares no fields.
