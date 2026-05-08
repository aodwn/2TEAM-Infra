# HAProxy + Ingress 운영 가이드

## 1. 아키텍처 개요

```
Internet
   │
   │  DNS: core-flow.site → 18.177.73.235 (Route53 A record)
   ↓
┌──────────────────────────────────────────────────────┐
│  proxy-01 (10.0.1.78, public subnet, EIP 18.177.73.235) │
│  HAProxy                                               │
│   - :80  → 301 redirect → :443                         │
│   - :443 → SSL 종단 (Let's Encrypt DNS-01)             │
│   - backend: ingress-nginx NodePort(31080)             │
└──────────────────────────────────────────────────────┘
   │
   │  HTTP (plain, inside VPC)
   ↓
┌──────────────────────────────────────────────────────┐
│  ingress-nginx-controller (NodePort 31080)             │
│  배치: app-01(10.0.10.232), app-02(10.0.11.115)        │
│  use-forwarded-headers=true (HAProxy의 X-Forwarded-*)  │
└──────────────────────────────────────────────────────┘
   │
   ├─ Host: core-flow.site, path: /      → prod/frontend-svc:80
   ├─ Host: core-flow.site, path: /api   → prod/hometax-be:8080
   └─ Host: core-flow.site, path: /admin → monitoring/monitoring-stack-grafana:80
      (whitelist: 팀 IP만 허용)
```

### 주요 구성 요소 요약

| 구성 요소 | 위치 | 역할 |
|---|---|---|
| Route53 Hosted Zone | AWS Global | `core-flow.site` 도메인 관리, DNS-01 challenge 대상 |
| HAProxy | proxy-01 | TLS 종단, 80→443 리다이렉트, L7 포워딩 |
| Let's Encrypt | 외부 | 90일 인증서 자동 발급/갱신 |
| ingress-nginx-controller | app-01, app-02 (monitoring-01 제외) | Host + Path 기반 라우팅 |
| prod namespace | app-01/02 | hometax FE/BE 워크로드 |
| monitoring namespace | monitoring-01 | Grafana, Prometheus, Loki |

---

## 2. 최초 구성 (One-time Setup)

### 2-1. 선행 조건
- Route53 Hosted Zone `core-flow.site` 생성 완료
- Gabia → Route53 NS 4개 위임 완료
- A 레코드: `core-flow.site → 18.177.73.235`
- proxy-01 EC2에 Route53 DNS-01 challenge용 IAM Role 부착
  - 수동 수행 Step: [docs/terraform-iam-request.md](./terraform-iam-request.md) 참조
  - Role 이름: `ec2-proxy-route53-role`
  - 정책: `route53:ListHostedZones`, `route53:GetChange`, `route53:ChangeResourceRecordSets`, `route53:ListResourceRecordSets` (hostedzone `Z09820660230ZTW2W1CRL` 한정)

### 2-2. Ansible playbook 실행
```bash
# automation-01 에서
cd ~/2TEAM-Infra
git checkout develop && git pull
ansible-playbook -i ansible/inventory/hosts.ini ansible/13_install-haproxy.yml
```

처리되는 작업:
1. HAProxy + certbot + python3-certbot-dns-route53 설치
2. `/etc/haproxy/certs/` 디렉토리 생성 (mode 700)
3. Let's Encrypt DNS-01 인증서 발급 (최초 1회, 이후엔 skip)
4. `fullchain.pem + privkey.pem → /etc/haproxy/certs/core-flow.site.pem` 결합
5. 갱신 hook 배치: `/etc/letsencrypt/renewal-hooks/deploy/haproxy.sh`
6. `/etc/haproxy/haproxy.cfg` 배치 + 문법 검사
7. systemd `haproxy` enable + start + reload

### 2-3. ingress-nginx 배포
```bash
kubectl apply -f k8s/argocd/ingress-apps.yaml
# ArgoCD UI에서 ingress-nginx Application Sync 확인
kubectl get pods -n ingress-nginx
kubectl get svc -n ingress-nginx ingress-nginx-controller
# 포트 확인: 31080(http), 31443(https)
```

---

## 3. 인증서 갱신

### 자동 갱신
certbot 패키지는 설치 시 systemd timer(`certbot.timer`)가 자동 활성화됩니다.

```bash
systemctl list-timers certbot.timer
# 하루 2회 실행, 만료 30일 전부터 갱신 시도
```

갱신 성공 시 `/etc/letsencrypt/renewal-hooks/deploy/haproxy.sh`가 자동 호출되어:
1. 새 fullchain + privkey를 결합해 PEM 재생성
2. `haproxy -c` 로 설정 문법 검사
3. `systemctl reload haproxy` (zero-downtime)

### 수동 갱신 (디버깅용)
```bash
# 드라이런 (실제 갱신 없이 전체 플로우 테스트)
sudo certbot renew --dry-run

# 강제 갱신 (만료 30일 전이 아니어도 실행)
sudo certbot renew --force-renewal

# 특정 도메인만 재발급
sudo certbot certonly --dns-route53 --force-renewal -d core-flow.site
```

### 갱신 확인
```bash
sudo certbot certificates
# Certificate Name: core-flow.site
#   Serial Number: ...
#   Expiry Date: YYYY-MM-DD ... (VALID: 89 days)
openssl x509 -in /etc/haproxy/certs/core-flow.site.pem -noout -dates
```

---

## 4. 상태 점검 명령

### HAProxy
```bash
# 서비스 상태
systemctl status haproxy

# 리스너 확인 (80, 443, 127.0.0.1:8404)
sudo ss -tlnp | grep haproxy

# 설정 문법 검사
sudo haproxy -c -f /etc/haproxy/haproxy.cfg

# 로그 (syslog)
sudo journalctl -u haproxy -f
sudo tail -f /var/log/haproxy.log  # rsyslog 설정된 경우

# Stats 페이지 (proxy-01 로컬에서만)
curl http://127.0.0.1:8404/stats
```

### Ingress-Nginx
```bash
# Pod 상태 (2 replica, app-01/02 분산)
kubectl get pods -n ingress-nginx -o wide

# Service (NodePort 31080/31443)
kubectl get svc -n ingress-nginx ingress-nginx-controller

# 컨트롤러 로그
kubectl logs -n ingress-nginx -l app.kubernetes.io/component=controller -f

# 등록된 Ingress 전수 조회
kubectl get ingress -A
```

### End-to-End 검증
```bash
# DNS
dig +short core-flow.site  # → 18.177.73.235

# TLS
openssl s_client -connect core-flow.site:443 -servername core-flow.site </dev/null 2>/dev/null \
  | openssl x509 -noout -subject -issuer -dates

# 80 → 443 리다이렉트
curl -I http://core-flow.site/  # → 301, Location: https://...

# 프론트엔드 (공개)
curl -I https://core-flow.site/       # → 200

# 백엔드 (공개)
curl https://core-flow.site/api/v1/<실제 엔드포인트>

# Admin (whitelist 허용 IP)
curl -I https://core-flow.site/admin/  # → 200 또는 Grafana 로그인 리다이렉트

# Admin (whitelist 밖 IP)
curl -I https://core-flow.site/admin/  # → 403
```

---

## 5. IP Whitelist 관리 (/admin 접근 제어)

### 현재 whitelist 파일
`k8s/monitoring/custom/grafana-ingress.yaml`의 annotation:

```yaml
nginx.ingress.kubernetes.io/whitelist-source-range: "<CIDR_1>,<CIDR_2>,..."
```

### 추가/변경 절차
1. 해당 annotation을 편집 (콤마 구분, 공백 없음)
   ```yaml
   whitelist-source-range: "121.135.xx.xx/32,211.34.xx.xx/32"
   ```
2. 커밋 + push
3. ArgoCD `monitoring-custom` Application이 develop 브랜치를 watch하므로 자동 sync
4. 수동 강제: `kubectl apply -f k8s/monitoring/custom/grafana-ingress.yaml`

### 동작 원리
- HAProxy가 클라이언트 IP를 `X-Forwarded-For` / `X-Real-IP` 헤더로 ingress-nginx에 전달
- ingress-nginx의 `use-forwarded-headers: "true"` 설정 (`k8s/ingress-nginx/values.yaml`)으로 헤더 신뢰
- `proxy-real-ip-cidr`에 HAProxy 사설 IP 대역(`10.0.1.0/24,10.0.3.0/24`) 등록 → 이 대역에서 오는 X-Forwarded-For 만 신뢰
- 최종적으로 `whitelist-source-range` annotation이 원본 클라이언트 IP를 매칭

### 본인 IP 확인
```bash
curl -s ifconfig.me
curl -s https://api.ipify.org
```

---

## 6. 트러블슈팅

### 6-1. `curl https://core-flow.site/` → 연결 실패

**증상**: `Could not resolve host` 또는 `Connection refused`

**확인**:
```bash
dig +short core-flow.site                    # DNS 해석 OK?
dig +short NS core-flow.site                  # Route53 NS 반환 확인
dig @8.8.8.8 core-flow.site                   # 공용 DNS에서도 보이는지
nc -zv 18.177.73.235 443                      # TCP 도달 가능?
```

**원인 후보**:
- Gabia NS가 Route53으로 위임되지 않음 → Gabia → 도메인 관리 → 네임서버 재설정
- Route53에 A 레코드 없음
- proxy-01 Security Group에 80/443 인바운드 없음
- HAProxy 프로세스 죽어 있음 → `systemctl status haproxy`

### 6-2. TLS 인증서 오류 / 만료

**증상**: `curl: (60) SSL certificate problem` 또는 브라우저 NET::ERR_CERT_DATE_INVALID

**확인**:
```bash
sudo certbot certificates  # 만료일 확인
openssl x509 -in /etc/haproxy/certs/core-flow.site.pem -noout -dates
sudo journalctl -u certbot.timer -n 100
```

**복구**:
```bash
# 수동 재발급
sudo certbot renew --force-renewal
# HAProxy에 즉시 반영
sudo /etc/letsencrypt/renewal-hooks/deploy/haproxy.sh
```

### 6-3. `502 Bad Gateway`

**증상**: HAProxy까지는 왔으나 backend(ingress-nginx)로 못 갔음

**확인**:
```bash
# proxy-01에서 HAProxy 상태 페이지
curl http://127.0.0.1:8404/stats  # backend 컬럼에서 DOWN 상태 확인

# worker 노드 NodePort 직접 타격 (proxy-01에서)
curl -I http://10.0.10.232:31080  # app-01
curl -I http://10.0.11.115:31080  # app-02

# ingress-nginx pod 상태
kubectl get pods -n ingress-nginx
kubectl describe pod <pod-name> -n ingress-nginx
```

**원인 후보**:
- ingress-nginx-controller pod 미배포/크래시 → ArgoCD sync 확인
- NodePort가 다름 (values 변경됐는지)
- worker-01/02에서 31080 포트가 닫혀있음 (kube-proxy 이슈) → kubelet 로그 확인

### 6-4. `504 Gateway Timeout`

**증상**: backend까지는 갔으나 응답이 늦음

**확인**:
```bash
# hometax backend 파드
kubectl logs -n prod -l app=backend --tail=100
kubectl describe pod -n prod -l app=backend
kubectl get hpa -n prod  # 오토스케일 상태

# DB 커넥션 포화?
kubectl exec -n prod -it <backend-pod> -- /bin/sh
# actuator/health 등으로 DB 상태 체크
```

**원인 후보**:
- PostgreSQL 커넥션 풀 고갈
- 백엔드 처리 지연 (slow query 등)
- `timeout server` 값이 너무 낮음 → `haproxy.cfg.j2`의 `timeout server 60s` 증가

### 6-5. `/admin` → 403 Forbidden (의도치 않음)

**증상**: whitelist에 있는 IP인데 403

**확인**:
```bash
# 현재 Ingress 의 실제 annotation
kubectl get ingress grafana-admin-ingress -n monitoring -o yaml \
  | grep whitelist-source-range

# ingress-nginx 컨트롤러 로그 (403 떨어진 시점)
kubectl logs -n ingress-nginx -l app.kubernetes.io/component=controller --tail=50 | grep 403

# 내 IP가 어떻게 들어오는지 확인
curl -s https://core-flow.site/admin/ -H "X-Debug: 1"
```

**원인 후보**:
- whitelist 문법 오류 (공백 포함, IP 범위 잘못됨)
- `use-forwarded-headers` / `proxy-real-ip-cidr` 설정 누락 → ingress가 HAProxy IP를 보고 있음
- 본인 IP가 최근에 변경됨 (ISP DHCP) → `curl ifconfig.me` 로 확인

### 6-6. `/admin` → 404 (Grafana까지 갔으나 서브패스 오동작)

**증상**: 접근 되는데 Grafana 자체가 404 리턴

**원인**: `grafana.grafana.ini.server.serve_from_sub_path: true` 미적용 또는 `root_url` 누락

**확인**:
```bash
kubectl exec -n monitoring <grafana-pod> -- cat /etc/grafana/grafana.ini | grep -A3 '^\[server\]'
# [server]
# domain = core-flow.site
# root_url = https://core-flow.site/admin
# serve_from_sub_path = true
```

**복구**: `k8s/monitoring/values.yaml`의 grafana.grafana.ini.server 섹션 확인 후 ArgoCD sync.

---

## 7. 페일오버 (수동)

현재 HA는 proxy-01 단일 노드. proxy-02는 standby(HAProxy 미설치). 장애 시 **수동 EIP 재연결** 방식으로 페일오버.

### 수동 페일오버 절차
```bash
# 1. EIP Allocation ID 확인
aws ec2 describe-addresses --filters "Name=public-ip,Values=18.177.73.235"
# → AllocationId: eipalloc-xxxxx

# 2. 현재 association ID 확인
aws ec2 describe-addresses --filters "Name=public-ip,Values=18.177.73.235" \
  --query 'Addresses[0].AssociationId'

# 3. proxy-01에서 분리
aws ec2 disassociate-address --association-id eipassoc-xxxxx

# 4. proxy-02 인스턴스 ID 확인
aws ec2 describe-instances --filters "Name=tag:Name,Values=proxy-02" \
  --query 'Reservations[0].Instances[0].InstanceId'

# 5. proxy-02에 HAProxy 설치 (동일 playbook, --limit 로 대상 변경)
# 주의: 먼저 13_install-haproxy.yml 의 hosts 를 proxy-02로 수정하거나
# proxy 그룹 전체로 바꾼 뒤 실행
ansible-playbook -i inventory/hosts.ini 13_install-haproxy.yml --limit proxy-02

# 6. EIP를 proxy-02에 재연결
aws ec2 associate-address --instance-id i-xxxxx --allocation-id eipalloc-xxxxx
```

### 자동 페일오버는 후속 PR에서
자동화 (Keepalived 대체: Lambda 헬스체크 + EIP 자동 재연결)는 `feat/haproxy-ha` PR에서 진행 예정.

---

## 8. 관련 파일

| 파일 | 역할 |
|---|---|
| `ansible/13_install-haproxy.yml` | HAProxy + certbot 설치 playbook |
| `ansible/templates/haproxy.cfg.j2` | HAProxy 설정 템플릿 |
| `ansible/templates/haproxy-renew-hook.sh.j2` | LE 갱신 후 PEM 재생성 + reload hook |
| `k8s/argocd/ingress-apps.yaml` | ingress-nginx ArgoCD Application |
| `k8s/ingress-nginx/values.yaml` | ingress-nginx Helm values (NodePort, forwarded headers) |
| `k8s/charts/hometax/templates/ingress.yaml` | `/`, `/api` 라우팅 규칙 |
| `k8s/monitoring/custom/grafana-ingress.yaml` | `/admin` Ingress + whitelist |
| `k8s/monitoring/values.yaml` | Grafana serve_from_sub_path 설정 |
| `docs/terraform-iam-request.md` | Route53 IAM Role 코드화 요청 문서 |
