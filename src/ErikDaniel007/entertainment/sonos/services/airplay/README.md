# sonos:airplay service

The network access that consumers of `sonos:airplay` need to reach the sonos device.

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/7000`: Sonos AirPlay control
  - `UDP/7000-7100`: Sonos AirPlay RAOP audio timing

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "sonos:airplay"]
```

## Fields

`sonos:airplay` declares no fields.
