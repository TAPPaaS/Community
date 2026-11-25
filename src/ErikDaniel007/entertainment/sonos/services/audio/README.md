# sonos:audio service

The network access that consumers of `sonos:audio` need to reach the sonos device.

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/1400`: Sonos control API (SOAP)
  - `TCP/1443`: Sonos control HTTPS (WSS)
  - `TCP/4070`: Spotify Connect endpoint
  - `TCP/4444`: Sonos firmware OTA updates

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "sonos:audio"]
```

## Fields

`sonos:audio` declares no fields.
