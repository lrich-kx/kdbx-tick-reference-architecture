# Live fixtures

What the bridge's read-only adapters parse (`viz/scripts/live.q`, checked by `viz/scripts/live-test.q`).

- `stack-summary.txt` is `stack.sh summary` recorded from an iw stack on the bash runner; `stack-summary-dead.txt` is
  the same with the RDB's row as the summary prints a dead instance.
- `compose-ps-real.ndjson` is `docker compose ps --all --format json` recorded from iw as a Compose project, with the
  host's paths in its labels replaced.
- The rest are written by hand in each tool's documented output format, since no systemd host, supervisord or cluster
  was at hand: `systemctl show -p Id,ActiveState,SubState,MainPID,ActiveEnterTimestamp,Result`, `supervisorctl status`,
  `docker compose ps --format json` (one object per line, and the array earlier Compose versions print),
  `kubectl get pods -o json`, and the Prometheus query API's instant-vector answer.
