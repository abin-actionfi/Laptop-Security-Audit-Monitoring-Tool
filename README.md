# Laptop Security Audit & Monitoring Tool

Tooling for securing and monitoring a small fleet of Ubuntu laptops. It does three things:

- **Hardens** a laptop at provisioning time — firewall, USB blocking, screen lock, password policy, admin accounts
- **Audits** it weekly, unattended, and writes a report of what it found
- **Monitors** the whole fleet from one Grafana dashboard

The audit is read-only and runs on a schedule. The hardening and cloud scripts run once, by hand, when a laptop is being set up.

> **Authorised use only.** The audit lists running processes and scans `/home`. Run it only on systems you own or have written permission to audit.

---

## What's in here

| Script | When it runs | As | What it does |
|---|---|---|---|
| `harden.sh` | Once, at provisioning | root | Applies the security settings. **Dry run by default** — prints what it would change and changes nothing until you pass `--apply`. |
| `install.sh` | Once, at provisioning | root | Copies the audit to `/opt/laptop-audit` and schedules it with a systemd timer |
| `audit.sh` | Weekly, by the timer | root | Runs every check, writes a report, writes metrics for the dashboard |
| `setup-cloud.sh` | Once, at provisioning | the employee | Connects Google Drive with rclone and points Documents, Downloads and Pictures at it |

`harden.sh` and `setup-cloud.sh` are **not** installed to `/opt`. They run from a clone of this repository, which is deleted once the laptop is set up. Only the audit stays on the machine.

Step-by-step provisioning instructions are in the runbook. The short version:

```bash
sudo ./harden.sh                                     # dry run — read the output first
sudo ./harden.sh --apply --admin-password 'secret'
sudo ./install.sh
# log out, log in as the employee
./setup-cloud.sh --client-id ... --client-secret ... --redirect-folders
```

---

## Requirements

- Ubuntu 24.04 (uses `dpkg`, `apt-check`, `ufw`, `dconf`, `pwquality`)
- systemd and logrotate — both standard
- `sudo` access for provisioning
- For USB blocking: `usbguard`, installed by `harden.sh`
- For cloud storage: `rclone` and `fuse3`, installed by `harden.sh`
- For the dashboard: node_exporter on each laptop, Prometheus and Grafana on a monitoring server

Without node_exporter's textfile folder the audit still runs and skips the metrics file.

---

## What the audit checks

Each check gives one verdict: `[OK]` passed, `[WARN]` worth reviewing, `[CRIT]` needs attention. Every WARN and CRIT also goes to an alert log, and the run ends with a summary, a **Critical Findings** list and numbered **Recommendations**.

### Health and resources

| Check | Verdicts |
|---|---|
| OS, CPU, memory, disk, installed package count | Info only |
| CPU, RAM and disk usage against a threshold | OK / WARN |
| Pending updates. Security updates are CRIT, others WARN. | OK / WARN / CRIT |
| Reboot pending after updates, and whether the kernel is involved | OK / WARN |

### Network and services

| Check | Verdicts |
|---|---|
| `ufw` installed and active | OK / WARN / CRIT |
| `ufw` default incoming policy and logging level match the config | OK / WARN / CRIT |
| SSH: `PermitRootLogin yes` is CRIT, password login enabled is WARN. Passes if no SSH server is installed. | OK / WARN / CRIT |
| Ports listening on all interfaces, minus an allowlist of ports and programs | OK / WARN |

### Hardening verification

These confirm that what provisioning applied is still in place.

| Check | Verdicts |
|---|---|
| Admin accounts match the approved list; no extra UID 0 accounts, `NOPASSWD` rules or empty passwords | OK / CRIT |
| The admin account is hidden from the login screen | OK / WARN |
| usbguard installed, running, with rules present and unknown devices blocked | OK / WARN / CRIT |
| Screen lock idle delay, lock enabled, settings locked against user changes, dconf database current | OK / CRIT |
| Password policy present in PAM and matching the configured length and character rules | OK / CRIT |
| Root filesystem sits on an encrypted volume | OK / CRIT |
| Cloud mount present, and the redirected user folders still point into it | OK / WARN / CRIT |

### Suspicious activity and integrity

| Check | Verdicts |
|---|---|
| World-writable files in the configured folders | OK / WARN |
| Processes running from temp folders or Downloads, or whose executable was deleted | OK / WARN |
| Scheduled tasks: cron entries, systemd timers and per-user timers, with anything running from a temp folder flagged | OK / CRIT |
| SHA-256 hashes of monitored files compared against a saved baseline | OK / CRIT |

The audit is **non-destructive**. Every check only reads. The one thing it deletes is its own old reports.

---

## Running the audit by hand

```bash
sudo /opt/laptop-audit/audit.sh
```

The report prints to the screen and saves to `reports/audit_<DD-MM-YYYY_HH-MM-SS>.txt`. Filenames don't sort by date, so use `ls -t` for the newest.

To accept a legitimate change to a monitored file so the integrity check stops reporting it:

```bash
sudo /opt/laptop-audit/audit.sh --rebaseline
```

This re-hashes the monitored files and overwrites the baseline. It does not run an audit. It logs who ran it. **Make the legitimate change first, then rebaseline** — and read the full critical findings list before you do, because rebaselining accepts every changed file at once, not just the one you investigated.

### Schedule

Set by `AUDIT_SCHEDULE` in `config/audit.conf`, in systemd calendar syntax. `install.sh` writes it into the timer and refuses to install an expression systemd can't parse. The timer uses `Persistent=true`, so a laptop that was off runs the audit once after the next boot rather than once per missed week.

```bash
systemctl list-timers laptop-audit.timer     # next and last run
sudo systemctl start laptop-audit.service    # run it now
```

### Two copies

The project folder and `/opt/laptop-audit` are separate installations with their own reports, alert logs and baselines. The timer runs `/opt`. Both write the same metrics file, so a manual run from the project folder overwrites the scheduled one's numbers. **Use the project folder for development only.**

---

## Configuration

Two files, both loaded with `source`, so both must be valid Bash. Both are installed root-owned so employees can't edit them.

### `config/audit.conf` — what the audit looks at

| Setting | Default |
|---|---|
| `USAGE_THRESHOLD` | `80` |
| `DISK_MOUNT` | `/` |
| `REPORT_KEEP_DAYS` | `30` |
| `AUDIT_SCHEDULE` | `Mon *-*-* 15:00:00` — when the timer runs, systemd calendar syntax |
| `CLOUD_MOUNT_EXPECTED` | `1` — set to `0` on a laptop with no Drive mount |
| `INTEGRITY_FILES` | passwd, shadow, sudoers, hosts, crontab |
| `ALLOWED_PUBLIC_PORTS` | `9100` — node_exporter has to be reachable |
| `ALLOWED_PUBLIC_PROCESSES` | `firefox` — its ports change every run, so they can't be listed by number |
| `WORLD_WRITABLE_DIRS` | `/etc /usr /var` |
| `SUSPICIOUS_PROCESS_PATHS` | temp folders and `~/Downloads` |
| `SUSPICIOUS_CRON_PATHS`, `CRON_FILES` | temp folders; system cron locations |
| `USER_UNIT_DIRS` | where per-user systemd timers live |
| `METRICS_FILE` | node_exporter's textfile folder |
| `APPROVED_ADMINS` | `admin` |

### `config/harden.conf` — what gets enforced

Read by `harden.sh` when applying settings **and** by `audit.sh` when verifying them, so the two can't drift apart.

| Setting | Default |
|---|---|
| `FIREWALL_DEFAULT_INCOMING`, `FIREWALL_LOGGING` | `deny`, `low` |
| `FIREWALL_ALLOW_RULES` | **Placeholder.** Must be set to the monitoring server's address. |
| `USB_ALLOWED_CLASSES` | hubs, keyboards/mice, webcams, audio, Bluetooth. Mass storage is absent, which is what blocks USB sticks. |
| `SCREEN_LOCK_IDLE_SECONDS` | `300` |
| `PASSWORD_MIN_LENGTH` + four character-class flags | `12`, all required |
| `ADMIN_ACCOUNT` | `admin` — created, kept in sudo, and hidden from the login screen |
| `CLOUD_PACKAGES` | `rclone fuse3` |

### Things to know

- A missing config file stops the run with an error rather than falling back to defaults, so a deleted config is never silent.
- `install.sh` overwrites the installed config from the repository every time. Edit the repository copy and redeploy; direct edits on a laptop are lost.
- `INTEGRITY_FILES` only takes effect when the baseline is created. Run `--rebaseline` after changing it.
- Patterns containing `*` are single-quoted so Bash doesn't expand them at load time.
- Don't empty an array — remove only the entry you want gone.
- Grafana's alert thresholds are separate. Changing `USAGE_THRESHOLD` doesn't change them.

---

## What the tool writes

| File | Content | Cleanup |
|---|---|---|
| `reports/audit_<date>.txt` | Full output of one run | Deleted after `REPORT_KEEP_DAYS`, at the start of each run |
| `logs/alerts.log` | One line per WARN, CRIT and rebaseline | logrotate: weekly, 8 compressed copies |
| `logs/errors.log` | Errors from scheduled runs | Same rule |
| `baseline/integrity.sha256` | Reference hashes. Created on first run. | Never deleted |
| `laptop_audit.prom` | Metrics for Prometheus | Rewritten each run |

The metrics file holds the three counts, the time of the last run, and one `laptop_audit_finding` line per warning and critical finding, each carrying the level, the hostname and the message. That is how IT reads a laptop's findings from the dashboard without touching the machine. It's written to a temporary file and renamed, so node_exporter never reads a half-written file.

`harden.sh` also writes `/etc/laptop-audit/approved-admins`, the record of which accounts were deliberately left with sudo. The audit reads it.

---

## Monitoring

node_exporter runs on each laptop and serves both the live machine metrics and the audit's metrics file. Prometheus on the monitoring server scrapes each laptop over port 9100. Grafana draws the dashboards.

```
audit.sh → laptop_audit.prom → node_exporter → Prometheus → Grafana
```

Both dashboards are in `dashboards/` as JSON and can be imported into a fresh Grafana. A reference copy of the Prometheus scrape config is in `monitoring-prometheus.yml.example` — it includes the relabel rule that names each laptop from its target hostname, so no name has to be maintained by hand.

| Dashboard | Shows |
|---|---|
| **Fleet Overview** | One row per laptop with up/down, CPU, RAM, disk, CRIT and WARN counts, time since last audit and uptime. Plus active alerts and the text of every critical finding across the fleet. |
| **Laptop Overview** | One laptop: usage trend, gauges, alert status. Reached by clicking a laptop in Fleet Overview. |

Alert rules cover high CPU, RAM and disk, an audit reporting a CRIT, and an audit going stale. Alerts are currently visible only inside Grafana — delivery to email or chat is not set up.

Monitoring is **pull-based**, so Prometheus must be able to reach each laptop. That works on the office network and not for a laptop at home. Resolving that is an open decision.

---

## Project layout

```
laptop-security-audit/
├── harden.sh                   applies hardening (dry run unless --apply)
├── install.sh                  installs the audit to /opt and schedules it
├── audit.sh                    the audit itself, run as root
├── setup-cloud.sh              Google Drive mount, run as the employee
├── config/
│   ├── audit.conf              what the audit looks at
│   └── harden.conf             what gets enforced
├── lib/
│   └── common.sh               verdicts, counters, alert log, summary, metrics
├── modules/
│   ├── system_info.sh          resources, firewall, SSH, updates, open ports
│   ├── suspicious_activity.sh  permissions, processes, scheduled tasks
│   ├── integrity.sh            hash baseline and comparison
│   └── hardening.sh            verification of what provisioning applied
├── dashboards/                 Grafana dashboard JSON
├── monitoring-prometheus.yml.example
├── baseline/  logs/  reports/  generated at runtime, git-ignored
└── .gitignore
```

---

## Known limitations

- The process check looks at **where** a program runs from, not what it does. It won't catch malware in `/usr/bin`, scripts run through an interpreter, or short-lived processes.
- The integrity baseline trusts the machine's state on the first run and covers only the configured files.
- `--rebaseline` accepts every changed file at once, not just the one you investigated.
- Anyone with root can edit the tool, the config, the baseline and the logs. The alert log entry is the only trace.
- `apt-check` only reads what `apt update` has already downloaded, so update counts can lag.
- Audit data on the dashboard is only as fresh as the last run — weekly by default.
- A laptop that is off shows as down with no metrics, and its findings disappear from the dashboard until it returns.
- Only `ufw` is checked for the firewall. No SUID/SGID check.
- Ubuntu and Debian only. This is not a replacement for antivirus or EDR.

---

## Not built yet

- Per-check compliance metrics, so the dashboard can show which controls are on across the fleet
- Alert delivery to email or chat
- TLS and authentication in front of Grafana
- Shared Drive support and offline handling in `setup-cloud.sh`
- Software allowlisting, and optional scanners (rkhunter, ClamAV)
