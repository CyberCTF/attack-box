apt-get install -y $keep kali-desktop-xfce lightdm
# LightDM signs the player in to XFCE, on the VM's own screen; its X server never blanks it.
mkdir -p /etc/lightdm/lightdm.conf.d
printf '[Seat:*]\nautologin-user=player\nautologin-user-timeout=0\nautologin-session=xfce\nuser-session=xfce\nxserver-command=X -s 0 -dpms\n' > /etc/lightdm/lightdm.conf.d/50-cyberctf-autologin.conf
groupadd -f -r autologin
usermod -a -G autologin player
# No screen lock: Kali's lockers don't start for the player, and at each sign-in the session
# turns off blanking, the screensaver's lock, the power manager's and the session's own.
mkdir -p /home/player/.config/autostart
for locker in light-locker xfce4-screensaver; do
  printf '[Desktop Entry]\nHidden=true\n' > "/home/player/.config/autostart/$locker.desktop"
done
chown -R player: /home/player/.config
cat > /usr/local/bin/cyberctf-no-screen-lock <<'NOLOCK'
#!/bin/sh
xset s off -dpms
off() { xfconf-query -c "$1" -p "$2" -n -t bool -s false; }
off xfce4-screensaver /saver/enabled
off xfce4-screensaver /lock/enabled
off xfce4-power-manager /xfce4-power-manager/dpms-enabled
off xfce4-power-manager /xfce4-power-manager/lock-screen-suspend-hibernate
off xfce4-session /shutdown/LockScreen
exit 0
NOLOCK
chmod 0755 /usr/local/bin/cyberctf-no-screen-lock
printf '[Desktop Entry]\nType=Application\nName=No screen lock\nExec=/usr/local/bin/cyberctf-no-screen-lock\nNoDisplay=true\n' > /etc/xdg/autostart/cyberctf-no-screen-lock.desktop
# Kali's cloud kernel (its amd64 image's) has no display driver, no PS/2 mouse and no USB: the VM's
# screen stays a text console and the mouse does nothing. Its full kernel has them all, and GRUB
# boots it from the next start (the launcher reboots the box after this set-up). GRUB names it by
# its menu title: on its own, it sorts the cloud kernel first.
if [ "$(dpkg --print-architecture)" = amd64 ] && case "$(uname -r)" in *-cloud-*) true ;; *) false ;; esac; then
  apt-get install -y $keep linux-image-amd64
  full="$(ls /boot/vmlinuz-*-amd64 | grep -v -- -cloud- | sed 's|.*/vmlinuz-||' | sort -V | tail -n 1)"
  update-grub
  advanced="$(sed -n "s/^submenu '\([^']*\)'.*/\1/p" /boot/grub/grub.cfg | head -n 1)"
  mkdir -p /etc/default/grub.d
  printf 'GRUB_DEFAULT="%s>%s, with Linux %s"\n' "$advanced" "${advanced#Advanced options for }" "$full" > /etc/default/grub.d/90-cyberctf-full-kernel.cfg
  update-grub
fi
systemctl set-default graphical.target
systemctl enable lightdm
systemctl restart lightdm
