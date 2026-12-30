# Runbook

Operational procedures for the laptop fleet. Each section is a complete task. Follow the steps in order.

For what the tool is and how it works, see `README.md`.

---

## Contents

**Provisioning**

1. [Before you start](#1-before-you-start)
2. [Install Ubuntu](#2-install-ubuntu)
3. [Harden the laptop](#3-harden-the-laptop)
4. [Install the audit](#4-install-the-audit)
5. [Set up cloud storage](#5-set-up-cloud-storage)
6. [Add the laptop to monitoring](#6-add-the-laptop-to-monitoring)
7. [Hand over](#7-hand-over)

**Routine tasks**

8. [Investigate a critical finding](#8-investigate-a-critical-finding)
9. [Accept a legitimate file change](#9-accept-a-legitimate-file-change)
10. [Update the audit on a laptop](#10-update-the-audit-on-a-laptop)
11. [Change a hardening setting across the fleet](#11-change-a-hardening-setting-across-the-fleet)
12. [Allow a USB device](#12-allow-a-usb-device)
13. [Timers: check what is scheduled, change the audit schedule](#13-timers-check-what-is-scheduled-change-the-audit-schedule)
14. [Move the monitoring server](#14-move-the-monitoring-server)
15. [Offboard a laptop](#15-offboard-a-laptop)
16. [Give someone a shared drive](#16-give-someone-a-shared-drive)

**When something breaks**

17. [Troubleshooting](#17-troubleshooting)

---

# Provisioning

## 1. Before you start

Have these ready. You cannot finish provisioning without all of them.

| Item | Where it comes from |
|---|---|
| Name for this laptop | The employee's name, lowercase, letters, numbers and hyphens only |
| Disk encryption passphrase | You choose it. Record it in the IT password manager before you type it. |
| `admin` password | You choose it. Must be at least 8 characters with an uppercase letter, a lowercase letter, a number and a symbol. Record it in the password manager. |
| Monitoring server address | Whatever Prometheus runs on |
| Google OAuth client ID and secret | The company Google Cloud project |
| Folder ID of the employee's folder | Their folder in the `Employees` shared drive: the part of its link after `folders/` |
| Employee's name and account name | Provided when the laptop is assigned |

Check that `config/harden.conf` in the repository has the real monitoring server address, not the `192.0.2.10` placeholder:

```bash
grep FIREWALL_ALLOW_RULES config/harden.conf
```

If it still says `192.0.2.10`, fix it and push before provisioning anything. A laptop hardened with the placeholder will refuse the monitoring server's connections.

---

## 2. Install Ubuntu

**Use the Ubuntu Desktop image, not Server.** `harden.sh` configures the screen lock through GNOME's dconf database, which Server does not have, and the audit's screen lock check will fail on a Server install.

1. Boot the installer and choose a normal installation.
2. **Tick "Encrypt the new Ubuntu installation for security".** This is the only chance. Disk encryption cannot be added afterwards without wiping the machine.
3. Enter the disk encryption passphrase you recorded in step 1.
4. When asked for the computer's name, enter the laptop's name from step 1 — for example `priya`. Use the same name on the dashboard in section 6.
5. Create the employee's account with their name. Do **not** tick any option that grants administrator rights.
6. Finish the install and let it reboot.
7. Log in as the employee and install updates:

```bash
sudo apt update && sudo apt upgrade -y
```

The employee account still has sudo at this point. `harden.sh` removes it in the next section.

### Verify

```bash
hostnamectl | grep 'Static hostname'
lsblk -o NAME,TYPE,MOUNTPOINT | grep crypt
```

The hostname must be the name from step 1. The `lsblk` output must show a `crypt` line. If it doesn't, the disk is not encrypted — reinstall.

---

## 3. Harden the laptop

### 3.1 Clone the repository

```bash
sudo mkdir -p /opt/provisioning
cd /opt/provisioning
sudo git clone https://github.com/abin-actionfi/Laptop-Security-Audit-Monitoring-Tool.git
cd Laptop-Security-Audit-Monitoring-Tool
```

Clone into `/opt/provisioning`, not `/root` and not the employee's home directory. `/root` is readable only by root, and step 5 runs as the employee. The whole folder is deleted in step 7.

### 3.2 Dry run first

```bash
sudo ./harden.sh
```

This changes nothing. Read every line. Each one starts with `WOULD`. Confirm:

- The firewall rule names your monitoring server, not `192.0.2.10`
- The USB class list is what you expect
- The accounts line names only `admin`

If anything is wrong, fix `config/harden.conf` and run the dry run again.

### 3.3 Apply

```bash
sudo ./harden.sh --apply
```

It asks for the `admin` password twice, at a hidden prompt, so it never appears on screen or in shell history. The password is checked against the policy before anything is applied. If the two entries don't match, or it's rejected, nothing has changed — run it again.

On a laptop where `admin` already has a password, it doesn't ask.

**This removes sudo from every account except `admin`.** If this laptop genuinely needs a second administrator, add `--keep-sudo <username>` once per account, before running:

```bash
sudo ./harden.sh --apply --keep-sudo developer
```

Removing sudo takes effect at each account's next login. A session that was already open keeps sudo until it logs out.

To give someone sudo later, re-run `harden.sh --apply` with `--keep-sudo` for them and for everyone else who keeps it (section 11.2). Do not add them with `usermod`: the audit reports them as an unapproved admin, and the next `harden.sh --apply` removes them again.

### 3.4 Verify

```bash
sudo ufw status verbose
sudo systemctl is-active usbguard
getent group sudo
cat /etc/apt/apt.conf.d/20auto-upgrades
systemctl is-enabled fwupd-refresh.timer
```

Expect: default incoming `deny` with one allow rule for port 9100; usbguard `active`; the sudo group containing only `admin` plus anyone you passed with `--keep-sudo`; both lines in `20auto-upgrades` ending in `"1"`; the firmware timer `enabled`.

`admin` is hidden from the login screen, so the employee only sees their own profile. To log in as `admin` at the desktop, use **Not listed?** on the greeter.

---

## 4. Install the audit

```bash
sudo ./install.sh
```

The schedule comes from `AUDIT_SCHEDULE` in `config/audit.conf` and applies to the whole fleet. To change it, see section 13.

### Verify

```bash
systemctl list-timers laptop-audit.timer
sudo /opt/laptop-audit/audit.sh | grep -A4 'AUDIT SUMMARY'
```

The timer must show a next run. The audit must complete and print a summary.

A freshly provisioned laptop should report **zero critical findings**. If it reports any, resolve them now — see section 8. The most common one on a first run is pending security updates.

---

## 5. Set up cloud storage

This step runs as the **employee**, not root, because only they can sign in to their own Google account.

### 5.1 Switch to the employee

Log out of `admin` and log in as the employee, at the desktop. This will open a browser, so it has to be a graphical session.

### 5.2 Run the script

```bash
cd /opt/provisioning/Laptop-Security-Audit-Monitoring-Tool
./setup-cloud.sh
```

It asks for the client ID, the client secret (hidden as it is typed) and the folder ID, so none of them are saved in shell history. A browser window then opens. The employee signs in with their work Google account and approves access.

The folders that sync, and how often, come from `config/cloud.conf`.

### 5.3 Verify

```bash
systemctl --user list-timers cloud-sync.timer
journalctl --user -u cloud-sync.service -n 20
```

Expect a next run within 15 minutes, and no `ERROR` lines in the log.

Save a test file into Documents, wait for the next run, and confirm it appears in the employee's folder in Google Drive in a browser.

---

## 6. Add the laptop to monitoring

### 6.1 Check node_exporter on the laptop

`install.sh` installed it in section 4. On the laptop, as `admin`:

```bash
ss -tulnp | grep 9100
hostname -I
```

It must be listening. Leave it on all interfaces — the firewall is what restricts access. Note the first address `hostname -I` prints.

The address changes when the laptop gets a new one from the office network. Ask IT to reserve this address for the laptop on the router (a DHCP reservation), or the laptop will show as DOWN when it changes.

### 6.2 Add the target

On the **monitoring server**, edit `/etc/prometheus/prometheus.yml` and add an entry to the node job: the laptop's address, and the name shown on the dashboard.

```yaml
      - targets: ['192.168.86.195:9100']
        labels:
          laptop: 'priya'
```

### 6.3 Reload and verify

```bash
promtool check config /etc/prometheus/prometheus.yml
sudo systemctl reload prometheus
sleep 20
curl -s localhost:9090/api/v1/query --data-urlencode 'query=up{job="node"}' \
  | tr ',' '\n' | grep -E '"laptop"|"value"'
```

The new laptop must appear with `"value":[...,"1"]`. A `0` means Prometheus cannot reach it — check the address and the laptop's firewall rule.

The laptop appears on the Fleet Overview dashboard within a minute.

---

## 7. Hand over

### 7.1 Delete the clone

```bash
sudo rm -rf /opt/provisioning
```

This is deliberate. `harden.sh` must not stay on a laptop in the field. The audit lives in `/opt/laptop-audit` and does not need it.

### 7.2 Final check

Run all of these. Each one catches a step that can silently not have happened.

```bash
lsblk -o NAME,TYPE | grep -q crypt && echo "encrypted OK"
systemctl list-timers laptop-audit.timer | grep -q laptop-audit && echo "timer OK"
test -x /opt/laptop-audit/audit.sh && echo "audit installed OK"
systemctl is-active --quiet usbguard && echo "usbguard OK"
sudo ufw status | grep -q 'Status: active' && echo "firewall OK"
getent group sudo
sudo /opt/laptop-audit/audit.sh | grep -A6 'AUDIT SUMMARY'
```

Six `OK` lines, a sudo group containing only `admin` plus any `--keep-sudo` accounts, and an audit that completes.

The timer and `/opt` checks matter most. A laptop where `install.sh` was skipped still looks fine from the dashboard for days — it reports CPU and memory through node_exporter, and its audit figures simply never change. Nobody notices until someone asks why one laptop's findings are a week old.

Then on the **monitoring server**, confirm the laptop is actually being scraped:

```bash
curl -s --data-urlencode 'query=up{job="node"}' localhost:9090/api/v1/query \
  | python3 -c 'import sys,json;[print(r["metric"]["instance"],"=",r["value"][1]) for r in json.load(sys.stdin)["data"]["result"]]'
```

The new laptop must print `= 1`. Anything else, go to section 17.

Record the laptop in the asset register: laptop name, asset sticker, employee, date provisioned, whether anyone besides `admin` holds sudo.

### 7.3 Tell the employee

- Their Documents, Pictures, Desktop, Downloads, Videos and Music folders sync with their folder in Google Drive every 15 minutes while they are logged in. The list is `SYNC_FOLDERS` in `config/cloud.conf`. Deleting a file on the laptop deletes it in Drive too; it stays in Drive's trash for 30 days.
- Each of those folders has a hidden `.donotdelete` file. It keeps the folder from ever being empty, which would stop it syncing. If it is deleted, the next sync puts it back.
- When someone shares a shared drive or folder with them, they open **Shared Drives** from the app menu, click **Add** and paste the link. It appears under `Shared` in Files.
- In `Shared`, delete with **Shift+Delete**. A normal delete moves the file into a hidden trash folder inside the shared drive, where others can still see it.
- USB devices other than keyboards, mice, webcams and headsets will not work. Contact IT if they need one.
- The screen locks after five minutes.
- They cannot install software that needs administrator rights. Contact IT.

---

# Routine tasks

## 8. Investigate a critical finding

### 8.1 Identify it

From the Fleet Overview dashboard, read the finding text next to the laptop's name. Or on the laptop:

```bash
sudo grep '^\[CRIT\]' /opt/laptop-audit/reports/$(sudo ls -t /opt/laptop-audit/reports | head -1)
```

### 8.2 Act on it

| Finding | Action |
|---|---|
| `security updates are pending` | `sudo apt update && sudo apt upgrade`, then reboot |
| `File changed since baseline: /etc/hosts` | Section 9 |
| `Root filesystem is not encrypted` | The laptop was built wrong. It must be rebuilt — encryption cannot be added. |
| `Unapproved admin` | `sudo gpasswd -d <user> sudo`, then confirm who granted it |
| `usbguard is not running` | `sudo systemctl enable --now usbguard` |
| `Firewall default incoming policy is allow` | Re-run hardening, section 11 |
| `Screen lock ... not locked` | Re-run hardening, section 11 |
| `PAM does not use pwquality` | `sudo apt install libpam-pwquality`, then re-run the audit |

### 8.3 Confirm it cleared

```bash
sudo /opt/laptop-audit/audit.sh | grep -A6 'AUDIT SUMMARY'
```

---

## 9. Accept a legitimate file change

Use this when the integrity check reports a change to `/etc/hosts` that you have confirmed was intended — most often renaming the laptop, which updates its own line in that file.

### 9.1 Find out what changed

```bash
sudo stat -c '%y %n' /etc/hosts
cat /etc/hosts
```

Every line should be one you recognise: the `localhost` lines and the laptop's own name. A line sending a well-known website to another address is not a legitimate change.

### 9.2 Rebaseline

```bash
sudo /opt/laptop-audit/audit.sh --rebaseline
sudo /opt/laptop-audit/audit.sh | grep -A6 'AUDIT SUMMARY'
```

The rebaseline is recorded in `/opt/laptop-audit/logs/alerts.log` with the name of the user who ran it.

If you cannot explain a change, do not rebaseline. Treat it as a possible compromise.

---

## 10. Update the audit on a laptop

```bash
sudo mkdir -p /opt/provisioning
cd /opt/provisioning
sudo git clone https://github.com/abin-actionfi/Laptop-Security-Audit-Monitoring-Tool.git
cd Laptop-Security-Audit-Monitoring-Tool
sudo ./install.sh
sudo rm -rf /opt/provisioning
sudo /opt/laptop-audit/audit.sh | grep -A4 'AUDIT SUMMARY'
```

`install.sh` replaces the code and config. It does not touch `baseline/`, `logs/` or `reports/`.

If you changed the schedule, also:

```bash
sudo systemctl restart laptop-audit.timer
```

---

## 11. Change a hardening setting across the fleet

Hardening settings live in `config/harden.conf` in the repository. Changing one on a single laptop does nothing lasting — the next `install.sh` overwrites it.

### 11.1 Change it centrally

Edit `config/harden.conf`, commit and push.

### 11.2 Apply it to each laptop

On each laptop:

```bash
sudo mkdir -p /opt/provisioning
cd /opt/provisioning
sudo git clone https://github.com/abin-actionfi/Laptop-Security-Audit-Monitoring-Tool.git
cd Laptop-Security-Audit-Monitoring-Tool
sudo ./harden.sh
```

Read the dry run. Then, listing every account that legitimately holds sudo on that laptop:

```bash
sudo ./harden.sh --apply --keep-sudo developer
sudo ./install.sh
sudo rm -rf /opt/provisioning
```

**If you omit a `--keep-sudo` for an account that currently has it, that account loses sudo.** The script logs a critical line when this happens to an account it previously approved. Check `/etc/laptop-audit/approved-admins` first:

```bash
cat /etc/laptop-audit/approved-admins
```

### 11.3 Firewall rules are replaced, not accumulated

`harden.sh` labels every rule it adds with a `harden.sh` comment, and deletes all rules carrying that label before adding the configured set. Change `FIREWALL_ALLOW_RULES`, re-run, and the laptop ends up with exactly the rules in the config — the old address is removed for you.

Rules added by hand carry no label and are never touched.

One transition case: a laptop hardened before this behaviour existed has an unlabelled rule. The first run usually replaces it in place, because ufw treats an identical rule as the same rule. If you see two rules for the same port afterwards, delete the unlabelled one by hand, once:

```bash
sudo ufw status numbered
sudo ufw delete <number of the unlabelled rule>
```

---

## 12. Allow a USB device

Only do this when there is a business reason, and record it.

### 12.1 Find the device

The employee has no sudo, so log in as `admin`, or run `su - admin` in a terminal first. Plug the device in, then:

```bash
sudo usbguard list-devices --blocked
```

Each line starts with a number, the rule ID used in 12.2. Note the device's `id` field as well, for example `0781:5567`. No output means nothing plugged in is blocked.

### 12.2 Allow it permanently

```bash
sudo usbguard allow-device <rule-id> -p
sudo usbguard list-devices | grep <id>
```

`-p` makes it permanent across reboots. Without it, the device is blocked again at the next boot.

### 12.3 Be aware

This edits `/etc/usbguard/rules.conf` directly. The next `harden.sh --apply` overwrites that file and the exception is lost. For an exception that must survive, add the device class to `USB_ALLOWED_CLASSES` in `config/harden.conf` instead — but understand that allowing a class allows every device of that class, not just this one.

---

## 13. Timers: check what is scheduled, change the audit schedule

### 13.1 See what is scheduled now

Every scheduled job on a laptop, soonest first:

```bash
systemctl list-timers --all
```

`NEXT` is when it fires next, `LAST` when it last fired. A blank `LAST` means it has never run since the timer was enabled — on a freshly provisioned laptop that is expected, on an older one it means something is wrong.

Just the audit:

```bash
systemctl list-timers laptop-audit.timer
systemctl status laptop-audit.timer
```

What is actually installed, including any drop-in overrides:

```bash
systemctl cat laptop-audit.timer
systemctl cat laptop-audit.service
```

The audit itself also reports this. Its `SCHEDULED TASKS` section counts cron entries, system timers and per-user timers, and raises a CRIT for any that run from a temp folder.

### 13.2 Change the schedule

One setting, one file. Edit `AUDIT_SCHEDULE` in `config/audit.conf`:

```bash
AUDIT_SCHEDULE="Mon *-*-* 15:00:00"
```

It takes systemd calendar syntax, so day, time and frequency all live in that one string:

| Schedule | `AUDIT_SCHEDULE` |
|---|---|
| Mondays at 15:00 | `Mon *-*-* 15:00:00` |
| Every weekday at 09:00 | `Mon..Fri *-*-* 09:00:00` |
| Every day at 02:00 | `*-*-* 02:00:00` |
| Twice a week | `Mon,Thu *-*-* 15:00:00` |

Check an expression before committing it:

```bash
systemd-analyze calendar 'Mon..Fri *-*-* 09:00:00'
```

That prints the next elapse, or an error if the syntax is wrong. `install.sh` runs the same check and refuses to install an expression systemd can't parse, so a typo can never produce a timer that silently never fires.

Push the change, then redeploy to each laptop as in section 10:

```bash
sudo ./install.sh
```

`install.sh` takes no arguments and rewrites the timer from the config every time, so every laptop ends up on the same schedule.

### 13.3 Changing a timer on one laptop only

`install.sh` writes `/etc/systemd/system/laptop-audit.timer` and overwrites it on every redeploy, so edits made there are lost at the next `install.sh` run. For a fleet-wide change use 13.2.

If you do edit a unit file on a laptop, systemd will not notice until told:

```bash
sudo systemctl daemon-reload
sudo systemctl restart laptop-audit.timer
systemctl list-timers laptop-audit.timer
```

Skipping `daemon-reload` is the usual reason a schedule change appears to do nothing.

To change a timer without your edit being overwritten, use a drop-in instead of editing the unit:

```bash
sudo mkdir -p /etc/systemd/system/laptop-audit.timer.d
sudo tee /etc/systemd/system/laptop-audit.timer.d/10-schedule.conf <<'EOF'
[Timer]
OnCalendar=
OnCalendar=Mon..Fri *-*-* 09:00:00
EOF
sudo systemctl daemon-reload
sudo systemctl restart laptop-audit.timer
```

The empty `OnCalendar=` is required. Without it the drop-in adds a second schedule rather than replacing the first, and the audit runs twice.

### 13.4 Keep the stale alert in step

If you shorten the interval, also review the "Audit is stale" alert rule in Grafana — its threshold must stay longer than the gap between runs or it will fire constantly.

---

## 14. Move the monitoring server

### 14.1 On the new server

Install Prometheus and Grafana. Copy `/etc/prometheus/prometheus.yml` from `monitoring-prometheus.yml.example` in the repository and add an entry for every laptop, as in section 6.2.

Import both dashboards from `dashboards/` in the repository: Grafana → Dashboards → New → Import → Upload JSON file. Point them at the new Prometheus data source.

Recreate the alert rules — they are not in the dashboard JSON.

### 14.2 Update the firewall rule on every laptop

Each laptop's firewall only allows the old server. Change `FIREWALL_ALLOW_RULES` in `config/harden.conf` to the new address, push, and follow section 11 on each laptop. The rule for the old server is removed automatically.

Until a laptop has been through this, it is unreachable from the new server and will show as DOWN. Expect the fleet to go red and come back one laptop at a time.

### 14.3 Verify

```bash
curl -s localhost:9090/api/v1/query --data-urlencode 'query=up{job="node"}' \
  | tr ',' '\n' | grep -E '"laptop"|"value"'
```

Every laptop must return `1`.

---

## 15. Offboard a laptop

### 15.1 Recover the data

The employee's synced folders are in their folder in the `Employees` shared drive. Files in a shared drive belong to the company, so nothing needs transferring. Before wiping, logged in as the employee, confirm the last sync succeeded:

```bash
journalctl --user -u cloud-sync.service -n 20
```

Then remove the employee's access to their folder in Drive, and revoke the sync app's access: Workspace admin console → Directory → Users → the employee → Security → Connected applications → the sync app → Remove access.

### 15.2 Remove it from monitoring

On the monitoring server, delete the laptop's entry (its `targets` and `labels` lines) from `/etc/prometheus/prometheus.yml`, then:

```bash
promtool check config /etc/prometheus/prometheus.yml
sudo systemctl reload prometheus
```

Leaving it in place means a permanently down laptop on the dashboard. Once it is removed, it drops off the dashboard within five minutes.

### 15.3 Wipe

Reinstall from scratch before reissuing. Do not hand a hardened laptop to a new employee with the previous one's accounts on it.

### If the laptop is lost or stolen

1. In the Workspace admin console, reset the employee's password and sign them out, then revoke the sync app: Directory → Users → the employee → Security → Connected applications → the sync app → Remove access. A password reset alone does not stop sync: Google keeps Drive app tokens valid after a password change, so anyone with a copy of the laptop's rclone config could still reach that Drive.
2. Remove the laptop from `prometheus.yml`.
3. Record the laptop name and the date.

If the disk is encrypted, the data is not readable without the passphrase. Confirm the passphrase for that laptop was unique and is still in the password manager, not reused across the fleet.

---

## 16. Give someone a shared drive

Access is given and taken away in Google Drive. The laptop only shows what the person's account can already open.

### 16.1 Share it

In Google Drive, share the shared drive, or just the folder inside it, with the person's work account. Choose **Viewer** if they only need to open files, or **Contributor** if they need to save changes back. Send them the link.

### 16.2 They add it

On their laptop, they open **Shared Drives** from the app menu, click **Add**, paste the link, and set **Allow edits** to **Yes** only if you gave Contributor or above. It appears under `Shared` in Files with its name from Drive.

Anyone with access can copy files out of it. Only share what the person may keep a copy of.

### 16.3 Take it back

Remove their access in Google Drive. The folder stops working on their laptop straight away. They can then remove it in the Shared Drives app to tidy up; the files in Drive are not affected.

From a terminal, the same actions are `cloud-mount add NAME LINK [--edit]`, `cloud-mount remove NAME` and `cloud-mount list`.

---

# 17. Troubleshooting

## The audit did not run

```bash
systemctl list-timers laptop-audit.timer
sudo systemctl status laptop-audit.service
sudo tail -20 /opt/laptop-audit/logs/errors.log
```

If the timer is missing, `install.sh` was never run or was undone. Re-run section 10.

## A laptop shows DOWN on the dashboard but is switched on

In order:

```bash
# on the laptop
systemctl is-active prometheus-node-exporter
hostname -I
sudo ufw status | grep 9100

# on the monitoring server
curl -s -m 5 -o /dev/null -w '%{http_code}\n' http://<laptop-address>:9100/metrics
```

| Result | Cause |
|---|---|
| node_exporter not active | `sudo systemctl enable --now prometheus-node-exporter` |
| `hostname -I` shows a different address from `prometheus.yml` | The laptop got a new address. Update its entry, and ask IT for a DHCP reservation so it stops changing. |
| `curl` returns `000` | The laptop's firewall is blocking the server. Check the allow rule points at the right address. |
| Everything looks fine | The laptop is off the office network. Pull-based monitoring cannot reach it. |

To see exactly what Prometheus thinks:

```bash
curl -s --data-urlencode 'query=up{job="node"}' localhost:9090/api/v1/query \
  | python3 -c 'import sys,json;[print(r["metric"]["laptop"],"=",r["value"][1]) for r in json.load(sys.stdin)["data"]["result"]]'
```

Every laptop should print `= 1`.

## The dashboard shows a laptop twice, or with blank columns

Prometheus kept the old series after a label or address change. It clears on its own. To confirm that's all it is:

```bash
curl -s localhost:9090/api/v1/query --data-urlencode 'query=up{job="node"}' \
  | tr ',' '\n' | grep -E '"instance"|"laptop"'
```

One entry per laptop means the live data is correct and the duplicates are stale history inside the dashboard's time range. Set the time range to the last 5 minutes to check.

## The audit reports findings that contradict the laptop's actual state

Two installations exist: the repository clone and `/opt/laptop-audit`. They have separate baselines and both write the same metrics file. If someone ran the audit from a clone, the dashboard is showing that run's numbers.

Only ever run `/opt/laptop-audit/audit.sh` on a provisioned laptop, and delete clones when you are done with them.

## Files are not syncing

As the employee:

```bash
systemctl --user status cloud-sync.service
journalctl --user -u cloud-sync.service -n 40
```

A folder that failed shows `did not sync` in the log, with rclone's `ERROR` lines above it.

If the error is about signing in or a token, the employee signs in again, once for each connection. The second one is used by the Shared Drives app:

```bash
rclone config reconnect employees:
rclone config reconnect shared:
```

If the error says to run `--resync`, delete that folder's sync record and run the sync once. It rebuilds the record by copying both ways and deletes nothing:

```bash
rm ~/.local/state/cloud-sync/Documents/*.lst
~/.local/bin/cloud-sync
```

Replace `Documents` with the folder named in the error.

To remove cloud sync from a laptop, run `./setup-cloud.sh --remove` as the employee. It removes the timer, the sync records and the Drive connection, and leaves every file on the laptop and in Drive as it is.

## A folder in Shared says "Transport endpoint is not connected"

Its mount stopped but the folder is still marked as mounted. As the employee:

```bash
fusermount3 -uz ~/Shared/NAME
cloud-mount list
```

Then add it again in the Shared Drives app, or remove it there if it is no longer needed.

## An account is locked after wrong passwords

The limits are `LOCKOUT_ATTEMPTS` and `LOCKOUT_SECONDS` in `config/harden.conf`.

A locked account unlocks by itself after `LOCKOUT_SECONDS`. To unlock it straight away, from an account with root:

```bash
sudo faillock --user <username>
sudo faillock --user <username> --reset
```

The first command shows the failed attempts, which is worth reading before resetting — repeated failures on `admin` mean someone has been guessing.

To switch lockout off again, both steps are needed. Removing only the profile from the login configuration is not enough, because Ubuntu puts it back on a later update while the files still exist:

```bash
sudo pam-auth-update --remove faillock faillock_notify
sudo rm /usr/share/pam-configs/faillock /usr/share/pam-configs/faillock_notify
```

---

## Nobody can log in as admin

There is no recovery path from inside the running system. Boot from a live USB, mount the encrypted disk with its passphrase, and reset the password in the mounted filesystem.

This depends entirely on the disk passphrase being in the password manager. If both are lost, the laptop must be wiped.
