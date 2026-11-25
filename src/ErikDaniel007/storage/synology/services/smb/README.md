# synology:smb service

Auto-pinhole declaration (#173) for the 'smb' service (Synology file shares over SMB / NetBIOS).

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/139`: SMB NetBIOS session
  - `TCP/445`: SMB over TCP
  - `UDP/137`: NetBIOS name service
  - `UDP/138`: NetBIOS datagram

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "synology:smb"]
```

## Fields

`synology:smb` declares no fields.
