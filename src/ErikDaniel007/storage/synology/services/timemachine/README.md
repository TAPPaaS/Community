# synology:timemachine service

Auto-pinhole declaration (#173) for the 'timemachine' service (macOS Time Machine over SMB).

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/445`: Time Machine over SMB

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "synology:timemachine"]
```

## Fields

`synology:timemachine` declares no fields.
