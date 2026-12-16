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
 grep -Fq "inet $localip/" <<< "$(ip -4 addr show)" || { echo 'Public IP must be assigned locally'; return 1; }
 if ! ip link show "$IF" >/dev/null 2>&1; then ip tunnel add "$IF" mode gre local "$localip" remote "$remoteip" ttl 64; else ip tunnel change "$IF" mode gre local "$localip" remote "$remoteip" ttl 64; fi
 local other=10.253.247.1; [[ $addr != 10.253.247.1 ]] || other=10.253.247.2
 ip addr del "$other/30" dev "$IF" 2>/dev/null || true
 ip addr replace "$addr/30" dev "$IF"; ip link set "$IF" mtu 1476 up
 rule filter INPUT -s "$remoteip" -d "$localip" -p 47 -m comment --comment gm-gre -j ACCEPT
 if [[ $ROLE == source ]]; then sysctl -w net.ipv4.ip_forward=1 >/dev/null; if [[ $ENABLED == 1 ]]; then rules rule; else rules del; fi; fi
}
validip(){ python3 -c 'import ipaddress,sys; ipaddress.IPv4Address(sys.argv[1])' "$1" 2>/dev/null; }
setup(){ [[ ! -e $C ]] || { echo 'Existing configuration: run forward reset first.'; exit 1; }; local r=${1:-}; if [[ -z $r ]]; then read -rp 'Server (1=IRAN, 2=KHAREJ): ' r; fi; case $r in 1|iran) ROLE=source;; 2|kharej) ROLE=destination;; *) return 1;; esac
 if [[ $ROLE == source ]]; then
 read -rp 'IRAN public IPv4 (local/source): ' SRC
 read -rp 'KHAREJ public IPv4 (remote/destination): ' DST
 else
 read -rp 'IRAN public IPv4 (remote/destination): ' SRC
 read -rp 'KHAREJ public IPv4 (local/source): ' DST
 fi
 validip "$SRC" && validip "$DST" && [[ $SRC != "$DST" ]] || { echo 'Invalid IP'; return 1; }
 local localip
 if [[ $ROLE == source ]]; then localip=$SRC; else localip=$DST; fi
 grep -Fq "inet $localip/" <<< "$(ip -4 addr show)" || { echo 'ERROR: Local IP is not assigned to this server. Check IRAN/KHAREJ selection.'; return 1; }
 PORT=0
 if [[ $ROLE == source ]]; then
 read -rp 'Forward port (TCP + UDP): ' PORT
 [[ $PORT =~ ^[0-9]{1,5}$ ]] && ((10#$PORT>=1 && 10#$PORT<=65535)) || { echo 'Invalid port'; return 1; }; PORT=$((10#$PORT)); fi
 umask 077; printf 'ROLE=%s\nSRC=%s\nDST=%s\nPORT=%s\nENABLED=1\n' "$ROLE" "$SRC" "$DST" "$PORT" > "$C"; systemctl enable --now gre-manager.service; msg "${G}Configured.${N}"; }
menu(){
 local Y='\033[1;33m' P='\033[1;35m' choice
 msg "${Y}+========================================================+${N}"
 msg "${B}             GRE FORWARD MANAGER | v3.0${N}"
 msg "${Y}+========================================================+${N}"
 msg "${B}1.${N} IRAN SERVER   | GRE + Port Forward"
 msg "${B}2.${N} KHAREJ SERVER | GRE Tunnel Only"
 msg "${G}3. Enable Forward${N}"
 msg "${R}4. Disable Forward${N}"
 msg "${B}5. Status | Tunnel & Traffic${N}"
 msg "${Y}6. Restart Service${N}"
 msg "${P}7. Reset | Remove Configuration${N}"
 msg "0. Exit"
 msg "${Y}+--------------------------------------------------------+${N}"
 read -rp 'Select option: ' choice
 case $choice in 1|2) setup "$choice";; 3) bash "$0" on;; 4) bash "$0" off;; 5) bash "$0" status;; 6) systemctl restart gre-manager.service;; 7) read -rp 'Remove configuration? [y/N]: ' choice; if [[ $choice == y ]]; then reset; fi;; 0) return 0;; *) echo 'Invalid option'; return 1;; esac
}

reset(){ load; systemctl disable --now gre-manager.service; rules del; if [[ $ROLE == source ]]; then l=$SRC; r=$DST; else l=$DST; r=$SRC; fi; del filter INPUT -s "$r" -d "$l" -p 47 -m comment --comment gm-gre -j ACCEPT; ip tunnel del "$IF" 2>/dev/null || true; rm "$C"; }
case ${1:-menu} in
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
menu) menu;; setup) setup "${2:-}";; iran|kharej) setup "$1";; restore) up;;
on|off) load; [[ $ROLE == source ]] || { echo 'Run on IRAN server'; exit 1; }; if [[ $1 == on ]]; then sed -i 's/^ENABLED=.*/ENABLED=1/' "$C"; else sed -i 's/^ENABLED=.*/ENABLED=0/' "$C"; fi; up; msg "${G}Forward $1${N}";;
status) load; msg "${B}━━ GRE FORWARD MANAGER ━━${N}"; if [[ $ROLE == source ]]; then cat "$C"; else printf "ROLE=%s\nSRC=%s\nDST=%s\n" "$ROLE" "$SRC" "$DST"; fi; ip -br addr show "$IF" || true; iptables -w -t nat -L PREROUTING -nv | grep gm-forward || true;;
reset) reset;;
*) msg "${B}━━ GRE FORWARD MANAGER ━━${N}"; echo 'forward setup | iran | kharej | on | off | status | reset';; esac
