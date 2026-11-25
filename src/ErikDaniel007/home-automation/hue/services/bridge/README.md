# hue:bridge service

Auto-pinhole declaration (#173) for the 'bridge' service of the Philips Hue bridge. HTTP(S) API for HA-side scene/light control.

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/80`: Hue bridge HTTP API
  - `TCP/443`: Hue bridge HTTPS API

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "hue:bridge"]
```

## Fields

`hue:bridge` declares no fields.
