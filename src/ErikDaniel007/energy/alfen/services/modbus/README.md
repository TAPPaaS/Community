# alfen:modbus service

The network access that consumers of `alfen:modbus` need to reach the alfen device.

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/502`: Modbus TCP (HA integration)

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "alfen:modbus"]
```

## Fields

`alfen:modbus` declares no fields.
