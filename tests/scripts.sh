#!/usr/bin/env bash
# shellcheck disable=SC2016 # the scripts' own text, its `$` literal
# The scripts' behaviour, on stand-ins for the tools they call (no root, no VM): what the launcher
# relies on when it downloads them at its pinned commit. Run by ./check.sh. Moved from the
# launcher's own tests (src-tauri/src/runtime/attack_box/tests.rs) when it stopped keeping a copy.
set -euo pipefail
cd "$(dirname "$0")/.."

failed=0
fail() { echo "FAIL: $*" >&2; failed=1; }
ok() { echo "ok: $*"; }
contains() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
# The position of $2 in $1 (its first), -1 when absent.
at() { local rest="${1%%"$2"*}"; if [ "$rest" = "$1" ]; then echo -1; else echo "${#rest}"; fi; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# Stand-in programs in a folder of their own, first on PATH.
stub() { mkdir -p "$1"; printf '%s\n' "$3" > "$1/$2"; chmod 755 "$1/$2"; }

# --- vm/kali.sh: Kali's archive keyring checked before apt trusts it --------------------------
kali="$(cat vm/kali.sh)"
for key in 827C8569F2518CC677FECA1AED65462EC8D5E4C5 44C6513A8E4FB3D30875F758ED444FF07D8D0BF6; do
  contains "$kali" "$key" || fail "kali.sh: Kali's archive key $key"
done
download=$(at "$kali" "archive.kali.org/archive-keyring.gpg")
checked=$(at "$kali" '[ "$k" = "44C6513A8E4FB3D30875F758ED444FF07D8D0BF6 827C8569F2518CC677FECA1AED65462EC8D5E4C5" ]')
refused=$(at "$kali" "Nothing was installed")
trusted=$(at "$kali" "/usr/share/keyrings/kali-archive-keyring.gpg")
used=$(at "$kali" "signed-by=")
if [ "$download" -ge 0 ] && [ "$download" -lt "$checked" ] && [ "$checked" -lt "$trusted" ] && [ "$refused" -lt "$trusted" ] && [ "$trusted" -lt "$used" ]; then
  ok "kali.sh checks the keyring before apt trusts it"
else
  fail "kali.sh: downloaded ($download) < checked ($checked) and refused ($refused) < trusted ($trusted) < used ($used)"
fi
if ! contains "$kali" '-o "$d/key"' || contains "$kali" "-o /usr/share/keyrings"; then fail "kali.sh: the keyring is downloaded into the private folder"; fi

# --- vm/toolset.sh: nothing on Kali's own box, a small fixed set elsewhere -------------------
toolset_calls() { # $1: dpkg-query's answer for the toolset
  local dir="$tmp/toolset-$RANDOM"
  stub "$dir" dpkg-query "#!/bin/sh
printf '%s' '$1'"
  stub "$dir" apt-get "#!/bin/sh
echo \"\$*\" >> '$dir/calls'"
  { echo "keep=''"; cat vm/toolset.sh; } | PATH="$dir:/usr/bin:/bin" sh
  cat "$dir/calls" 2>/dev/null || true
}
if [ -z "$(toolset_calls 'install ok installed')" ]; then ok "a box with the toolset takes nothing from the archive"; else fail "toolset.sh: a box with the toolset called apt-get"; fi
got="$(toolset_calls '')"
first="$(printf '%s\n' "$got" | head -1)"
install="$(printf '%s\n' "$got" | sed -n 2p)"
if [ "$first" = update ] && contains "$install" 'install -y kali-linux-core nmap' && contains "$install" ' sqlmap ' && ! contains "$install" kali-linux-headless; then
  ok "a box without Kali's toolset (Debian made Kali, on Arm) is given the small set, not all of it"
else
  fail "toolset.sh: without the toolset: got [$got]"
fi

# --- player-account.sh: the account, its sudo, its password, the shared folder's group -------
account="$(cat player-account.sh)"
if contains "$account" '{ printf '"'"'%s:'"'"' "$account"; cat "$password_hash"; } | chpasswd -e'; then ok "the password's hash goes to chpasswd on its standard input, never a command line"; else fail "player-account.sh: the hash read from its file into chpasswd -e"; fi
if ! contains "$account" "NOPASSWD: ALL" || ! contains "$account" "--create-home"; then fail "player-account.sh: a home and sudo with no password"; fi
account_calls() { # $1: shared_squashed's value; a shared folder owned by uid/gid 1000 (`vagrant`)
  local dir="$tmp/account-$RANDOM"
  mkdir -p "$dir/shared" "$dir/sudoers.d"
  local record="#!/bin/sh
echo \"\$(basename \"\$0\") \$*\" >> '$dir/calls'"
  stub "$dir/bin" stat "#!/bin/sh
echo 1000"
  stub "$dir/bin" getent "#!/bin/sh
case \"\$1 \$2\" in
  'passwd 1000') echo 'vagrant:x:1000:1000::/home/vagrant:/bin/sh' ;;
  'group 1000') echo 'vagrant:x:1000:' ;;
  *) exit 2 ;;
esac"
  stub "$dir/bin" id "#!/bin/sh
exit 1"
  for t in useradd usermod groupadd; do stub "$dir/bin" "$t" "$record"; done
  # The sudo rule goes to the test's folder, not the computer's.
  sed "s|/etc/sudoers.d|$dir/sudoers.d|g" player-account.sh > "$dir/player-account.sh"
  PATH="$dir/bin:/usr/bin:/bin" account=player shared="$dir/shared" shared_squashed="$1" sh "$dir/player-account.sh"
  [ -f "$dir/sudoers.d/player" ] || fail "player-account.sh: its sudo rule"
  cat "$dir/calls"
}
shell=/bin/sh; [ -x /bin/bash ] && shell=/bin/bash
got="$(account_calls '')"
want="useradd --create-home --shell $shell player"$'\n'"usermod -a -G vagrant player"
if [ "$got" = "$want" ]; then ok "the player joins the shared folder's group"; else fail "player-account.sh: not squashed: got [$got], want [$want]"; fi
# Regression: on QEMU under Linux the player couldn't write in the shared folder through a
# supplementary group, which the unprivileged virtiofsd refuses.
got="$(account_calls 1)"
want="useradd --create-home --shell $shell player"$'\n'"usermod -g vagrant player"
if [ "$got" = "$want" ]; then ok "where the folder is squashed, its group is the player's own"; else fail "player-account.sh: squashed: got [$got], want [$want]"; fi

# Regression: on the bare kalilinux/kali-rolling image the player had no sudo (not installed) and
# su refused the password (root's stayed locked). Root takes the player's hash; sudo is installed
# where missing, and a box that can't install it still gets its account.
root_calls() { # $1: what apt-get does (its exit status)
  local dir="$tmp/root-$RANDOM"
  mkdir -p "$dir/bin" "$dir/sudoers.d"
  printf '%s\n' '$6$salt$hash' > "$dir/hash"
  # Only these tools on PATH: the computer's own sudo out of sight.
  for t in mkdir chmod cat cut; do ln -s "$(command -v "$t")" "$dir/bin/$t"; done
  stub "$dir/bin" id "#!/bin/sh
exit 0"
  stub "$dir/bin" chpasswd "#!/bin/sh
echo \"chpasswd \$* \$(cat)\" >> '$dir/calls'"
  stub "$dir/bin" apt-get "#!/bin/sh
echo \"apt-get \$*\" >> '$dir/calls'; exit $1"
  sed "s|/etc/sudoers.d|$dir/sudoers.d|g" player-account.sh > "$dir/player-account.sh"
  PATH="$dir/bin" account=player password_hash="$dir/hash" /bin/sh "$dir/player-account.sh" 2>"$dir/err" || echo "exit $?"
  cat "$dir/calls" "$dir/err"
}
got="$(root_calls 0)"
if contains "$got" 'chpasswd -e player:$6$salt$hash' && contains "$got" 'chpasswd -e root:$6$salt$hash'; then ok "root takes the player's password (su)"; else fail "player-account.sh: root's password: got [$got]"; fi
if contains "$got" "update" && contains "$got" "install -y --no-install-recommends sudo"; then ok "sudo is installed where the box has none"; else fail "player-account.sh: sudo installed: got [$got]"; fi
got="$(root_calls 1)"
if ! contains "$got" "exit " && contains "$got" "sudo couldn't be installed"; then ok "a box that can't install sudo still gets its account"; else fail "player-account.sh: sudo out of reach: got [$got]"; fi

# --- vm/desktop.sh: XFCE, the player signed in, the screen never locked ----------------------
desktop="$(cat vm/desktop.sh)"
for want in "install -y \$keep kali-desktop-xfce lightdm" "autologin-user=player" "systemctl set-default graphical.target" \
  "xserver-command=X -s 0 -dpms" "for locker in light-locker xfce4-screensaver" "Hidden=true" "xset s off -dpms" \
  "off xfce4-screensaver /lock/enabled" "off xfce4-power-manager /xfce4-power-manager/lock-screen-suspend-hibernate" \
  "off xfce4-session /shutdown/LockScreen" "/etc/xdg/autostart/cyberctf-no-screen-lock.desktop" "/home/player/.config/autostart"; do
  contains "$desktop" "$want" || fail "desktop.sh: $want"
done
# Kali's cloud kernel (no display driver, mouse or USB) is replaced by its full kernel, which GRUB
# boots by its menu title; a box on another kernel, or not amd64, keeps its own.
desktop_run() { # $1: the running kernel, $2: dpkg's architecture
  local dir="$tmp/desktop-$RANDOM"
  mkdir -p "$dir/home/player" "$dir/boot/grub"
  : > "$dir/boot/vmlinuz-7.1.5+kali-cloud-amd64"
  : > "$dir/boot/vmlinuz-7.1.5+kali-amd64"
  : > "$dir/boot/vmlinuz-6.19.2+kali-amd64"
  printf "%s\n" "menuentry 'Kali GNU/Linux' {" "submenu 'Advanced options for Kali GNU/Linux' \$menuentry_id_option 'gnulinux-advanced-x' {" > "$dir/boot/grub/grub.cfg"
  for tool in apt-get groupadd usermod chown chmod systemctl update-grub; do stub "$dir/bin" "$tool" "#!/bin/sh
echo \"$tool \$*\" >> $dir/calls"; done
  stub "$dir/bin" uname "#!/bin/sh
echo '$1'"
  stub "$dir/bin" dpkg "#!/bin/sh
echo '$2'"
  sed -e "s|/etc/|$dir/etc/|g" -e "s|/boot/|$dir/boot/|g" -e "s|/home/player|$dir/home/player|g" -e "s|/usr/local/bin/|$dir/|g" vm/desktop.sh > "$dir/desktop.sh"
  PATH="$dir/bin:/usr/bin:/bin" keep="" /bin/sh "$dir/desktop.sh" 2>"$dir/err" || echo "exit $?"
  cat "$dir/err"
  [ -f "$dir/etc/default/grub.d/90-cyberctf-full-kernel.cfg" ] && echo "grub: $(cat "$dir/etc/default/grub.d/90-cyberctf-full-kernel.cfg")"
  cat "$dir/calls"
}
got="$(desktop_run 7.1.5+kali-cloud-amd64 amd64)"
if ! contains "$got" "exit " && contains "$got" "apt-get install -y linux-image-amd64" \
  && contains "$got" 'grub: GRUB_DEFAULT="Advanced options for Kali GNU/Linux>Kali GNU/Linux, with Linux 7.1.5+kali-amd64"' \
  && [ "$(printf '%s\n' "$got" | grep -c '^update-grub')" = 2 ]; then
  ok "a box on Kali's cloud kernel gets its full kernel, booted by GRUB from the next start"
else
  fail "desktop.sh on the cloud kernel: got [$got]"
fi
for kernel in "7.1.5+kali-amd64 amd64" "6.12.0-cloud-arm64 arm64"; do
  # shellcheck disable=SC2086 # the kernel and its architecture, split on purpose
  got="$(desktop_run $kernel)"
  if ! contains "$got" "exit " && ! contains "$got" "linux-image" && ! contains "$got" "grub" && contains "$got" "restart lightdm"; then
    ok "a box on $kernel keeps its kernel"
  else
    fail "desktop.sh on $kernel: got [$got]"
  fi
done

# --- vm/kali.sh: the VM's network kept across reboots ------------------------------------------
# Regression: Kali's netplan didn't set up cloud-init's network again at boot; after a reboot the
# box had no address and NetworkManager asked DHCP for one.
kali_network() { # $1: the files cloud-init's netplan made in /run/systemd/network
  local dir="$tmp/kali-$RANDOM" f
  mkdir -p "$dir/run/systemd/network" "$dir/etc"
  echo 'ID=kali' > "$dir/etc/os-release"
  for f in $1; do printf '[Match]\nName=eth0\n' > "$dir/run/systemd/network/$f"; chmod 640 "$dir/run/systemd/network/$f"; done
  stub "$dir/bin" apt-get "#!/bin/sh
exit 0"
  sed -e "s|/etc/|$dir/etc/|g" -e "s|/run/|$dir/run/|g" vm/kali.sh > "$dir/kali.sh"
  PATH="$dir/bin:/usr/bin:/bin" /bin/sh "$dir/kali.sh" 2>&1 || echo "exit $?"
  ls "$dir/etc/systemd/network" 2>/dev/null
  for f in "$dir"/etc/systemd/network/*; do [ -e "$f" ] && [ "$(stat -c %a "$f")" != 640 ] && echo "mode of $(basename "$f"): $(stat -c %a "$f")"; done
  cat "$dir/etc/NetworkManager/conf.d/90-cyberctf-networkd.conf" 2>/dev/null || true
}
got="$(kali_network "10-netplan-eth0.network 10-netplan-eth0.link")"
# Regression: a plain copy was root's alone; networkd (its own user, netplan's files' group) couldn't
# read it. The owner and group, which only root can set, are kept with the mode.
contains "$(cat vm/kali.sh)" 'cp -p "$f" /etc/systemd/network/' || fail "kali.sh: netplan's files copied with their owner, group and mode"
if ! contains "$got" "exit " && ! contains "$got" "mode of" && contains "$got" "10-netplan-eth0.network" && contains "$got" "10-netplan-eth0.link" && contains "$got" "unmanaged-devices=interface-name:eth0;"; then
  ok "cloud-init's network is kept on the disk, and NetworkManager leaves it to networkd"
else
  fail "kali.sh with netplan's network: got [$got]"
fi
got="$(kali_network "")"
if ! contains "$got" "exit " && ! contains "$got" "unmanaged"; then ok "a VM with no netplan network keeps its own"; else fail "kali.sh without netplan's network: got [$got]"; fi

# --- nothing accepted on the player's behalf ---------------------------------------------------
# No switch that accepts a licence, an agreement or terms for the player (comments aside): where a
# vendor asks, its own window shows it and the player accepts it there. Moved from the launcher's
# consent scan (src-tauri/src/testing/source_scan/consent.rs).
accepts='--accept-license|--accept-licence|--accept-package-agreements|--accept-source-agreements|--accept-eula|--accept-terms|--agree-tos|-license accept|accepted-license|license select true|accept_eula|accepteula|/eula'
for f in player-account.sh vm/*.sh Dockerfile bashrc.cyberctf; do
  found="$(grep -vE '^[[:space:]]*#' "$f" | grep -inE -e "$accepts" || true)"
  if [ -n "$found" ]; then fail "$f accepts for the player: $found"; fi
done

if [ "$failed" = 0 ]; then ok "the scripts behave as the launcher relies on"; fi

exit "$failed"
