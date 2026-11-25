# shelly-fleet:control service

Auto-pinhole declaration (#173) for the 'control' service of the Shelly relay/PM fleet. HTTP API consumed by HA for state + control.

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/80`: Shelly HTTP API

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "shelly-fleet:control"]
```

## Fields

`shelly-fleet:control` declares no fields.
