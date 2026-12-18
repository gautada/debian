# Debian Base Container

Base Debian image for downstream application containers with s6 supervision,
health checks, and common operational helpers.

## Base image and build args

- Base image: `docker.io/library/debian:${DEBIAN_VERSION}`
- Default `DEBIAN_VERSION`: `13.7-slim` (pinned in `.args`)
- The `.args` file is a podman build-arg-file: pass it with
  `podman build --build-arg-file .args .` to set `DEBIAN_VERSION`.
- The image does **not** run `apt-get full-upgrade`; the Debian release is
  the one shipped by the base tag. To bump, update `DEBIAN_VERSION` in
  `.args` and in the two `ARG DEBIAN_VERSION` defaults in the Containerfile.
- The pinned release (e.g. `13.7`) is written to `/etc/container/osversion`
  at build time and used by `osversion-check` (offline, no network call).
- Optional build args:
  - `GIT_COMMIT` (written to `/etc/container/signature`)
  - `USER` (default `debian`)
  - `UID` (default `1000`)
  - `GID` (default `1000`)

Example build:

```bash
podman build --build-arg-file .args \
  --build-arg GIT_COMMIT="$(git rev-parse --short HEAD)" \
  -t debian .
```

## What this image configures

- Installs: `ca-certificates`, `cron`, `curl`, `procps`, `s6`, `sudo`,
  `tzdata`, `vim.tiny`, `zsh`
- Sets timezone to `America/New_York`
- Sets locale:
  - `LANG=C.UTF-8`
  - `LC_ALL=C.UTF-8`
- Creates mount paths:
  - `/mnt/volumes/configuration`
  - `/mnt/volumes/data`
  - `/mnt/volumes/backup`
  - `/mnt/volumes/secrets`
- Adds a `privileged` group (gid `99`) and includes the main container user
- Uses `/bin/zsh` as the default shell for the container user
- Entrypoint: `/usr/bin/s6-svscan /etc/services.d`
- Runs as `USER debian` (uid 1000); crond escalates via sudo
- Exposes `8080/tcp`

## s6 process supervision

### Architecture

This image uses [s6](https://skarnet.org/software/s6/) as the container init
system. s6-svscan runs as PID 1 and supervises all services defined under
`/etc/services.d`.

Process tree at runtime:

```text
PID 1: s6-svscan /etc/services.d    [debian, uid 1000]
  |
  +-- s6-supervise crond             [debian]
  |     |
  |     +-- sudo cron -f             [root, via NOPASSWD sudoers]
  |
  +-- s6-supervise <app-service>     [debian]
        |
        +-- application              [debian]
```

s6-svscan runs as the `debian` user (uid 1000). Services that require root
(such as crond) escalate via `sudo` using the NOPASSWD rules in
`/etc/sudoers.d/debian`. Application services run directly as the `debian`
user without privilege escalation.

### Service directory convention

Each service lives in its own directory under `/etc/services.d/`:

```text
/etc/services.d/
  <service-name>/
    run              # required: executable that execs into the service
    finish           # optional: runs after the service exits
    down             # optional: if present, service is not started automatically
```

The `run` script must:

1. Be executable (`chmod +x`).
2. Use `exec` to replace the shell with the service process.
3. Run the service in the foreground (no daemonizing).

### Supervision state

s6 creates runtime state directories automatically:

- `/etc/services.d/<service>/supervise/` — per-service control and status
- `/etc/services.d/.s6-svscan/` — scanner-level control directory

These directories are created at runtime and should not be committed to the
repository or copied into images.

### Adding services in downstream images

To add a service in a downstream Containerfile:

```dockerfile
COPY etc/services.d/myapp/run /etc/services.d/myapp/run
RUN chmod +x /etc/services.d/myapp/run
```

Example `run` script for a service that runs as the `debian` user:

```sh
#!/bin/sh
exec /usr/bin/myapp --foreground
```

Example `run` script for a service that requires root:

```sh
#!/bin/sh
exec sudo /usr/sbin/my-root-daemon -f
```

Since s6-svscan runs as the `debian` user, application services run as
`debian` by default. Only services that genuinely require root (like crond)
need `sudo`.

### Runtime service management

Check service status:

```bash
s6-svstat /etc/services.d/crond
```

Restart a service (stop then start):

```bash
s6-svc -r /etc/services.d/crond
```

Stop a service:

```bash
s6-svc -d /etc/services.d/crond
```

Start a stopped service:

```bash
s6-svc -u /etc/services.d/crond
```

Send a signal to a service (e.g., SIGHUP):

```bash
s6-svc -h /etc/services.d/crond
```

These commands work from inside the container via `podman exec` or
`kubectl exec`. The container continues running when individual services are
stopped or restarted.

### Crash recovery

s6-supervise automatically restarts a service if it exits unexpectedly. This
provides automatic crash recovery without container restart.

To prevent automatic restart (e.g., for one-shot tasks), create a `down` file
in the service directory:

```bash
touch /etc/services.d/myapp/down
```

Remove it and bring the service up:

```bash
rm /etc/services.d/myapp/down
s6-svc -u /etc/services.d/myapp
```

### Signal handling and shutdown

When the container receives SIGTERM (e.g., from `podman stop` or Kubernetes
pod termination):

1. s6-svscan receives SIGTERM.
2. s6-svscan sends SIGTERM to each s6-supervise process.
3. Each s6-supervise sends SIGTERM to its supervised service.
4. Services that handle SIGTERM exit cleanly.
5. After services exit (or the grace period expires), s6-svscan exits.

Test shutdown behavior:

```bash
podman stop --time 30 <container>
```

If a service ignores SIGTERM, it will be killed by SIGKILL after the grace
period. Services that need cleanup should handle SIGTERM or provide a `finish`
script.

The `.s6-svscan/finish` script (if present) runs after all services have been
brought down. Use it for final cleanup.

### Kubernetes integration

Since s6-svscan runs as the `debian` user (uid 1000), the image is compatible
with non-root pod security contexts. The crond service escalates via sudo
only when needed.

Recommended pod `securityContext`:

```yaml
spec:
  containers:
    - name: myapp
      securityContext:
        runAsUser: 1000
        runAsGroup: 1000
```

Note: `allowPrivilegeEscalation: true` (the default) is required so that
`sudo cron -f` can escalate to root for the cron daemon. Setting
`allowPrivilegeEscalation: false` will prevent crond and any sudo commands
from working.

For volume mounts, ensure the volume permissions are compatible with UID 1000
or use `fsGroup: 1000` in the pod security context.

## Runtime helpers

- `/usr/bin/container-version`
  Prints the pinned Debian release from `/etc/container/osversion`.
- `/usr/bin/container-backup`
  No-op backup stub; runs every 5 minutes via the debian user's crontab.
  Downstream containers override this with app-specific backup logic.
- `/usr/bin/container-signature`
  Prints the local build signature from `/etc/container/signature`.
- `/usr/bin/container-basesignature`
  Fetches the latest short commit from `gautada/debian` on GitHub (`main`).
- `/usr/bin/container-signaturecheck`
  Compares local and base signatures.
- `/usr/bin/container-health` and symlinks:
  - `container-liveness`
  - `container-readiness`
  - `container-startup`
  - `container-test`

## Health check behavior

The health controller currently reads executable drop-ins from:

- `/etc/health.d`

Built-in checks copied by the image:

- `/etc/health.d/osversion-check`
- `/etc/health.d/packages-check`
- `/etc/health.d/appversion-check`

To add downstream checks, copy executable scripts into `/etc/health.d/`.
Each script receives the check type (for example `liveness`, `readiness`, or
`startup`) as argument 1.

## Cron service

The image includes an s6-supervised cron daemon at:

- `/etc/services.d/crond/run`

It runs `sudo cron -f` (foreground, escalated via NOPASSWD sudoers rule)
under s6 supervision and will be automatically restarted if it crashes.

### User-level cron jobs

The `debian` user (uid 1000) is seeded with a crontab at build time from
`etc/crontab.debian`:

```text
*/5 * * * * /usr/bin/container-backup > /proc/1/fd/1 2>&1
```

This runs `/usr/bin/container-backup` every 5 minutes, with output directed to
the container's stdout (visible via `podman logs`).

At runtime, the `debian` user can manage their own cron jobs:

```bash
# List current crontab
crontab -l

# Edit crontab (adds/removes jobs in user space)
crontab -e
```

Downstream containers can:

- Override `/usr/bin/container-backup` with app-specific backup logic
- Add entries to the user crontab via `crontab -e` at runtime
- Seed additional crontab entries at build time by appending to the crontab
  file and re-installing it with `crontab -u <user> <file>`
- Add system-level scheduled tasks via `/etc/cron.d/` drop-in files

## Sudo privileges

Default sudo rules are in:

- `/etc/sudoers.d/debian`

Current defaults include `NOPASSWD` access for:

- `/usr/sbin/cron` (used by the s6 crond service to escalate to root)
- `/usr/sbin/update-ca-certificates`
- `/usr/bin/apt update`
- targeted `apt install --yes ...` for select troubleshooting tools
  (`bind9-dnsutils`, `iputils-ping`, `nmap`, `ncat`, `git`, `jq`)

Note: sudo requires `allowPrivilegeEscalation: true` in the Kubernetes
security context. When running with `allowPrivilegeEscalation: false`, sudo
commands will not work.

## User defaults

- Username: `debian`
- UID: `1000`
- GID: `1000`
- Shell: `/bin/zsh`
- Home: `/home/debian`
- Supplementary groups: `privileged`, `uucp`

Build with custom user values:

```bash
podman build -t debian \
  --build-arg USER=myapp \
  --build-arg UID=1000 \
  --build-arg GID=1000 \
  .
```

## Run examples

Start container:

```bash
podman run -d --name debian debian
```

Interactive shell:

```bash
podman run --rm -it debian /bin/zsh
```

Run with standard volume mounts:

```bash
podman run -d --name debian \
  -v ./config:/mnt/volumes/configuration:ro \
  -v ./data:/mnt/volumes/data \
  -v ./backup:/mnt/volumes/backup \
  -v ./secrets:/mnt/volumes/secrets:ro \
  debian
```

Run health checks:

```bash
podman exec debian container-health
podman exec debian container-liveness
podman exec debian container-test
```

## Downstream usage notes

- Override `/usr/bin/container-backup` with app-specific backup logic.
- Override `/usr/bin/container-version` to report your app version.
- Add service directories under `/etc/services.d/<service>/run`.
- Use `sudo` in `run` scripts only for services that require root (e.g. crond).
- Add custom health checks under `/etc/health.d`.
- Extend sudo policy via additional files in `/etc/sudoers.d`.

## Project structure

```text
.
├── .args
├── .gitignore
├── Containerfile
├── README.md
├── etc
│   ├── crontab.debian
│   ├── health.d
│   │   ├── appversion-check
│   │   ├── osversion-check
│   │   ├── packages-check
│   │   └── signature-check
│   ├── services.d
│   │   └── crond
│   │       └── run
│   ├── skel
│   │   ├── .vimrc
│   │   └── .zshrc
│   ├── sudoers.d
│   │   └── debian
│   └── zsh
│       └── zshrc
└── usr
    └── bin
        ├── container-backup
        ├── container-basesignature
        ├── container-health
        ├── container-signature
        ├── container-signaturecheck
        └── container-version
```

## License

[Debian Free Software Guidelines
(DFSG)](https://www.debian.org/social_contract#guidelines)
