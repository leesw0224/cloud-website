#!/usr/bin/env bash
# EC2 서버 안에서 실행한다. 사용법: bash server.sh web|docker|https <도메인>|logs|inside
set -u
cd "$HOME/kit" || exit 1
IMAGE=my-website:1.0 NAME=my-website DOMAIN=${2:-}

run() { printf '\n$ %s\n' "$*"; "$@"; local code=$?; [ $code -eq 0 ] || echo "(종료 코드 $code)"; return $code; }
say() { printf '\n## %s\n' "$*"; }
stop() { echo "[중단] $*"; exit 1; }
header() { echo "# 실행 시각: $(TZ=Asia/Seoul date '+%Y-%m-%d %H:%M:%S KST') / 서버: $(hostname)"; }
code_of() { curl -s -o /dev/null -m 15 -w '%{http_code}' "$@"; }
install_pkg() {
  cloud-init status --wait >/dev/null 2>&1
  printf '\n$ sudo apt-get update && sudo apt-get install -y %s   (마지막 2줄만 표시)\n' "$*"
  { sudo apt-get -o DPkg::Lock::Timeout=300 update &&
    sudo DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get -o DPkg::Lock::Timeout=300 install -y "$@"; } >install.txt 2>&1 ||
    { tail -n 20 install.txt; stop "설치에 실패했습니다."; }
  tail -n 2 install.txt
}
wait_web() { local i; for i in $(seq 20); do [ "$(code_of http://localhost/health)" = 200 ] && return 0; sleep 1; done; return 1; }

web() {
  header
  run grep PRETTY_NAME /etc/os-release
  say "1. 밖으로 나가는 통신 확인 (라우팅이 맞아야 성공)"
  run curl -sS -o /dev/null -m 15 -w 'HTTP %{http_code}\n' https://example.com || stop "인터넷으로 나가지 못합니다."
  say "2. 웹 서버(Nginx) 설치"
  install_pkg nginx
  say "3. 내 웹사이트와 /health 넣기"
  run sudo cp site/index.html /var/www/html/index.html
  run sudo cp nginx/host.conf /etc/nginx/sites-available/default
  run sudo nginx -t || stop "Nginx 설정이 잘못됐습니다."
  run sudo systemctl enable --now nginx
  run sudo systemctl reload nginx
  run systemctl is-active nginx
  say "4. 서버 안에서 확인"
  run curl -sS -I http://localhost
  run curl -sS -i http://localhost/health
  [ "$(code_of http://localhost)" = 200 ] || stop "200이 아닙니다."
  echo; echo "[완료]"
}

start_container() {
  run sudo docker run -d --name $NAME --restart unless-stopped --log-opt max-size=5m "$@" $IMAGE
}

docker_step() {
  header
  say "1. Docker 설치"
  install_pkg docker.io
  run sudo docker --version
  say "2. 이미지 만들기"
  run sudo docker build -q -t $IMAGE . || stop "이미지를 만들지 못했습니다."
  run sudo docker images $IMAGE
  if systemctl is-active -q nginx; then
    say "3. 그냥 실행해 보기 (80번을 이미 Nginx가 쓰고 있어 실패하는 것이 정상)"
    sudo docker rm -f $NAME >/dev/null 2>&1
    start_container -p 80:80 && stop "실패해야 하는데 성공했습니다. 이 화면을 보내 주세요."
    say "4. 원인 확인: 80번을 누가 쓰고 있나"
    run sudo ss -ltnp 'sport = :80'
    say "5. 조치: 서버에 직접 깐 Nginx를 끄고, 다시 켜지지 않게 한다"
    run sudo systemctl disable --now nginx
  fi
  say "6. 컨테이너 실행"
  sudo docker rm -f $NAME >/dev/null 2>&1
  start_container -p 80:80 || stop "컨테이너를 실행하지 못했습니다."
  wait_web || stop "웹사이트가 응답하지 않습니다."
  inside_checks
  echo; echo "[완료]"
}

inside_checks() {
  say "확인: 컨테이너가 Up이고 서버 안에서 200이 나온다"
  run sudo docker ps
  run curl -sS -I http://localhost
  run curl -sS -i http://localhost/health
}

https_step() {
  [[ $DOMAIN =~ ^[a-z0-9.-]+\.[a-z]+$ ]] || stop "도메인을 소문자로 적으세요. 예: pc.ps1 https 내이름.duckdns.org"
  header
  say "1. 도메인이 이 서버를 가리키나"
  local token mine theirs
  token=$(curl -s -m 5 -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 60')
  mine=$(curl -s -m 5 -H "X-aws-ec2-metadata-token: $token" http://169.254.169.254/latest/meta-data/public-ipv4)
  theirs=$(getent ahostsv4 "$DOMAIN" | awk 'NR==1{print $1}')
  echo "서버의 공인 IP: $mine"; echo "$DOMAIN -> ${theirs:-찾지 못함}"
  [ -n "$mine" ] && [ "$mine" = "$theirs" ] || stop "주소가 다릅니다. DuckDNS의 current ip에 $mine 을 넣고 update ip를 누른 뒤 1분 후 다시 실행하세요."
  sudo docker inspect $NAME >/dev/null 2>&1 || stop "먼저 docker 단계를 끝내세요."
  sudo mkdir -p /srv/acme
  local http=(-p 80:80 -v /srv/acme:/srv/acme:ro)
  if ! sudo test -f "/etc/letsencrypt/live/$DOMAIN/fullchain.pem"; then
    say "2. Let's Encrypt 인증서 받기 (80번으로 이 도메인의 주인인지 확인받는다)"
    install_pkg certbot
    sudo docker rm -f $NAME >/dev/null 2>&1
    start_container "${http[@]}" || stop "컨테이너를 실행하지 못했습니다."
    wait_web || stop "웹사이트가 응답하지 않습니다."
    run sudo certbot certonly --webroot -w /srv/acme -d "$DOMAIN" --non-interactive --agree-tos --register-unsafely-without-email \
      --deploy-hook "docker exec $NAME nginx -s reload || true" || stop "인증서를 받지 못했습니다. 이 화면을 보내 주세요. 연달아 다시 시도하지 마세요."
  fi
  say "3. 인증서를 넣고 443번까지 연결해 다시 실행"
  sed "s/__DOMAIN__/$DOMAIN/g" nginx/https.conf > https-ready.conf
  sudo docker rm -f $NAME >/dev/null 2>&1
  start_container "${http[@]}" -p 443:443 -v /etc/letsencrypt:/etc/letsencrypt:ro -v "$PWD/https-ready.conf:/etc/nginx/conf.d/https.conf:ro" || stop "컨테이너를 실행하지 못했습니다."
  wait_web || { sudo docker logs --tail 20 $NAME; stop "웹사이트가 응답하지 않습니다."; }
  say "4. 확인"
  run sudo docker exec $NAME nginx -t
  run curl -sS -I --resolve "$DOMAIN:443:127.0.0.1" "https://$DOMAIN/" || stop "HTTPS 응답이 없습니다."
  run curl -sS -i --resolve "$DOMAIN:443:127.0.0.1" "https://$DOMAIN/health"
  run curl -sS -I --resolve "$DOMAIN:80:127.0.0.1" "http://$DOMAIN/"
  run sudo openssl x509 -in "/etc/letsencrypt/live/$DOMAIN/fullchain.pem" -noout -subject -issuer -dates
  inside_checks
  say "5. 자동 갱신 연습"
  run systemctl is-enabled certbot.timer
  run sudo certbot renew --dry-run
  echo; echo "[완료] https://$DOMAIN"
}

logs() { header; run sudo docker logs --tail 40 $NAME; run df -h /; run free -m; echo; echo "[완료]"; }
inside() { header; inside_checks; run sudo ss -ltnp 'sport = :80'; echo; echo "[완료]"; }

case "${1:-}" in
  web|logs|inside) fn=$1 ;;
  docker|https) fn=$1_step ;;
  *) echo "사용법: bash server.sh web|docker|https <도메인>|logs|inside"; exit 2 ;;
esac
# 접속한 사람(나)의 집 IP를 화면과 로그에서 가린다.
me=${SSH_CLIENT:-255.255.255.255}; me=${me%% *}
"$fn" 2>&1 | sed -u "s/${me//./\\.}/<내 IP>/g" | tee "$HOME/log-$1.txt"
exit "${PIPESTATUS[0]}"
