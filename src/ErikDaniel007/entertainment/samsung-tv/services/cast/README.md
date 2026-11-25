# samsung-tv:cast service

Auto-pinhole declaration (#173) for the 'cast' service of the Samsung TV. SmartView API ports + Wake-on-LAN (UDP 9) so HA can wake the TV from standby.

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/8001`: Samsung SmartView API (HTTP)
  - `TCP/8002`: Samsung SmartView API (HTTPS)
  - `UDP/9`: Wake-on-LAN magic packet (HA wakes TV from standby)

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "samsung-tv:cast"]
```

## Fields

`samsung-tv:cast` declares no fields.
