ARG DEBIAN_VERSION=13.8-slim
FROM docker.io/library/debian:${DEBIAN_VERSION} as container

# ╭――――――――――――――――――――╮
# │ METADATA           │
# ╰――――――――――――――――――――╯
LABEL org.opencontainers.image.title="debian"
LABEL org.opencontainers.image.description="A Debian base container."
LABEL org.opencontainers.image.url="https://hub.docker.com/r/gautada/debian"
LABEL org.opencontainers.image.source="https://github.com/gautada/debian"
LABEL org.opencontainers.image.version="${DEBIAN_VERSION}"
LABEL org.opencontainers.image.license="Debian Free Software Guidelines (DFSG)"

# ╭――――――――――――――――――――╮
# │ PACKAGES           │
# ╰――――――――――――――――――――╯
# This package section installs the base packges to make the the container 
# have the base capabilities across all containers.  This section should
# install and then clean the package management system.
#
# ca-certificate - Needed to support all manor of SSL stuff
# cron - Cron daemon for scheduled user-level jobs
# curl - HTTP(s) client
# procps - System information
# s6 - Control container processes
# sudo - Priviledged permissions
# tzdata - Timezone data
# vim.tiny - Standard editor
# zsh - Standardized shell
RUN apt-get update \
 && apt-get upgrade --yes \
 && apt-get install --yes --no-install-recommends \
            ca-certificates cron curl procps s6 sudo tzdata vim.tiny zsh \
 && apt-get clean \
 && rm -rf /var/lib/apt/lists/*

# ╭―――――――――――――――――――╮
# │ TIMEZONE          │
# ╰―――――――――――――――――――╯
# Set the timezone to east coast us so logs and interaction do not need to be
# time shifted.
RUN echo "America/New_York" > /etc/timezone \
 && /bin/ln -fsv "/usr/share/zoneinfo/$(cat /etc/timezone)" /etc/localtime

# ╭――――――――――――――――――――╮
# │ LOCALE             │
# ╰――――――――――――――――――――╯
# Set locale to UTF-8 to avoid terminal falling back to ASCII-only mode.
# C.UTF-8 is a built-in glibc locale; no additional packages are required.
ENV LANG=C.UTF-8
ENV LC_ALL=C.UTF-8

# ╭――――――――――――――――――――╮
# │ VOLUMES            │
# ╰――――――――――――――――――――╯
# The volumes section creates the mount points for the most common volume
# mounts.  Configuration is for mounting configmaps, Data is for any runtime
# data that needed to persist across container restarts.  Backup is for local
# backup functions to have a local cahce.  Secrets provides a mount point for
# secret files to be accessible.
RUN /bin/mkdir -p /mnt/volumes/configuration \
                  /mnt/volumes/data \
                  /mnt/volumes/backup \
                  /mnt/volumes/secrets
 
# ╭――――――――――――――――――――――――╮
# │ DAEMON - CROND         │
# ╰――――――――――――――――――――――――╯
# The crond service runs the cron daemon under s6 supervision.
# User-level crontabs let the debian user (uid 1000) schedule jobs
# such as container-backup without requiring root.
COPY etc/services.d/crond/run /etc/services.d/crond/run
RUN chmod +x /etc/services.d/crond/run
# This is the default container backup script. The intention is that the
# downstream containers would overload and replace this script with their own
# backup definition. It runs every minute via the uid 1000 user's crontab.
COPY usr/bin/container-backup /usr/bin/container-backup
RUN chmod +x /usr/bin/container-backup
# Template crontab for uid 1000. Installed at runtime by the crond s6
# service using uid 1000 lookup (username-agnostic). Downstream containers
# override /usr/bin/container-backup or change the schedule.
COPY etc/crontab.debian /etc/crontab.debian

# ╭――――――――――――――――――――╮
# │ PRIVILEGE          │
# ╰――――――――――――――――――――╯
# Privileges provides a mechanism for least privilege.  This capability takes
# a priviliges file into a drop-in folder.  A privileges files is in a sudoers
# file format.  This defines what explicit commands can be run by the
# privileged user group.  
COPY etc/sudoers.d/debian /etc/sudoers.d/debian
RUN /usr/sbin/groupadd --gid 99 privileged

# ╭――――――――――――――――――――╮
# │ VERSION            │
# ╰――――――――――――――――――――╯
# The version capability provides an easy way for getting the version of the
# software within the container.  This is usuallly used in the CICD process to
# confirm the intended version is the version that was built.  The version file
# is just a script that returns ONLY the version of the software running.
COPY usr/bin/container-version /usr/bin/container-version
RUN chmod +x /usr/bin/container-version

# ╭――――――――――――――――――――╮
# │ BUILD SIGNATURE    │
# ╰――――――――――――――――――――╯
# This signature is added to the container build via a build-arg parameter.
# The signature-container.sh script returns the local signature.
# The signature-repository.sh script returns the latest repository signature.
ARG DEBIAN_VERSION=13.8-slim
ARG GIT_COMMIT
RUN /bin/mkdir -p /etc/container \
 && echo "${DEBIAN_VERSION%%-*}" > /etc/container/osversion \
 && echo "${GIT_COMMIT:-unknown}" > /etc/container/signature
COPY usr/bin/container-signature /usr/bin/container-signature
COPY usr/bin/container-basesignature /usr/bin/container-basesignature
COPY usr/bin/container-signaturecheck /usr/bin/container-signaturecheck
RUN chmod +x /usr/bin/container-signature \
             /usr/bin/container-basesignature \
             /usr/bin/container-signaturecheck

# ╭――――――――――――――――――――╮
# │ HEALTH             │
# ╰――――――――――――――――――――╯
# The health mechanism uses the the health.d drop-in to hold scripts that test
# the container's health.  This mechanism support individual container
# controllers to support liveness, readiness, and startup. This mechanism also
# supports a test feature that is used in the CICD process to make sure the
# container is working.  This means that the container should be able to run
# independently of the environment and configuration it is intended to run
# within. For downstream containers just define a health script and put in the
# /etc/health.d/ drop-in folder.
COPY usr/bin/container-health /usr/bin/container-health
RUN /bin/mkdir -p /etc/health.d \
 && /bin/ln -fsv /usr/bin/container-health /usr/bin/container-liveness \
 && /bin/ln -fsv /usr/bin/container-health /usr/bin/container-readiness \
 && /bin/ln -fsv /usr/bin/container-health /usr/bin/container-startup \
 && /bin/ln -fsv /usr/bin/container-health /usr/bin/container-test
COPY etc/health.d/osversion-check /etc/health.d/osversion-check
COPY etc/health.d/packages-check /etc/health.d/packages-check
COPY etc/health.d/appversion-check /etc/health.d/appversion-check
RUN chmod +x /usr/bin/container-health /etc/health.d/osversion-check \
             /etc/health.d/packages-check /etc/health.d/appversion-check

# ╭――――――――――――――――――――╮
# │ ZSH                │
# ╰――――――――――――――――――――╯
# Configure zsh with system-wide and user skeleton configurations.
# The /etc/zsh/zshrc provides system-wide defaults.
# The /etc/skel/.zshrc is copied to user home on creation via useradd --create-home.
COPY etc/zsh/zshrc /etc/zsh/zshrc
COPY etc/skel/.zshrc /etc/skel/.zshrc

# ╭――――――――――――――――――――╮
# │ VIM                │
# ╰――――――――――――――――――――╯
# Provide a default vimrc configuration for vim.tiny.
# Copied to /etc/skel/.vimrc so all users created with --create-home
# inherit it automatically. Also explicitly placed at /home/debian/.vimrc
# to satisfy the issue requirement for the default container user.
COPY etc/skel/.vimrc /etc/skel/.vimrc
COPY etc/skel/.vimrc /root/.vimrc

# ╭――――――――――――――――――――╮
# │ USER               │
# ╰――――――――――――――――――――╯
# The user configuration defines the main container user account.  Downstream
# containers will modify the user to be a name that is reasonable for the
# image/container's purpose.  This user will be given privileges using the
# privileged group and the default shell will be setup.  As well as ownership
# of volume mount folders.
ARG USER=debian
ARG UID=1000
ARG GID=$UID
# SHELL ["/bin/bash", "-o", "pipefail", "-c"]
# Note: Password login is locked for container security. Access is controlled
# externally via podman/docker exec. Sudo uses NOPASSWD rules in /etc/sudoers.d/debian.
RUN /usr/sbin/groupadd --gid $GID $USER \
 && /usr/sbin/useradd --create-home --gid $GID --shell /bin/zsh \
                      --uid $UID $USER \
 && /usr/sbin/usermod -aG privileged,uucp $USER \
 && /usr/bin/passwd -l $USER
 # When you overload the user in a downstream container
 # PASSWORD="$(openssl rand -base64 32 | tr -dc 'A-Za-z0-9' | head -c 24)"
 # printf '%s:%s\n' "$USER" "$PASSWORD" | /usr/sbin/chpasswd
 #
 # Crontab: installed at runtime by the crond s6 service, which looks up
 # uid 1000's current username and runs `crontab -u <user> /etc/crontab.debian`.
 # This is username-agnostic — downstream renames do not break the crontab.

# ╭――――――――――――――――――――╮
# │ FILES              │
# ╰――――――――――――――――――――╯
WORKDIR /home/$USER
RUN /bin/chown -R $USER:uucp /etc/services.d \
 && /bin/chown -R $USER:uucp /mnt/volumes/backup \
 && /bin/chown -R $USER:uucp /mnt/volumes/configuration \
 && /bin/chown -R $USER:uucp /mnt/volumes/data \
 && /bin/chown -R $USER:uucp /mnt/volumes/secrets
VOLUME /mnt/volumes/backup
VOLUME /mnt/volumes/configuration
VOLUME /mnt/volumes/data
VOLUME /mnt/volumes/secrets

# ╭――――――――――――――――――――╮
# │ CONTAINER          │
# ╰――――――――――――――――――――╯
USER $USER
ENTRYPOINT [ "/usr/bin/s6-svscan" , "/etc/services.d" ]
EXPOSE 8080/tcp
# WORKDIR /
