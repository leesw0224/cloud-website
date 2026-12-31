#!/usr/bin/env bash
# AWS CloudShell에서 IAM 사용자로 실행한다.
# 사용법: bash cloud.sh iam|create|show|https-open|break|fix|myip|clean
# Project=cloud-website 태그가 붙은 자원만 다룬다. 집 IP와 계정 번호는 화면과 로그에서 가려진다.
set -u
export AWS_DEFAULT_REGION=ap-northeast-2 AWS_REGION=ap-northeast-2 AWS_PAGER=""
P=cloud-website IPFILE="$HOME/.site-myip"
VPC_CIDR=10.0.0.0/16 SUBNET_CIDR=10.0.1.0/24 AZ=ap-northeast-2a TYPE=t3.micro

run() { printf '\n$ %s\n' "$*"; "$@"; local code=$?; [ $code -eq 0 ] || echo "(종료 코드 $code)"; return $code; }
say() { printf '\n## %s\n' "$*"; }
stop() { echo "[중단] $*"; exit 1; }
header() { echo "# 실행 시각: $(TZ=Asia/Seoul date '+%Y-%m-%d %H:%M:%S KST') / 리전: $AWS_REGION"; }
tags() { echo "ResourceType=$1,Tags=[{Key=Name,Value=$2},{Key=Project,Value=$P}]"; }
# 태그로 찾은 자원의 ID를 출력한다. 없으면 빈 줄, 조회 자체가 실패하면 중단한다.
find_id() {
  local out
  out=$(aws ec2 "$1" --filters "Name=tag:Project,Values=$P" ${3:+"$3"} --query "$2" --output text) || return 1
  [ "$out" = None ] && out=""
  echo "$out"
}
valid_ip() { [[ $1 =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; }

load() {
  VPC=$(find_id describe-vpcs 'Vpcs[].VpcId') &&
  SUB=$(find_id describe-subnets 'Subnets[].SubnetId') &&
  IGW=$(find_id describe-internet-gateways 'InternetGateways[].InternetGatewayId') &&
  RT=$(find_id describe-route-tables 'RouteTables[].RouteTableId') &&
  SG=$(find_id describe-security-groups 'SecurityGroups[].GroupId') &&
  KEY=$(find_id describe-key-pairs 'KeyPairs[].KeyName') &&
  IID=$(find_id describe-instances 'Reservations[].Instances[].InstanceId' "Name=instance-state-name,Values=pending,running,stopping,stopped") ||
  stop "자원을 조회하지 못했습니다. 위 영어 메시지를 보내 주세요."
}
need() { load; [ -n "$SG" ] && [ -n "$IID" ] || stop "먼저 create 를 끝내세요."; }
public_ip() { aws ec2 describe-instances --instance-ids "$IID" --query 'Reservations[0].Instances[0].PublicIpAddress' --output text; }
allow() { run aws ec2 authorize-security-group-ingress --group-id "$SG" --ip-permissions "IpProtocol=tcp,FromPort=$1,ToPort=$1,IpRanges=[{CidrIp=$2,Description=$3}]" --query Return --output text; }
open_count() { aws ec2 describe-security-groups --group-ids "$SG" --query "length(SecurityGroups[0].IpPermissions[?FromPort==\`$1\`])" --output text; }
rules() { run aws ec2 describe-security-groups --group-ids "$SG" --output table \
  --query 'SecurityGroups[0].IpPermissions[].{Protocol:IpProtocol,From:FromPort,To:ToPort,Source:IpRanges[0].CidrIp,Why:IpRanges[0].Description}'; }

iam() {
  header
  say "1. 지금 누구로 일하고 있나 (루트가 아니라 IAM 사용자여야 함)"
  local arn; arn=$(aws sts get-caller-identity --query Arn --output text) || stop "로그인 정보를 읽지 못했습니다."
  run aws sts get-caller-identity --query Arn --output text
  case "$arn" in *:root) stop "루트 계정입니다. practice-user로 로그인하세요." ;; esac
  say "2. 이 사용자에게 붙은 정책"
  run aws iam list-attached-user-policies --user-name "${arn##*/}" --query 'AttachedPolicies[].PolicyName' --output table
  say "3. 되어야 하는 일: 서울 리전의 VPC 조회"
  run aws ec2 describe-vpcs --query 'length(Vpcs)'
  say "4. 막혀야 하는 일 (모두 거부되는 것이 정상)"
  local bad=0
  run aws s3 ls && bad=1
  run aws ec2 describe-vpcs --region us-east-1 --query 'length(Vpcs)' && bad=1
  run aws iam list-users --query 'length(Users)' && bad=1
  echo
  if [ $bad -eq 0 ]; then echo "[완료] 필요한 것만 되고 나머지는 거부됩니다."
  else echo "[확인 필요] 거부되어야 할 일이 성공했습니다. 예전 정책이 남아 있는지 확인하세요."; return 1; fi
}

create() {
  valid_ip "$MYIP" || stop "PC에서 pc.ps1 start 를 실행하고, 복사된 명령을 그대로 붙여 넣으세요."
  [[ $PUBKEY == ssh-* ]] || stop "공개 키가 없습니다. PC에서 복사된 명령을 그대로 붙여 넣으세요."
  header; load
  say "1. VPC: 나만 쓰는 네트워크 울타리"
  [ -n "$VPC" ] || { run aws ec2 create-vpc --cidr-block $VPC_CIDR --tag-specifications "$(tags vpc site-vpc)" --query Vpc.VpcId --output text || stop "VPC를 만들지 못했습니다."; load; }
  run aws ec2 wait vpc-available --vpc-ids "$VPC"
  say "2. Subnet: 울타리 안의 구역. 여기 놓인 서버는 공인 IP를 받게 한다"
  [ -n "$SUB" ] || { run aws ec2 create-subnet --vpc-id "$VPC" --cidr-block $SUBNET_CIDR --availability-zone $AZ --tag-specifications "$(tags subnet site-public-subnet)" --query Subnet.SubnetId --output text || stop "서브넷을 만들지 못했습니다."; load; }
  run aws ec2 modify-subnet-attribute --subnet-id "$SUB" --map-public-ip-on-launch || stop "공인 IP 설정에 실패했습니다."
  say "3. Internet Gateway: 울타리의 대문"
  [ -n "$IGW" ] || { run aws ec2 create-internet-gateway --tag-specifications "$(tags internet-gateway site-igw)" --query InternetGateway.InternetGatewayId --output text || stop "인터넷 게이트웨이를 만들지 못했습니다."; load; }
  if [ "$(aws ec2 describe-internet-gateways --internet-gateway-ids "$IGW" --query 'length(InternetGateways[0].Attachments)' --output text)" = 0 ]; then
    run aws ec2 attach-internet-gateway --internet-gateway-id "$IGW" --vpc-id "$VPC" || stop "대문을 VPC에 붙이지 못했습니다."
  fi
  say "4. Route Table: 바깥(0.0.0.0/0)으로 가는 길은 대문이라고 적은 안내판"
  [ -n "$RT" ] || { run aws ec2 create-route-table --vpc-id "$VPC" --tag-specifications "$(tags route-table site-public-rt)" --query RouteTable.RouteTableId --output text || stop "라우팅 테이블을 만들지 못했습니다."; load; }
  if [ "$(aws ec2 describe-route-tables --route-table-ids "$RT" --query 'length(RouteTables[0].Routes[?DestinationCidrBlock==`0.0.0.0/0`])' --output text)" = 0 ]; then
    run aws ec2 create-route --route-table-id "$RT" --destination-cidr-block 0.0.0.0/0 --gateway-id "$IGW" --output text || stop "라우팅 경로를 넣지 못했습니다."
  fi
  if [ "$(aws ec2 describe-route-tables --route-table-ids "$RT" --query 'length(RouteTables[0].Associations)' --output text)" = 0 ]; then
    run aws ec2 associate-route-table --route-table-id "$RT" --subnet-id "$SUB" --query AssociationId --output text || stop "라우팅 테이블을 서브넷에 연결하지 못했습니다."
  fi
  say "5. Security Group: 서버 앞의 문지기. 80번은 모두, 22번은 내 IP만"
  if [ -z "$SG" ]; then
    run aws ec2 create-security-group --group-name site-sg --description "HTTP for all, SSH for my IP" --vpc-id "$VPC" --tag-specifications "$(tags security-group site-sg)" --query GroupId --output text || stop "보안 그룹을 만들지 못했습니다."
    load
  fi
  [ "$(open_count 80)" != 0 ] || allow 80 0.0.0.0/0 web || stop "80번 규칙을 넣지 못했습니다."
  [ "$(open_count 22)" != 0 ] || allow 22 "$MYIP/32" my-ip-only || stop "22번 규칙을 넣지 못했습니다."
  say "6. 키페어: 비밀 키는 내 PC에만 있고, AWS에는 공개 키만 올린다"
  if [ -z "$KEY" ]; then
    printf '%s\n' "$PUBKEY" > "$HOME/site-key.pub"
    run aws ec2 import-key-pair --key-name site-key --public-key-material "fileb://$HOME/site-key.pub" --tag-specifications "$(tags key-pair site-key)" --query KeyPairId --output text || stop "키페어를 등록하지 못했습니다."
  fi
  say "7. EC2: Ubuntu 24.04, $TYPE, 디스크 8GiB, 추가 요금이 없는 standard 크레딧"
  if [ -z "$IID" ]; then
    local ami
    ami=$(aws ec2 describe-images --owners 099720109477 --filters 'Name=name,Values=ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*' 'Name=state,Values=available' --query 'sort_by(Images,&CreationDate)[-1].ImageId' --output text) || stop "Ubuntu 이미지를 찾지 못했습니다."
    [[ $ami == ami-* ]] || stop "Ubuntu 이미지를 찾지 못했습니다."
    run aws ec2 run-instances --image-id "$ami" --instance-type $TYPE --key-name site-key --subnet-id "$SUB" --security-group-ids "$SG" \
      --block-device-mappings 'DeviceName=/dev/sda1,Ebs={VolumeSize=8,VolumeType=gp3,DeleteOnTermination=true}' \
      --credit-specification CpuCredits=standard --metadata-options HttpTokens=required \
      --tag-specifications "$(tags instance site-server)" "$(tags volume site-disk)" --query 'Instances[0].InstanceId' --output text || stop "서버를 만들지 못했습니다."
    load
  fi
  run aws ec2 wait instance-running --instance-ids "$IID" || stop "서버가 켜지지 않았습니다."
  echo; echo "서버가 준비될 때까지 기다립니다 (2~4분)."
  run aws ec2 wait instance-status-ok --instance-ids "$IID" || stop "상태 검사를 통과하지 못했습니다."
  details
  echo; echo "다음: 내 PC의 PowerShell에 아래 한 줄을 붙여 넣으세요."
  echo "pwsh -ExecutionPolicy Bypass -File \"\$HOME\\Downloads\\cloud-website\\pc.ps1\" web $(public_ip)"
}

details() {
  say "만들어진 자원"
  run aws ec2 describe-vpcs --vpc-ids "$VPC" --output table --query 'Vpcs[].{ID:VpcId,CIDR:CidrBlock,State:State}'
  run aws ec2 describe-subnets --subnet-ids "$SUB" --output table --query 'Subnets[].{ID:SubnetId,CIDR:CidrBlock,Zone:AvailabilityZone,AutoPublicIP:MapPublicIpOnLaunch}'
  run aws ec2 describe-internet-gateways --internet-gateway-ids "$IGW" --output table --query 'InternetGateways[].{ID:InternetGatewayId,VPC:Attachments[0].VpcId,State:Attachments[0].State}'
  run aws ec2 describe-route-tables --route-table-ids "$RT" --output table --query 'RouteTables[0].Routes[].{Destination:DestinationCidrBlock,Target:GatewayId,State:State}'
  run aws ec2 describe-route-tables --route-table-ids "$RT" --output text --query 'RouteTables[0].Associations[].SubnetId'
  rules
  run aws ec2 describe-instances --instance-ids "$IID" --output table --query 'Reservations[].Instances[].{ID:InstanceId,Type:InstanceType,State:State.Name,PublicIP:PublicIpAddress,PrivateIP:PrivateIpAddress}'
  run aws ec2 describe-volumes --filters "Name=attachment.instance-id,Values=$IID" --output table --query 'Volumes[].{ID:VolumeId,GiB:Size,Type:VolumeType,State:State}'
  echo; echo "[완료] 서버 주소: $(public_ip)"
}
show() { header; need; details; }

https-open() { header; need; say "HTTPS용 443번 열기"; allow 443 0.0.0.0/0 https || stop "443번을 열지 못했습니다."; rules; echo "[완료]"; }

break_web() {
  header; need
  say "장애 재현: 80번 규칙을 뺀다 (22번은 그대로)"
  run aws ec2 revoke-security-group-ingress --group-id "$SG" --protocol tcp --port 80 --cidr 0.0.0.0/0 --query Return --output text || stop "규칙을 빼지 못했습니다."
  rules; echo "[완료] 이제 PC에서 pc.ps1 broken 을 실행하세요."
}
fix() {
  header; need
  say "가설 검증: 막힌 곳이 라우팅인가, 보안 그룹인가"
  run aws ec2 describe-route-tables --route-table-ids "$RT" --output table --query 'RouteTables[0].Routes[].{Destination:DestinationCidrBlock,Target:GatewayId,State:State}'
  rules
  say "조치: 80번 규칙을 다시 넣는다"
  allow 80 0.0.0.0/0 web || stop "규칙을 넣지 못했습니다."
  rules; echo "[완료] 이제 PC에서 pc.ps1 fixed 를 실행하세요."
}
myip() {
  valid_ip "$MYIP" || stop "PC에서 pc.ps1 myip 를 실행하고, 복사된 명령을 그대로 붙여 넣으세요."
  header; need
  local old c
  old=$(aws ec2 describe-security-groups --group-ids "$SG" --query 'SecurityGroups[0].IpPermissions[?FromPort==`22`].IpRanges[].CidrIp' --output text)
  for c in $old; do aws ec2 revoke-security-group-ingress --group-id "$SG" --protocol tcp --port 22 --cidr "$c" --query Return --output text; done
  allow 22 "$MYIP/32" my-ip-only || stop "22번 규칙을 바꾸지 못했습니다."
  rules; echo "[완료]"
}

clean() {
  header; load
  local vol="" left=0 answer
  [ -n "$IID" ] && vol=$(aws ec2 describe-volumes --filters "Name=attachment.instance-id,Values=$IID" --query 'Volumes[].VolumeId' --output text)
  echo "삭제할 자원: EC2 [$IID] 디스크 [$vol] 키페어 [$KEY] 보안 그룹 [$SG] 라우팅 [$RT] 대문 [$IGW] 서브넷 [$SUB] VPC [$VPC]"
  echo ">>> 되돌릴 수 없습니다. 삭제하려면 yes 를 입력하고 Enter를 누르세요."
  IFS= read -r answer <"${TTY:-/dev/tty}"; [ "$answer" = yes ] || stop "취소했습니다. 아무것도 삭제하지 않았습니다."
  if [ -n "$IID" ]; then
    say "1. 서버부터 끈다 (서버가 살아 있으면 네트워크를 지울 수 없다)"
    run aws ec2 terminate-instances --instance-ids "$IID" --query 'TerminatingInstances[].CurrentState.Name' --output text || stop "서버를 종료하지 못했습니다."
    run aws ec2 wait instance-terminated --instance-ids "$IID" || stop "서버가 아직 종료되지 않았습니다. 잠시 뒤 다시 실행하세요."
    [ -z "$vol" ] || run aws ec2 wait volume-deleted --volume-ids "$vol"
  fi
  say "2. 키페어와 보안 그룹"
  [ -z "$KEY" ] || run aws ec2 delete-key-pair --key-name "$KEY" --query Return --output text
  [ -z "$SG" ] || run aws ec2 delete-security-group --group-id "$SG" --output text
  say "3. 네트워크: 대문을 떼고 지운 다음 서브넷, 라우팅, VPC"
  if [ -n "$IGW" ]; then
    run aws ec2 detach-internet-gateway --internet-gateway-id "$IGW" --vpc-id "$VPC"
    run aws ec2 delete-internet-gateway --internet-gateway-id "$IGW"
  fi
  local a
  for a in $([ -z "$RT" ] || aws ec2 describe-route-tables --route-table-ids "$RT" --query 'RouteTables[0].Associations[].RouteTableAssociationId' --output text); do
    [ "$a" = None ] || run aws ec2 disassociate-route-table --association-id "$a"
  done
  [ -z "$SUB" ] || run aws ec2 delete-subnet --subnet-id "$SUB"
  [ -z "$RT" ] || run aws ec2 delete-route-table --route-table-id "$RT"
  [ -z "$VPC" ] || run aws ec2 delete-vpc --vpc-id "$VPC"
  say "4. 다시 조회: 서울 리전 전체에 남은 것"
  [ -z "$IID" ] || run aws ec2 describe-instances --instance-ids "$IID" --query 'Reservations[].Instances[].State.Name' --output text
  count() { local n; n=$(aws ec2 "$2" ${4:+--filters "$4"} --query "$3" --output text) || n='조회 실패'; printf '%-28s %s\n' "$1" "$n"; [ "$n" = 0 ] || left=1; }
  count "EC2(종료된 것 제외)" describe-instances 'length(Reservations[].Instances[])' 'Name=instance-state-name,Values=pending,running,stopping,stopped'
  count "EBS 볼륨" describe-volumes 'length(Volumes)'
  count "Elastic IP" describe-addresses 'length(Addresses)'
  count "NAT Gateway" describe-nat-gateways 'length(NatGateways[?State!=`deleted`])'
  count "키페어" describe-key-pairs 'length(KeyPairs)'
  local f="Name=tag:Project,Values=$P"
  count "Internet Gateway(실습용)" describe-internet-gateways 'length(InternetGateways)' "$f"
  count "보안 그룹(실습용)" describe-security-groups 'length(SecurityGroups)' "$f"
  count "라우팅 테이블(실습용)" describe-route-tables 'length(RouteTables)' "$f"
  count "Subnet(실습용)" describe-subnets 'length(Subnets)' "$f"
  count "VPC(실습용)" describe-vpcs 'length(Vpcs)' "$f"
  echo "기본 VPC는 AWS가 처음부터 만들어 둔 것이고 요금이 없어 남겨 둔다."
  if [ $left -eq 0 ]; then rm -f "$HOME/site-key.pub"; echo "[완료] 모두 0입니다."; else echo "[확인 필요] 0이 아닌 항목이 있습니다. bash cloud.sh clean 을 한 번 더 실행하세요."; return 1; fi
}

CMD=${1:-} MYIP=${2:-} PUBKEY=${3:-}
case "$CMD" in
  iam|create|show|https-open|break|fix|myip|clean)
    valid_ip "$MYIP" && echo "$MYIP" > "$IPFILE"
    HIDE=$(cat "$IPFILE" 2>/dev/null || true); HIDE=${HIDE:-255.255.255.255}
    fn=$CMD; [ "$CMD" = break ] && fn=break_web
    "$fn" 2>&1 | sed -u -E "s/${HIDE//./\\.}/<내 IP>/g; s/(:)[0-9]{12}(:)/\1<계정 번호>\2/g" | tee "$HOME/log-$CMD.txt"
    exit "${PIPESTATUS[0]}" ;;
  *) echo "사용법: bash cloud.sh iam|create|show|https-open|break|fix|myip|clean"; exit 2 ;;
esac
