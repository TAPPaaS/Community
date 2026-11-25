# alfen:discovery service

The network access that consumers of `alfen:discovery` need to reach the alfen device.

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `UDP/36549`: Alfen discovery broadcast

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "alfen:discovery"]
```

## Fields

`alfen:discovery` declares no fields.
