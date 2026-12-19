#!/usr/bin/env bash
# Reach the home network from inside it as if from outside, through a Proton
# VPN WireGuard tunnel that only test traffic uses.
#
#   ./scripts/outside-net.sh up [wifi] [eth]   # default: both
#   ./scripts/outside-net.sh down
#   ./scripts/outside-net.sh status
#   ./scripts/outside-net.sh run CMD...         # run CMD with an outside view
#
# Test devices join a Wi-Fi hotspot or a USB Ethernet adapter (NetworkManager
# "shared" mode); everything they send leaves through the tunnel, or nowhere
# when it is down. "run" gives a command its own network namespace (pasta)
# whose connections all start from the tunnel address. Nothing is persistent:
# the tunnel, rules and nft table are runtime state, the profiles are
# unsaved, so down or a reboot leaves no trace.
#
# Files in ~/.config/outside-hotspot (mode 600):
#   proton.conf  a Proton VPN WireGuard config: account.protonvpn.com >
#                Downloads > WireGuard configuration, GNU/Linux, a free server
#   eth-mac      MAC address of the USB Ethernet adapter, for "eth"
#   wifi-psk     the hotspot password, generated on first use
#
# Needs wireguard-tools, passt (pasta), nftables and polkit. A WireGuard client
# tested through it needs an MTU of 1340 or less: it rides inside the tunnel.
set -euo pipefail

if [[ -e /.flatpak-info ]]; then
  exec flatpak-spawn --host ${OUTSIDE_NET_CONFIG:+"--env=OUTSIDE_NET_CONFIG=${OUTSIDE_NET_CONFIG}"} \
    "$(realpath "$0")" "$@"
fi

self=$(realpath "$0")
cfg=${OUTSIDE_NET_CONFIG:-${HOME}/.config/outside-hotspot}
conf=${cfg}/proton.conf
dev=proton0
table=1820
ssid=outside-test
wifi_net=198.18.42 # outside RFC 1918, so the firewall's private zone never claims the clients
eth_net=198.18.43

die() { echo "$*" >&2; exit 1; }
usage() { die "usage: $0 up [wifi] [eth] | down | status | run CMD..."; }

# First IPv4 entry of a "Key = a, b" line of the WireGuard config.
conf_v4() { grep -m1 -F . < <(sed -n "s/^$1 *= *//p" "$2" | tr ',' '\n' | tr -d ' '); }

root_up() {
  local addr dns
  addr=$(conf_v4 Address "$1")
  dns=$(conf_v4 DNS "$1")
  clear_runtime
  ip link add "${dev}" type wireguard
  wg-quick strip "$1" | wg setconf "${dev}" /dev/stdin
  ip address add "${addr}" dev "${dev}"
  ip link set "${dev}" mtu 1420 up
  # Replies to the clients come in here: forward them, though the main table
  # routes their sources elsewhere.
  sysctl -q net.ipv4.conf."${dev}".forwarding=1 net.ipv4.conf."${dev}".rp_filter=2
  ip route add default dev "${dev}" table "${table}"
  # Sockets bound to the tunnel address ("run") use the tunnel and nothing else.
  ip rule add priority 1825 from "${addr%/*}" lookup "${table}"
  ip rule add priority 1835 from "${addr%/*}" unreachable
  nft -f - <<EOF
table ip outside_net
delete table ip outside_net
table ip outside_net {
  chain prerouting {
    type nat hook prerouting priority dstnat - 5; policy accept;
    ip saddr { ${wifi_net}.0/24, ${eth_net}.0/24 } meta l4proto { tcp, udp } th dport 53 fib daddr type local dnat to ${dns}
  }
  chain forward {
    type filter hook forward priority mangle; policy accept;
    oifname "${dev}" tcp flags syn tcp option maxseg size set rt mtu
  }
}
EOF
}

clear_runtime() {
  ip link del "${dev}" 2>/dev/null || true
  while ip rule del priority 1825 2>/dev/null; do :; done
  while ip rule del priority 1835 2>/dev/null; do :; done
  nft delete table ip outside_net 2>/dev/null || true
}

# Policy rules of a downstream subnet: local traffic stays, the rest takes the
# tunnel, and with the tunnel down it is refused instead of leaking out home.
rules() {
  echo "priority 1810 from $1 to $1 table 254, priority 1820 from $1 table ${table}, priority 1830 from $1 type unreachable"
}

up_wifi() {
  local ifname psk
  ifname=$(nmcli -g DEVICE,TYPE device | awk -F: '$2 == "wifi" { print $1; exit }')
  [[ -n "${ifname}" ]] || die "no Wi-Fi device"
  if [[ ! -s "${cfg}/wifi-psk" ]]; then
    (umask 077; head -c 512 /dev/urandom | LC_ALL=C tr -dc 'a-km-np-z2-9' | cut -c1-16 >"${cfg}/wifi-psk")
  fi
  psk=$(cat "${cfg}/wifi-psk")
  nmcli connection add save no type wifi con-name outside-wifi ifname "${ifname}" autoconnect no \
    ssid "${ssid}" 802-11-wireless.mode ap 802-11-wireless.band bg \
    wifi-sec.key-mgmt wpa-psk wifi-sec.proto rsn wifi-sec.pairwise ccmp wifi-sec.group ccmp \
    wifi-sec.psk "${psk}" \
    ipv4.method shared ipv4.addresses "${wifi_net}".1/24 ipv6.method disabled \
    ipv4.routing-rules "$(rules "${wifi_net}".0/24)" >/dev/null
  nmcli connection up outside-wifi >/dev/null
  echo "Wi-Fi hotspot '${ssid}' is up; password in ${cfg}/wifi-psk"
}

up_eth() {
  local mac
  mac=$(cat "${cfg}/eth-mac")
  # Autoconnect, so plugging a cable in later brings it up too.
  nmcli connection add save no type ethernet con-name outside-eth ethernet.mac-address "${mac}" \
    autoconnect yes connection.autoconnect-priority 100 \
    ipv4.method shared ipv4.addresses "${eth_net}".1/24 ipv6.method disabled \
    ipv4.routing-rules "$(rules "${eth_net}".0/24)" >/dev/null
  if nmcli connection up outside-eth >/dev/null 2>&1; then
    echo "Ethernet (${mac}) is up"
  else
    echo "Ethernet (${mac}) waits for a cable"
  fi
}

delete_profiles() {
  local c
  for c in outside-wifi outside-eth; do
    nmcli connection delete "${c}" >/dev/null 2>&1 || true
  done
}

down() {
  delete_profiles
  if ip link show "${dev}" >/dev/null 2>&1; then
    pkexec "${self}" _root-down
  fi
}

run() {
  local addr dns resolv
  addr=$(ip -4 -o address show dev "${dev}" 2>/dev/null | awk '{ sub("/.*", "", $4); print $4 }')
  [[ -n "${addr}" ]] || die "the tunnel is down: run '$0 up' first"
  dns=$(conf_v4 DNS "${conf}")
  resolv=${XDG_RUNTIME_DIR:?}/outside-net-resolv.conf
  echo "nameserver ${dns}" >"${resolv}"
  # shellcheck disable=SC2016 # the inner sh expands them
  exec pasta --quiet --dns none --config-net -4 -o "${addr}" --no-map-gw -t none -u none -T none -U none -- \
    unshare -m sh -c 'mount --bind "$1" /etc/resolv.conf && shift && exec "$@"' sh "${resolv}" "$@"
}

status() {
  ip -br address show "${dev}" 2>/dev/null || echo "tunnel: down"
  nmcli -f NAME,DEVICE connection show --active | awk 'NR == 1 || /^outside-/'
}

[[ $# -ge 1 ]] || usage
cmd=$1; shift
case ${cmd} in
  up)
    [[ -r "${conf}" ]] || die "no Proton VPN config at ${conf}"
    [[ $# -gt 0 ]] || set -- wifi eth
    for what; do case ${what} in wifi | eth) ;; *) usage ;; esac; done
    case " $* " in *" eth "*) [[ -s "${cfg}/eth-mac" ]] || die "eth: put the adapter's MAC address into ${cfg}/eth-mac" ;; *) ;; esac
    delete_profiles
    pkexec "${self}" _root-up "${conf}"
    for what; do "up_${what}"; done
    ;;
  down) down ;;
  status) status ;;
  run) [[ $# -gt 0 ]] || usage; run "$@" ;;
  _root-up) root_up "$1" ;;
  _root-down) clear_runtime ;;
  *) usage ;;
esac
