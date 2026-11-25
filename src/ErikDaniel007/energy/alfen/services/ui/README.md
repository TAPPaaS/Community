# alfen:ui service

The network access that consumers of `alfen:ui` need to reach the alfen device.

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/80`: Alfen web UI (HTTP)
  - `TCP/443`: Alfen web UI (HTTPS)

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "alfen:ui"]
```

## Fields

`alfen:ui` declares no fields.
