# Davros homelab

Single-node homelab. Apps are reachable on the LAN, plus Tailscale for remote access.

## Language

**Nextcloud**:
Personal file sync, photo auto-upload, calendar and contacts service for one user. LAN-only, never public.
_Avoid_: cloud (hostname only), drive

**Data dir**:
Nextcloud's own storage for the user's files and uploaded photos. Lives on HD2TB.
_Avoid_: storage, volume

**Media pool**:
The ZFS pool (`/mnt/pool-data`) holding the tv and movies library plus other app dirs, owned by the arr apps and Jellyfin.
_Avoid_: ZFS, pool-data, NAS

**External storage mount**:
The whole Media pool exposed inside Nextcloud for browsing and editing. Read-write.
_Avoid_: share, mount

**HD2TB**:
The 2TB disk backing app data (`local-path` volumes) and nightly backups.
_Avoid_: appdata disk

**Media identity**:
The uid/gid 1000 shared by arr apps, qBittorrent, Jellyfin and Nextcloud so they can all write Media pool files.
_Avoid_: PUID, www-data

**Immich**:
Photo and video service for the household's phone uploads; replaces Nextcloud for photos. LAN-only (plus Tailscale).
_Avoid_: photos app, gallery

**Photo library**:
Immich's own storage for original photos and videos. Lives on HD2TB, separate from the Nextcloud Data dir.
_Avoid_: upload dir, media (that is the Media pool)

**Takeout import**:
One-time load of the existing Google Photos archive into Immich, run from a workstation.
_Avoid_: migration
