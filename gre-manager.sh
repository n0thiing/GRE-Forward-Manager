#!/usr/bin/env bash
set -Eeuo pipefail
C=/etc/gre-manager.conf
IF=gmgre0
G='\033[1;32m'; B='\033[1;36m'; R='\033[1;31m'; N='\033[0m'
msg(){ printf '%b\n' "$*"; }
[[ $EUID == 0 ]] || exec sudo bash "$0" "$@"
load(){ [[ -f $C ]] || { msg "${R}Run forward setup first.${N}"; exit 1; }; source "$C"; }
rule(){ local t=$1 c=$2; shift 2; iptables -w -t "$t" -C "$c" "$@" 2>/dev/null || iptables -w -t "$t" -I "$c" 1 "$@"; }
del(){ local t=$1 c=$2; shift 2; while iptables -w -t "$t" -C "$c" "$@" 2>/dev/null; do iptables -w -t "$t" -D "$c" "$@"; done; }
rules(){ local fn=$1 p; [[ $ROLE == source ]] || return 0; for p in tcp udp; do
 "$fn" nat PREROUTING -d "$SRC" -p "$p" --dport "$PORT" -m comment --comment gm-forward -j DNAT --to-destination "10.253.247.2:$PORT"
 "$fn" nat POSTROUTING -o "$IF" -d 10.253.247.2 -p "$p" --dport "$PORT" -m conntrack --ctstate DNAT -m comment --comment gm-forward -j SNAT --to-source 10.253.247.1
 "$fn" filter FORWARD -o "$IF" -d 10.253.247.2 -p "$p" --dport "$PORT" -m conntrack --ctstate NEW,ESTABLISHED,RELATED -m comment --comment gm-forward -j ACCEPT
 done
 "$fn" filter FORWARD -i "$IF" -s 10.253.247.2 -m conntrack --ctstate ESTABLISHED,RELATED -m comment --comment gm-forward -j ACCEPT
}
up(){ load; local localip remoteip addr; if [[ $ROLE == source ]]; then localip=$SRC; remoteip=$DST; addr=10.253.247.1; else localip=$DST; remoteip=$SRC; addr=10.253.247.2; fi
 ip -4 addr show | grep -Fq "inet $localip/" || { echo 'Public IP must be assigned locally'; return 1; }
 if ! ip link show "$IF" >/dev/null 2>&1; then ip tunnel add "$IF" mode gre local "$localip" remote "$remoteip" ttl 64; fi
 ip addr replace "$addr/30" dev "$IF"; ip link set "$IF" mtu 1476 up
 rule filter INPUT -s "$remoteip" -d "$localip" -p 47 -m comment --comment gm-gre -j ACCEPT
 if [[ $ROLE == source ]]; then sysctl -w net.ipv4.ip_forward=1 >/dev/null; if [[ $ENABLED == 1 ]]; then rules rule; else rules del; fi; else
 for p in tcp udp; do rule filter INPUT -i "$IF" -s 10.253.247.1 -d 10.253.247.2 -p "$p" --dport "$PORT" -m comment --comment gm-service -j ACCEPT; done; fi
}
validip(){ python3 -c 'import ipaddress,sys; ipaddress.IPv4Address(sys.argv[1])' "$1" 2>/dev/null; }
setup(){ [[ ! -e $C ]] || { echo 'Existing configuration: run forward reset first.'; exit 1; }; read -rp 'Role (1=source, 2=destination): ' r; case $r in 1) ROLE=source;; 2) ROLE=destination;; *) exit 1;; esac
 read -rp 'Source public IPv4: ' SRC; read -rp 'Destination public IPv4: ' DST; read -rp 'Port: ' PORT
 validip "$SRC" && validip "$DST" && [[ $SRC != "$DST" && $PORT =~ ^[0-9]{1,5}$ ]] && ((10#$PORT>=1 && 10#$PORT<=65535)) || { echo 'Invalid input'; exit 1; }; PORT=$((10#$PORT)); umask 077; printf 'ROLE=%s\nSRC=%s\nDST=%s\nPORT=%s\nENABLED=1\n' "$ROLE" "$SRC" "$DST" "$PORT" > "$C"; systemctl enable --now gre-manager.service; msg "${G}Configured.${N}"; }
reset(){ load; systemctl disable --now gre-manager.service; rules del; if [[ $ROLE == source ]]; then l=$SRC; r=$DST; else l=$DST; r=$SRC; for p in tcp udp; do del filter INPUT -i "$IF" -s 10.253.247.1 -d 10.253.247.2 -p "$p" --dport "$PORT" -m comment --comment gm-service -j ACCEPT; done; fi; del filter INPUT -s "$r" -d "$l" -p 47 -m comment --comment gm-gre -j ACCEPT; ip tunnel del "$IF" 2>/dev/null || true; rm "$C"; }
case ${1:-help} in
install) install -m 755 "$0" /usr/local/bin/forward; cat > /etc/systemd/system/gre-manager.service <<'UNIT'
[Unit]
Description=GRE Tunnel and Forward Manager
Wants=network-online.target
After=network-online.target netfilter-persistent.service ufw.service
StartLimitIntervalSec=0
[Service]
Type=oneshot
ExecStart=/usr/local/bin/forward restore
RemainAfterExit=yes
Restart=on-failure
RestartSec=10
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload; msg "${G}Installed. Run forward setup.${N}";;
setup) setup;; restore) up;;
on|off) load; [[ $ROLE == source ]] || { echo 'Run on source server'; exit 1; }; if [[ $1 == on ]]; then sed -i 's/^ENABLED=.*/ENABLED=1/' "$C"; else sed -i 's/^ENABLED=.*/ENABLED=0/' "$C"; fi; up; msg "${G}Forward $1${N}";;
status) load; msg "${B}━━ GRE FORWARD MANAGER ━━${N}"; cat "$C"; ip -br addr show "$IF" || true; iptables -w -t nat -L PREROUTING -nv | grep gm-forward || true;;
reset) reset;;
*) msg "${B}━━ GRE FORWARD MANAGER ━━${N}"; echo 'forward setup | on | off | status | reset';; esac
