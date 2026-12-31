# 내가 만든 웹사이트를 인터넷에 올려 누구나 쓰게 하기

AWS 서울 리전에 네트워크와 서버를 직접 만들고, 내 웹사이트를 Docker 컨테이너와 HTTPS로 공개한 기록이다. 실습이 끝난 뒤 자원을 모두 삭제했으므로 아래 주소는 지금 열리지 않는다.

![구성도](docs/architecture.png)

| 제출물 | 위치 |
|---|---|
| 아키텍처 다이어그램 | [docs/architecture.png](docs/architecture.png) |
| 외부 접속 증빙 | 아래 [외부 접속 확인](#외부-접속-확인) |
| 트러블슈팅 보고서 | [docs/troubleshooting.md](docs/troubleshooting.md) |
| 리소스 정리 체크리스트 | [docs/cleanup-checklist.md](docs/cleanup-checklist.md) |
| 실행 기록 원문 | [docs/logs/](docs/logs) |

## 만든 것

| 구분 | 이름 | 식별자 | 설정 |
|---|---|---|---|
| VPC | site-vpc | `vpc-0e1684d9b261e7096` | `10.0.0.0/16` |
| Public Subnet | site-public-subnet | `subnet-0f733af1e3c04d487` | `10.0.1.0/24`, ap-northeast-2a, 공인 IP 자동 할당 |
| Internet Gateway | site-igw | `igw-0452c3b91d25564f7` | VPC에 연결 |
| Route Table | site-public-rt | `rtb-08de0495d394ebcbc` | `0.0.0.0/0` → Internet Gateway |
| Security Group | site-sg | `sg-07b598e55a270ea1a` | 아래 표 |
| 키페어 | site-key | `key-09b72ebf47ca76c02` | 비밀 키는 내 PC에만 있고 AWS에는 공개 키만 등록 |
| EC2 | site-server | `i-0470254cf403f3f99` | t3.micro, Ubuntu 24.04 LTS |
| EBS | site-disk | `vol-0844194edcc6f25e4` | gp3 8GiB |

공인 IP는 `43.203.250.76`이었다. Elastic IP, NAT Gateway, 로드 밸런서, RDS는 만들지 않았다.

## 외부 접속 확인

**방식 (B)** `GET http://43.203.250.76/health`를 골랐고, 방식 (A) 브라우저 접속도 함께 확인했다.

2027-01-01 01:21:29 KST, 서버가 아닌 내 PC에서 실행한 결과다.

```text
> curl.exe -sS -i --max-time 10 http://43.203.250.76/health
HTTP/1.1 200 OK
Server: nginx
Date: Thu, 31 Dec 2026 16:21:29 GMT
Content-Type: text/plain
Content-Length: 3
Connection: keep-alive

OK
```

![브라우저에서 http://43.203.250.76 접속](docs/images/site-http.png)

## 요청이 서버까지 가는 길

1. 브라우저가 공인 IP `43.203.250.76`으로 요청을 보낸다. 이 주소가 없으면 밖에서 서버를 부를 방법이 없다.
2. 요청이 **Internet Gateway**에 도착한다. VPC와 인터넷을 잇는 대문이다.
3. 요청이 **Subnet** 안의 서버로 간다. 서브넷의 **Route Table**에 `0.0.0.0/0 → Internet Gateway`가 있어야 응답이 나갈 길을 찾는다. 이 줄이 있어서 퍼블릭 서브넷이다.
4. **Security Group**이 포트와 출발지를 보고 들여보낼지 정한다.
5. EC2의 80번 포트에 연결된 컨테이너의 Nginx가 응답한다.

네 가지(공인 IP, Internet Gateway, 라우팅 경로, 보안 그룹)와 실행 중인 웹 서버 가운데 하나라도 빠지면 접속할 수 없다.

## 접근 제어

| 포트 | 허용한 곳 | 이유 |
|---|---|---|
| 80 | `0.0.0.0/0` | 누구나 웹사이트를 본다. 인증서 발급 확인에도 쓴다 |
| 443 | `0.0.0.0/0` | HTTPS |
| 22 | 내 IP `/32` 하나 | 서버 관리는 나만 한다 |

전체 포트(0-65535)를 여는 규칙은 만들지 않았다.

### SSH와 DB를 `0.0.0.0/0`으로 열면 안 되는 이유

`0.0.0.0/0`은 인터넷의 모든 주소를 뜻한다. 웹(80, 443)은 누구나 보라고 여는 것이라 괜찮지만, SSH와 DB는 관리자나 내 서버만 쓰는 통로라 모두에게 열 이유가 없다.

| 대상 | 모두에게 열면 생기는 위험 | 안전한 방법 |
|---|---|---|
| SSH (22) | 자동 프로그램이 인터넷 전체를 훑으며 비밀번호와 키를 계속 시도한다. 키가 새거나 SSH 프로그램에 취약점이 있으면 서버 전체를 빼앗긴다 | 내 IP `/32`만 허용하고 키로만 로그인한다. IP가 자주 바뀌면 22번을 아예 닫고 AWS Systems Manager Session Manager로 접속한다 |
| DB (MySQL 3306, PostgreSQL 5432) | 비밀번호 대입 공격과 취약점 공격을 직접 받는다. 뚫리면 사용자 정보가 유출되거나 데이터가 지워진다 | DB를 인터넷 경로가 없는 프라이빗 서브넷에 두고 공인 IP를 주지 않는다. DB 보안 그룹은 **웹 서버의 보안 그룹**에서 오는 통신만 허용한다 |

출발지를 좁혀 두면 키나 비밀번호가 새더라도 다른 곳에서는 연결 자체가 되지 않아 방어선이 하나 더 생긴다. 이번 실습에서는 SSH를 내 IP 하나로 제한했고, DB는 만들지 않아 DB 포트를 연 규칙도 없다.

### IAM 최소 권한

작업은 IAM 사용자 `practice-user`로 했다. 루트는 이 사용자의 정책과 비밀번호를 바꿀 때만 썼다. 미리 붙어 있던 `AmazonEC2FullAccess`를 떼고, 직접 쓴 [`cloud-website-minimum`](docs/iam-policy.json)으로 바꿨다. 관리자 권한은 없다.

| 정책이 허용하는 것 | 제한 |
|---|---|
| EC2와 네트워크 조회 | 서울 리전만 |
| VPC, 서브넷, 게이트웨이, 라우팅, 보안 그룹, 키페어 만들고 지우기 | 서울 리전만 |
| 서버 만들기 | t2.micro 또는 t3.micro, 디스크 10GiB 이하 |
| 서버 삭제 | `Project=cloud-website` 태그가 있는 서버만 |

함께 남긴 `AWSCloudShellFullAccess`는 명령을 실행하는 CloudShell을 열기 위한 것이다.

정책이 실제로 막는지도 확인했다. S3 목록, 다른 리전(us-east-1)의 VPC 조회, IAM 사용자 목록이 모두 거부됐다.

```text
$ aws s3 ls
aws: [ERROR]: An error occurred (AccessDenied) when calling the ListBuckets operation: User: arn:aws:iam::<계정 번호>:user/practice-user is not authorized to perform: s3:ListAllMyBuckets because no identity-based policy allows the s3:ListAllMyBuckets action
```

![practice-user에 붙은 정책](docs/images/iam-policies.png)

**보안 그룹과 IAM의 차이**: 보안 그룹은 서버로 들어오는 **네트워크 통신**을 포트와 출발지로 거른다. IAM은 AWS에 내리는 **명령**을 누가 할 수 있는지 정한다. 웹사이트 방문자는 IAM과 상관이 없고, 보안 그룹을 고칠 수 있는 사람은 IAM이 정한다.

## 보너스 1: HTTPS

- 도메인: DuckDNS 무료 서브도메인 `suwon-site.duckdns.org` → `43.203.250.76`
- 인증서: Let's Encrypt. certbot의 webroot 방식으로 80번 포트를 통해 도메인 주인임을 확인받았다.
- 인증서는 컨테이너에 읽기 전용으로 연결했고, 도메인으로 온 HTTP 요청은 HTTPS로 보낸다.
- 유효 기간은 2027-03-31까지이고, 자동 갱신 연습(`certbot renew --dry-run`)도 성공했다.

2027-01-01 01:37:50 KST, 내 PC에서 실행한 결과다([원문](docs/logs/pc-https.txt)).

```text
> curl.exe -sS -i --max-time 10 https://suwon-site.duckdns.org/health
HTTP/1.1 200 OK
...
OK

> curl.exe -sS -I --max-time 10 http://suwon-site.duckdns.org/
HTTP/1.1 301 Moved Permanently
Location: https://suwon-site.duckdns.org/
```

![https://suwon-site.duckdns.org 접속](docs/images/site-https.png)

## 보너스 2: Docker

| 항목 | 내용 |
|---|---|
| 이미지 | `my-website:1.0`. 공개 이미지 `nginx:stable-alpine`에 내 페이지와 설정을 넣어 [Dockerfile](Dockerfile)로 직접 만듦 |
| 실행 | `docker run -d --name my-website --restart unless-stopped --log-opt max-size=5m -p 80:80 my-website:1.0` |
| 포트 매핑 | 서버 80 → 컨테이너 80. HTTPS를 적용한 뒤 443 → 443 추가 |
| 없는 주소 | [404.html](site/404.html) 안내 페이지를 404 코드와 함께 보여 줌. AWS 자원을 삭제한 뒤 추가해 로컬 Docker에서만 확인 |

`-d`는 뒤에서 계속 실행, `--restart unless-stopped`는 서버가 다시 켜져도 자동 실행이라는 뜻이다. 서버 안에서 `curl http://localhost`가 200을, 밖에서 `/health`가 200을 돌려줬다.

![docker ps 결과](docs/images/docker-ps.png)

## 서버를 2대로 늘린다면

이번에는 서버 1대로 끝냈고, 아래는 만들지 않은 확장 계획이다.

**지금 구조의 병목**

- 모든 요청을 t3.micro 1대가 받는다. 접속이 몰리면 이 서버의 CPU, 메모리, 네트워크가 한계가 된다.
- 서버나 가용 영역(ap-northeast-2a)에 문제가 생기면 사이트 전체가 멈춘다(단일 장애점).
- 서버만 2대로 늘려도 해결되지 않는다. 공인 IP가 2개가 되고 도메인이 한 서버만 가리키면, 요청이 계속 그 서버로만 몰린다.

**ALB(Application Load Balancer)를 추가하면**

```text
사용자 → ALB (80, 443) ─┬→ EC2 1번 (ap-northeast-2a)
                        └→ EC2 2번 (ap-northeast-2c)
```

| ALB의 역할 | 설명 |
|---|---|
| 주소 하나로 받기 | 사용자는 ALB 주소만 알면 되고, 뒤의 서버가 바뀌어도 주소는 그대로다 |
| 요청 나누기 | 들어온 요청을 두 서버에 나눠 보내 한 대에 몰리지 않게 한다 |
| 상태 확인 | `/health`를 주기적으로 불러, 응답하지 않는 서버에는 요청을 보내지 않는다 |
| HTTPS 처리 | 인증서를 ALB 한 곳에 두어 서버마다 발급하고 갱신하지 않아도 된다 |

**함께 바꿀 것**

1. 다른 가용 영역에 서브넷을 하나 더 만든다. ALB에는 서로 다른 가용 영역의 서브넷이 2개 이상 필요하다.
2. ALB 보안 그룹은 80, 443을 모두에게 열고, EC2 보안 그룹의 80은 **ALB 보안 그룹**에서 오는 것만 허용한다.
3. 로그인 정보나 업로드 파일이 있는 서비스라면 서버 안에 두지 않고 공용 저장소(DB, S3 등)로 옮긴다. 그래야 어느 서버로 가도 같은 결과가 나온다. 이 사이트는 정적 페이지라 두 서버에 같은 이미지를 실행하면 된다.

서버를 늘린 다음의 병목은 두 서버가 함께 쓰는 DB가 되기 쉽다. ALB는 켜 둔 시간만큼 요금이 나오므로 방문자가 적은 이번 실습에는 넣지 않았다.

## 실행에 쓴 파일

| 파일 | 실행한 곳 | 하는 일 |
|---|---|---|
| `cloud.sh` | AWS CloudShell | 권한 확인, 자원 생성, 장애 재현과 복구, 삭제 |
| `pc.ps1` | 내 PC(Windows) | 키 생성, SSH로 서버 작업 실행, 외부 접속 확인 |
| `server.sh` | EC2 서버 | Nginx와 Docker 설치, 컨테이너 실행, 인증서 발급 |

스크립트와 문서는 AI의 도움을 받아 작성했고, 콘솔 작업 일부도 AI가 내 화면에서 대신 실행했다. 기록의 출력은 내 AWS 계정과 PC에서 실제로 나온 원문이다. 비밀 키, 비밀번호, 집 IP는 저장소에 없다.
