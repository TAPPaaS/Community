# synology:nfs service

Auto-pinhole declaration (#173) for the 'nfs' service (NFS file shares).

## What a consumer gets

- **Network access**: `pinhole.json` opens these ports from the consumer to the device, as an auto-pinhole (#173):
  - `TCP/2049`: NFS file shares
  - `UDP/2049`: NFS file shares
  - `TCP/111`: NFS portmapper
  - `UDP/111`: NFS portmapper

Nothing is installed on the device or on the consumer.

## How to use it

```json
"dependsOn": ["network:rules", "synology:nfs"]
```

## Fields

`synology:nfs` declares no fields.
