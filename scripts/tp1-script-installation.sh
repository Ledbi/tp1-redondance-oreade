#!/bin/bash
# TP1 - redondance OreadeTrack. Usage : bash tp1.sh <adm|n1|n2> <base|m1|m2|bonus>
ROLE=$1; STEP=$2
case $ROLE in adm) IP=10;; n1) IP=11;; n2) IP=12;; *) echo "role ?"; exit 1;; esac

base() {
  # clavier francais en console + hote + reseau host-only fixe
  sed -i 's/XKBLAYOUT=.*/XKBLAYOUT="fr"/' /etc/default/keyboard; setupcon -f 2>/dev/null
  hostnamectl set-hostname "$ROLE"
  sed -i '/oreade\|tp-bash/d' /etc/hosts
  cat >> /etc/hosts <<EOF
127.0.1.1 $ROLE
192.168.56.10 adm
192.168.56.11 n1
192.168.56.12 n2
192.168.56.100 www.oreade.lab
EOF
  nmcli con delete hostonly >/dev/null 2>&1
  for c in $(nmcli -t -f NAME,DEVICE con show | awk -F: '$2=="enp0s8"{print $1}'); do nmcli con delete "$c"; done
  nmcli con add type ethernet ifname enp0s8 con-name hostonly ipv4.method manual \
    ipv4.addresses 192.168.56.$IP/24 ipv6.method disabled >/dev/null
  nmcli con up hostonly >/dev/null
  systemctl set-default multi-user.target >/dev/null 2>&1
  apt-get update -qq && apt-get -y -qq install curl
  if [ "$ROLE" = adm ]; then
    mkdir -p /home/oreade
    cat > /home/oreade/watch-vip.sh <<'EOF'
#!/bin/bash
# Sonde la VIP toutes les 0,5 s : heure, code HTTP (000 = echec), noeud qui repond.
VIP=${1:-192.168.56.100}
while true; do
  r=$(curl -s -o /dev/null --max-time 0.4 -w '%{http_code} %header{x-served-by}' "http://$VIP/health")
  echo "$(date +%T.%3N) $r"
  sleep 0.5
done
EOF
    chmod 755 /home/oreade/watch-vip.sh
  fi
  ip -4 -br addr show enp0s8; hostname
}

m1() {
  apt-get -y -qq install nginx
  mkdir -p /var/www/oreade/uploads
  cat > /var/www/oreade/index.html <<EOF
<!doctype html><html lang="fr"><meta charset="utf-8">
<title>OreadeTrack</title>
<h1>OreadeTrack — version 1.0</h1>
<p>Servi par : <strong>$(hostname)</strong></p>
EOF
  cat > /etc/nginx/sites-available/oreade <<'EOF'
server {
  listen 80 default_server;
  server_name _;
  root /var/www/oreade;
  index index.html;
  add_header X-Served-By $hostname always;
  location /health {
    access_log off;
    default_type text/plain;
    return 200 "ok\n";
  }
  location /uploads/ {
    autoindex on;
  }
}
EOF
  rm -f /etc/nginx/sites-enabled/default
  ln -sf /etc/nginx/sites-available/oreade /etc/nginx/sites-enabled/oreade
  nginx -t && systemctl enable --now nginx && systemctl reload nginx
}

m2() {
  apt-get -y -qq install keepalived
  cat > /usr/local/bin/chk_oreade.sh <<'EOF'
#!/bin/bash
# Retourne 0 si le service repond localement, 1 sinon.
curl -sf --max-time 2 -o /dev/null http://127.0.0.1/health
EOF
  chown root:root /usr/local/bin/chk_oreade.sh
  chmod 755 /usr/local/bin/chk_oreade.sh
  /usr/local/bin/chk_oreade.sh; echo "code=$?"
  if [ "$ROLE" = n1 ]; then STATE=MASTER; PRIO=150; else STATE=BACKUP; PRIO=100; fi
  cat > /etc/keepalived/keepalived.conf <<EOF
global_defs {
  enable_script_security
  script_user root
  router_id $ROLE
}

vrrp_script chk_oreade {
  script "/usr/local/bin/chk_oreade.sh"
  interval 2
  timeout 3
  fall 2
  rise 2
  weight -60
}

vrrp_instance VI_OREADE {
  state $STATE
  interface enp0s8
  virtual_router_id 51
  priority $PRIO
  advert_int 1
  authentication {
    auth_type PASS
    auth_pass Oreade26
  }
  virtual_ipaddress {
    192.168.56.100/24 dev enp0s8
  }
  track_script {
    chk_oreade
  }
}
EOF
  systemctl enable --now keepalived; systemctl restart keepalived
  sleep 4; ip -4 -br addr show enp0s8
}

bonus() {
  apt-get -y -qq install nginx
  rm -f /etc/nginx/sites-enabled/default
  cat > /etc/nginx/sites-available/oreade-lb <<'EOF'
upstream oreade_back {
  server 192.168.56.11:80 max_fails=2 fail_timeout=5s;
  server 192.168.56.12:80 max_fails=2 fail_timeout=5s;
}
server {
  listen 8080;
  location / {
    proxy_pass http://oreade_back;
    proxy_set_header Host $host;
    proxy_next_upstream error timeout http_502 http_503;
  }
}
EOF
  ln -sf /etc/nginx/sites-available/oreade-lb /etc/nginx/sites-enabled/oreade-lb
  nginx -t && systemctl enable --now nginx && systemctl reload nginx
  for i in $(seq 1 6); do curl -s http://127.0.0.1:8080/ | grep -o 'Servi par.*'; done
}

$STEP
