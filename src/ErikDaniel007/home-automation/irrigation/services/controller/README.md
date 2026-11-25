# irrigation:controller service

Auto-pinhole declaration (#173) for the 'controller' service of the irrigation controller. HTTP(S) for HA-side schedule/zone control.

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/80`: Irrigation controller HTTP API
  - `TCP/443`: Irrigation controller HTTPS API

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "irrigation:controller"]
```

## Fields

`irrigation:controller` declares no fields.
