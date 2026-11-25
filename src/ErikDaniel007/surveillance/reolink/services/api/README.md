# reolink:api service

Auto-pinhole declaration (#173) for the 'api' service. Reolink-specific ports required by the Home Assistant native Reolink integration (motion events, two-way audio, PTZ, smart detection). Consumers using HA generic_camera do not need this service.

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/80`: Reolink HTTP API
  - `TCP/443`: Reolink HTTPS API
  - `TCP/8000`: ONVIF / Reolink HTTP management
  - `TCP/9000`: Reolink Basic Port (required by HA native integration)

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "reolink:api"]
```

## Fields

`reolink:api` declares no fields.
