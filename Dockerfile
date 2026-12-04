# The Cyber CTF attack box: Kali with its standard toolset, ready the moment a shell opens.
# The bare kalilinux/kali-rolling image ships no tools; kali-linux-headless is Kali's own
# default selection minus the desktop. Built for amd64 and arm64, so it is the same box on
# macOS (Intel and Apple Silicon), Linux and Windows.
FROM kalilinux/kali-rolling AS base

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
 && apt-get install -y kali-linux-headless \
 && apt-get clean \
 && rm -rf /var/lib/apt/lists/*

# A clean prompt and one stable window title, whatever terminal the launcher opens: root's, and
# every account's made after (its skeleton).
COPY bashrc.cyberctf /tmp/bashrc.cyberctf
RUN cat /tmp/bashrc.cyberctf >> /root/.bashrc \
 && cat /tmp/bashrc.cyberctf >> /etc/skel/.bashrc \
 && rm /tmp/bashrc.cyberctf

# The account the player works as (the launcher's shell opens as it): a home, bash, sudo without a
# password. The image's own user stays root, so the launcher can still set the box up; it makes the
# account again where the box starts from an image without it (player-account.sh). The name is the
# launcher's (the README's contract, which smoke-test.sh checks).
ARG PLAYER=player
COPY player-account.sh /tmp/player-account.sh
RUN account=$PLAYER sh /tmp/player-account.sh && rm /tmp/player-account.sh

WORKDIR /root
CMD ["sleep", "infinity"]

# The box with a desktop (`--target desktop`, published as cyberctf/attack-box:desktop): Kali's
# XFCE, as the VM form has it (vm/desktop.sh), on a VNC server the player's account runs, which
# listens on the container's loopback only. The launcher's Screen reaches it through
# `docker exec` (desktop/cyberctf-desktop), so the box publishes no port and nothing on the lab's
# network sees it. It starts when the Screen first opens, not with the box. No screen lockers:
# nobody is at a keyboard to unlock one.
FROM base AS desktop
RUN apt-get update \
 && apt-get install -y kali-desktop-xfce tigervnc-standalone-server dbus-x11 socat \
 && apt-get clean \
 && rm -rf /var/lib/apt/lists/* \
 && rm -f /etc/xdg/autostart/light-locker.desktop /etc/xdg/autostart/xfce4-screensaver.desktop
COPY --chmod=0755 desktop/cyberctf-desktop /usr/local/bin/cyberctf-desktop
COPY --chmod=0755 desktop/xstartup /usr/local/lib/cyberctf/xstartup

# The headless box: the default build, published as cyberctf/attack-box:latest.
FROM base AS headless
