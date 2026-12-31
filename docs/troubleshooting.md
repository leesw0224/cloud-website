# 트러블슈팅 보고서

문제마다 **증상 → 가설 → 검증 → 조치 → 결과 → 재발 방지** 순서로 적었다. 출력은 실행할 때 나온 원문이고, 집 IP만 `<내 IP>`로 가렸다.

| 번호 | 문제 | 구분 |
|---|---|---|
| 1 | 밖에서 웹사이트에 접속하면 timeout | 원인 추적을 연습하려고 일부러 재현함 |
| 2 | 컨테이너가 80번 포트를 쓰지 못함 | 충돌할 것을 알고 실행해 확인함 |
| 3 | 배포 직후 `/health`가 한 번 404 | 실습 중 실제로 나타남 |

## 1. 밖에서 웹사이트에 접속하면 timeout

보안 그룹에서 80번 규칙을 빼서 만든 장애다.

**증상** (2027-01-01 01:23:51 KST, 내 PC)

```text
> curl.exe -sS -i --max-time 10 http://43.203.250.76/health
curl: (28) Connection timed out after 10013 milliseconds
(종료 코드 28)
```

**가설**

`connection refused`가 아니라 timeout이다. refused는 서버까지 갔는데 그 포트에서 듣는 프로그램이 없을 때 나온다. timeout은 요청이 중간에 버려져 아무 대답이 없을 때 나온다. 그래서 의심할 곳을 셋으로 나눴다.

1. 서버 안의 웹 서버가 멈췄다.
2. 인터넷으로 나가는 라우팅 경로가 없다.
3. 보안 그룹이 80번을 막는다.

**검증**

| 확인한 것 | 결과 | 판단 |
|---|---|---|
| 서버 안에서 `docker ps`, `curl http://localhost/health` (01:24:04) | 컨테이너 `Up 2 minutes`, `HTTP/1.1 200 OK` | 가설 1은 아니다 |
| 내 PC에서 같은 서버로 SSH 접속 | 접속됨 | 인터넷에서 서버까지 길은 살아 있다. 가설 2는 아니다 |
| 라우팅 테이블 조회 | `0.0.0.0/0` 경로가 있음 | 가설 2는 아니다 |
| 보안 그룹 인바운드 조회 | 22번과 443번만 있고 **80번이 없음** | 가설 3이 맞다 |

```text
$ aws ec2 describe-route-tables --route-table-ids rtb-08de0495d394ebcbc ...
|  Destination |  State  |         Target          |
+--------------+---------+-------------------------+
|  10.0.0.0/16 |  active |  local                  |
|  0.0.0.0/0   |  active |  igw-0452c3b91d25564f7  |

$ aws ec2 describe-security-groups --group-ids sg-07b598e55a270ea1a ...
| From | Protocol  |      Source       | To   |     Why      |
+------+-----------+-------------------+------+--------------+
|  22  |  tcp      |  <내 IP>/32       |  22  |  my-ip-only  |
|  443 |  tcp      |  0.0.0.0/0        |  443 |  https       |
```

**조치**: 80번을 `0.0.0.0/0`에 여는 규칙을 다시 넣었다(`bash cloud.sh fix`).

```text
$ aws ec2 authorize-security-group-ingress --group-id sg-07b598e55a270ea1a --ip-permissions IpProtocol=tcp,FromPort=80,ToPort=80,IpRanges=[{CidrIp=0.0.0.0/0,Description=web}] --query Return --output text
True
```

**결과** (01:25:34 KST, 내 PC에서 같은 명령)

```text
HTTP/1.1 200 OK
Server: nginx
Content-Type: text/plain
Content-Length: 3

OK
```

**재발 방지**

- 보안 그룹 규칙마다 설명(`web`, `https`, `my-ip-only`)을 붙여, 지워도 되는 규칙인지 알 수 있게 했다.
- 규칙을 바꾼 뒤에는 서버 안이 아니라 **밖에서** `/health`를 호출해 확인한다. 이번 장애는 서버 안에서만 보면 정상으로 보인다.

## 2. 컨테이너가 80번 포트를 쓰지 못함

**증상** (2027-01-01 01:21 KST, EC2 서버)

```text
$ sudo docker run -d --name my-website --restart unless-stopped --log-opt max-size=5m -p 80:80 my-website:1.0
docker: Error response from daemon: failed to set up container networking: driver failed programming external connectivity on endpoint my-website (...): failed to bind host port 0.0.0.0:80/tcp: address already in use
(종료 코드 125)
```

**가설**: `address already in use`이므로 서버의 80번을 이미 다른 프로그램이 쓰고 있다. 앞 단계에서 서버에 직접 설치한 Nginx일 것이다.

**검증**

```text
$ sudo ss -ltnp sport = :80
State  Recv-Q Send-Q Local Address:Port Peer Address:PortProcess
LISTEN 0      511          0.0.0.0:80        0.0.0.0:*    users:(("nginx",pid=2034,fd=5),("nginx",pid=2032,fd=5),("nginx",pid=1816,fd=5))
```

**조치**: 서버에 직접 설치한 Nginx를 끄고, 다시 부팅해도 켜지지 않게 했다(`sudo systemctl disable --now nginx`). 그다음 컨테이너를 다시 실행했다.

**결과**: `docker ps`에 `Up`과 `0.0.0.0:80->80/tcp`가 나왔고, 서버 안과 밖에서 모두 `200 OK`를 받았다.

**재발 방지**: 한 포트는 한 프로그램만 쓸 수 있으므로 웹 서버는 컨테이너 하나로만 운영한다. `stop`만 하면 재부팅 뒤 Nginx가 먼저 80번을 차지할 수 있어서 `disable`까지 했다.

## 3. 배포 직후 `/health`가 한 번 404

**증상** (2027-01-01 01:21:01 KST, EC2 서버). Nginx 설정을 바꾸고 다시 읽게 한 직후였다. 같은 때 `/`는 200이었다.

```text
$ curl -sS -i http://localhost/health
HTTP/1.1 404 Not Found
Server: nginx/1.24.0 (Ubuntu)
```

**가설**: 응답의 `Server` 줄에 버전이 보인다. 내 설정에는 버전을 숨기는 `server_tokens off`가 있으니, 이 응답은 내 설정이 아니라 **이전 기본 설정**으로 만들어졌다. `reload`는 새 작업 프로세스를 띄우는 동안 이전 프로세스를 잠시 남겨 두므로, 그 사이에 요청이 들어간 것으로 보인다.

**검증**: 설정을 더 바꾸지 않고 2초 뒤(01:21:03) 밖에서 다시 호출했다. `200 OK`와 `OK`가 나왔고 `Server`는 버전 없는 `nginx`로 바뀌어 있었다. 일시적인 문제라는 것은 확인했지만, 이전 프로세스가 응답하는 순간을 직접 잡지는 못했다.

**조치와 결과**: 설정은 고치지 않았다. 이후 호출은 모두 200이었다.

**재발 방지**: 다시 읽힌 직후 한 번만 확인하지 말고, 200이 나올 때까지 몇 초 동안 다시 확인한다. 컨테이너 배포 단계는 `/health`가 200이 될 때까지 최대 20번 확인한 뒤 넘어간다(`server.sh`의 `wait_web`).
