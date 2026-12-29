# shellcheck shell=sh
# Part of dropbear.conf, which dropbear's initramfs scripts source. Its
# init-bottom script waits up to 60 s for the network to come up before it
# stops dropbear. The disk is open by then, so a DHCP client still running is
# ended instead: it must not live on into the booted system.
case "$0" in
  */init-bottom/dropbear)
    starter=$(cat /run/dropbear.pid 2>/dev/null)
    if [ -n "${starter}" ] &&
      [ "$(readlink -f "/proc/${starter}/exe")" != "$(readlink -f /sbin/dropbear)" ]; then
      kill "${starter}" 2>/dev/null
      rm -f /run/dropbear.pid
      tries=20
      while clients=$(pidof dhcpcd) && [ "${tries}" -gt 0 ]; do
        # shellcheck disable=SC2086  # one PID per word
        kill ${clients} 2>/dev/null
        sleep 0.1
        tries=$((tries - 1))
      done
      # shellcheck disable=SC2086  # one PID per word
      [ -z "${clients}" ] || kill -9 ${clients} 2>/dev/null
    fi
    ;;
  *) ;;
esac
