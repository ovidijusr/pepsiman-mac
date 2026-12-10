# Oracle Probe Requests

Single-owner queue for `rit10-desktop` dynamic probes.
RE agents append requests here; the Oracle agent executes them and records outputs in `oracle/`, `goldens/`, `poses/`, and `logs/`.

Format:
- `[ID]` `(requester)` — What to hook/call/capture, expected output path, status (`OPEN` | `DONE`).
