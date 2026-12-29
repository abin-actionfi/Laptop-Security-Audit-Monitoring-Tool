# Laptop Security Audit & Monitoring Tool

Four scripts that lock down a company Ubuntu laptop when it is handed out, then check every week that it is still locked down — and report the result to one dashboard IT can watch from their desk.

Built for a fleet of around ten laptops, with no agent to license and nothing left running on the laptop beyond the audit itself.

> **Authorised use only.** The audit lists running processes and scans `/home`. Run it only on systems you own or have written permission to audit.

---

## The four scripts

| Script | When | Run as | What it does |
|---|---|---|---|
| `harden.sh` | Once, at handout | root | Applies the security settings |
| `install.sh` | Once, at handout | root | Installs the audit and schedules it weekly |
| `setup-cloud.sh` | Once, at handout | the employee | Connects Google Drive so their work syncs off the laptop |
| `audit.sh` | Every week, automatically | root | Checks everything and reports to the dashboard |

The first three run once and are then deleted from the laptop. `audit.sh` stays, and `setup-cloud.sh` leaves the sync and the Shared Drives app in the employee's account.

---

## `harden.sh` — makes the laptop safe

Run once, before the laptop is handed over. **It changes nothing unless you pass `--apply`** — by default it prints what it would do, so you can read it first. When it needs to set the `admin` password, it asks for it at a hidden prompt, so the password never appears on screen or in shell history.

It sets 9 things:

- **Firewall** — blocks all incoming connections except from the monitoring server
- **USB** — blocks USB devices except keyboards, mice, webcams, headsets and Bluetooth
- **Screen lock** — locks after 5 minutes idle, and the employee cannot turn it off
- **Passwords** — minimum 8 characters with mixed character types
- **Failed-login lockout** — locks an account for a while after too many wrong passwords
- **Security updates** — installs them automatically every day
- **Firmware updates** — checks for them regularly; installing stays manual
- **Admin accounts** — creates a hidden `admin` account for IT and removes administrator rights from everyone else
- **Cloud tools** — installs rclone, which `setup-cloud.sh` needs

Every setting comes from `config/harden.conf`, so changing policy across the fleet means editing one file.

## `install.sh` — puts the audit on the laptop

Installs node exporter, which the dashboard collects from, copies the audit to `/opt/laptop-audit`, owned by root so the employee cannot alter or disable it, and creates a weekly timer. Default is Mondays at 15:00, set by one line in `config/audit.conf`.

## `setup-cloud.sh` — connects Google Drive

Run by the employee, because only they can sign in to their own Google account. Keeps chosen folders, such as Documents and Pictures, in two-way sync with the employee's own folder in the company's `Employees` shared drive, every 15 minutes. Their work stays on the laptop for offline use and is also held in Drive, owned by the company, so a lost laptop does not mean lost work.

Files deleted on either side are deleted on the other, and stay in Drive's trash for 30 days.

It also installs the **Shared Drives** app. When someone shares a shared drive or a folder with an employee in Google Drive, the employee pastes the link into the app and it opens under `Shared` in Files, read-only unless edits are allowed. Access is controlled in Drive: removing someone's access there stops it working on their laptop at once.

## `audit.sh` — checks it stayed safe

Runs itself every week with nobody present. It only reads; it changes nothing. Each finding gets one of three verdicts:

- **OK** — correct
- **WARN** — worth a look
- **CRIT** — needs attention

It writes a full report to the laptop, and sends the counts and the text of every finding to the dashboard.

### What it checks

**That the hardening is still in place** — firewall policy, USB blocking, screen lock, password rules, admin accounts, and the hidden admin account.

**That the laptop itself is sound** — disk encryption, pending security updates, a reboot waiting after a kernel update, open network ports, and system resources.

**That nothing suspicious has appeared** — programs running from temporary folders, scheduled jobs pointing at temporary folders, world-writable files, and changes to `/etc/hosts`, compared against a recorded baseline.

---

## What IT sees

Each laptop reports to a Grafana dashboard. Nobody has to touch a laptop to find out how it is doing.

| Dashboard | Shows |
|---|---|
| **Fleet Overview** | One row per laptop — online or not, CPU, memory, disk, how many findings, when it was last audited, and the text of every finding across the fleet |
| **Laptop Overview** | One laptop in detail, reached by clicking it in Fleet Overview |

Alert rules cover high resource use, a laptop reporting a critical finding, and an audit that has stopped running. Alerts are currently visible inside Grafana only; delivery to email or chat is not yet configured.

Monitoring works by the server asking each laptop for its numbers, so a laptop has to be reachable on the network. A laptop at home or on the road goes quiet until it returns.

---

## Requirements

- Ubuntu 24.04
- A monitoring server running Prometheus and Grafana
- Everything else is installed by `harden.sh` and `install.sh`

---

## Configuration

Three files, all commented.

- **`config/harden.conf`** — what gets enforced: firewall rules, allowed USB device types, screen lock delay, password rules, lockout limits, the admin account name
- **`config/audit.conf`** — what the audit looks at: the schedule, which files to watch for changes, which open ports are expected
- **`config/cloud.conf`** — which folders sync to Drive, and how often

`install.sh` copies the first two to the laptop root-owned, so employees cannot edit them, and does so from the repository every time it runs, so edit them here and redeploy. Editing them on a laptop directly does not survive.

One value must be set before the first laptop: `FIREWALL_ALLOW_RULES` in `config/harden.conf` ships with a placeholder address and has to be pointed at the real monitoring server.

---

## Layout

```
harden.sh          applies the security settings
install.sh         installs and schedules the audit
audit.sh           the weekly check
setup-cloud.sh     Google Drive setup
cloud-mount        mounts a shared drive on request (installed by setup-cloud.sh)
shared-drives      the Shared Drives app, a front end for cloud-mount
config/            the settings files
lib/  modules/     the audit's internals
dashboards/        Grafana dashboards, importable as JSON
```

---

## Limits worth knowing

- It checks **where** a program runs from, not what it does. It is not antivirus.
- Anyone with root on a laptop can alter the tool, its settings and its records.
- The integrity check trusts whatever state the laptop is in on its first run.
- Findings are only as fresh as the last audit — weekly by default.
- A laptop that is switched off disappears from the dashboard until it returns.
- Ubuntu and Debian only.
- Cloud sync only runs while the employee is logged in.

---

## Next

Step-by-step procedures — handing out a laptop, investigating a finding, changing a setting across the fleet, offboarding — are in **`RUNBOOK.md`**.
