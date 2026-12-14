#!/usr/bin/env bash
# Smoke test of a built attack box image: started the way the launcher starts it
# (`docker run -d --init --cap-add NET_ADMIN <image> sleep infinity`),
# then what the launcher and the player rely on from inside it.
# Usage: ./smoke-test.sh <image> [desktop]   (desktop: the box with a desktop, its Screen too)
set -euo pipefail

image=${1:?usage: smoke-test.sh <image> [desktop]}
form=${2:-headless}
name=attack-box-smoke-$$
# The account the launcher's shell opens as (the README's contract).
player=player

cleanup() { docker rm -f "$name" >/dev/null 2>&1 || true; }
trap cleanup EXIT

fail() {
  echo "::error::$*"
  exit 1
}

# What the desktop ran and said, before failing on it.
desktop_fail() {
  docker exec "$name" ps -eo pid,user,stat,args | grep -E 'Xtigervnc|xfce|xfconf|xfsettings|dbus|xstartup' | grep -v grep || true
  docker exec "$name" sh -c 'cat /tmp/cyberctf-desktop-*/desktop.log' 2>/dev/null | tail -60 || true
  fail "$@"
}

docker run -d --init --name "$name" --hostname attacker --cap-add NET_ADMIN "$image" sleep infinity >/dev/null
[ "$(docker inspect -f '{{.State.Running}}' "$name")" = true ] || fail "the box does not stay up"
echo "architecture: $(docker exec "$name" uname -m)"

# The in-app shell is `docker exec -it <box> bash`; closing it runs a POSIX sh loop over /proc
# (end_session_script) with tr, grep and kill.
for tool in bash sh tr grep kill; do
  docker exec "$name" sh -c "command -v $tool" >/dev/null || fail "missing $tool (the launcher's shell needs it)"
done

# The integration tests reach a target with curl from inside the box; the rest is the standard
# Kali toolset (kali-linux-headless) players expect.
for tool in curl ip nmap python3 sqlmap hydra john nikto msfconsole; do
  docker exec "$name" sh -c "command -v $tool" >/dev/null || fail "missing $tool"
done

# NET_ADMIN is granted so the player can change routes and interfaces.
docker exec "$name" ip link set lo mtu 65535 || fail "cannot change interfaces with NET_ADMIN"

# The bashrc keeps one stable terminal title (bashrc.cyberctf).
title=$(docker exec "$name" bash -ic 'printf %s "$PROMPT_COMMAND"' 2>/dev/null)
case "$title" in
  *"Cyber CTF attack box"*) ;;
  *) fail "the shell does not set the Cyber CTF title (PROMPT_COMMAND=$title)" ;;
esac

# The launcher's shell opens as the player's account (`docker exec --user`), in its home, with sudo
# and no password; root stays the image's user.
[ "$(docker exec "$name" whoami)" = root ] || fail "the image's own user is not root"
[ "$(docker exec --user "$player" "$name" whoami)" = "$player" ] || fail "no $player account"
home=$(docker exec --user "$player" "$name" sh -c 'cd && pwd && touch .written && echo ok')
[ "$home" = "/home/$player
ok" ] || fail "$player has no home it writes to ($home)"
docker exec --user "$player" "$name" sudo -n true || fail "$player cannot sudo without a password"
title=$(docker exec --user "$player" "$name" bash -ic 'printf %s "$PROMPT_COMMAND"' 2>/dev/null)
case "$title" in
  *"Cyber CTF attack box"*) ;;
  *) fail "$player's shell does not set the Cyber CTF title (PROMPT_COMMAND=$title)" ;;
esac

# The box with a desktop: the launcher's Screen is one VNC connection carried by `docker exec`, as
# the player (desktop/cyberctf-desktop). The first one starts the desktop; the server speaks first
# (its RFB version), listens on the container's loopback only, and XFCE's session runs for the
# player. The headless box has none of it.
if [ "$form" = desktop ]; then
  banner=$(sleep 5 | docker exec -i --user "$player" "$name" cyberctf-desktop connect | head -c 11) || true
  case "$banner" in
    "RFB 003.008") ;;
    *) fail "the desktop's VNC server did not answer through cyberctf-desktop connect (got '$banner')" ;;
  esac
  listening=$(docker exec "$name" ss -Hltn 'sport = :5901' | awk '{print $4}' | sort -u | tr '\n' ' ')
  case "$listening" in
    "127.0.0.1:5901 " | "127.0.0.1:5901 [::1]:5901 ") ;;
    *) fail "the desktop's VNC server listens beyond the container's loopback ($listening)" ;;
  esac
  docker exec --user "$player" "$name" cyberctf-desktop status || fail "the desktop does not stay up"
  session=0
  for _ in $(seq 30); do
    if docker exec "$name" pgrep -u "$player" -x xfce4-session >/dev/null; then session=1; break; fi
    sleep 1
  done
  [ "$session" = 1 ] || desktop_fail "no XFCE session runs for $player on the desktop"
  settings=0
  for _ in $(seq 30); do
    if docker exec "$name" pgrep -u "$player" -x xfsettingsd >/dev/null; then settings=1; break; fi
    sleep 1
  done
  [ "$settings" = 1 ] || desktop_fail "XFCE's settings daemon does not run on the desktop"
  # A second Screen joins the same desktop.
  again=$(sleep 2 | docker exec -i --user "$player" "$name" cyberctf-desktop connect | head -c 11) || true
  [ "$again" = "RFB 003.008" ] || fail "a second connection to the desktop was refused (got '$again')"
  docker exec --user "$player" "$name" cyberctf-desktop stop
  ! docker exec --user "$player" "$name" cyberctf-desktop status || fail "the desktop does not stop"
  # Screens opened at once (a Reconnect while the first still starts) start one desktop: two
  # sessions on one display lost their session bus, and XFCE said it couldn't reach its settings.
  for _ in 1 2 3; do
    (sleep 8 | docker exec -i --user "$player" "$name" cyberctf-desktop connect >/dev/null 2>&1 &)
  done
  settings=0
  for _ in $(seq 30); do
    if docker exec "$name" pgrep -u "$player" -x xfsettingsd >/dev/null; then settings=1; break; fi
    sleep 1
  done
  [ "$settings" = 1 ] || desktop_fail "XFCE's settings daemon does not run after Screens opened at once"
  sessions=$(docker exec "$name" pgrep -c -u "$player" -x xfce4-session) || true
  [ "$sessions" = 1 ] || desktop_fail "Screens opened at once started $sessions XFCE sessions, not one"
  docker exec --user "$player" "$name" cyberctf-desktop stop
else
  ! docker exec "$name" sh -c 'command -v cyberctf-desktop' >/dev/null || fail "the headless box carries the desktop"
fi

echo "attack box OK: $image ($form)"
