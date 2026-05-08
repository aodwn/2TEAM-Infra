# HAProxy 자동화 점검

> 대상: `ansible/13_install-haproxy.yml`, `ansible/templates/haproxy*.j2`, `k8s/ingress-nginx/values.yaml`  
> 점검일: 2026-04-17

---

## 구성 개요

```
ansible/13_install-haproxy.yml
  └── templates/haproxy.cfg.j2          # HAProxy 설정 (Jinja2)
  └── templates/haproxy-renew-hook.sh.j2 # Let's Encrypt 갱신 훅

k8s/ingress-nginx/values.yaml           # ingress-nginx Helm values (HAProxy 연계)
```

### 트래픽 경로

```
Internet
  │ TCP 443
  ▼
proxy-01 (HAProxy)  ← TLS 종단, X-Forwarded-* 주입
  │ TCP 31080
  ▼
ingress-nginx NodePort :31080
  │
  ▼
frontend-svc / hometax-be / Grafana
```

---

## 이슈 목록

### 🔴 P1 — proxy-02 HA 미구현

`13_install-haproxy.yml`이 `proxy-01` 단일 노드만 대상으로 함. proxy-01 장애 시 전체 서비스 중단.

- **현황**: `feat/haproxy-ha` PR 별도 분리 예정 상태
- **조치**: HA PR 우선순위 상향 필요. Keepalived VRRP + proxy-02 HAProxy 병행 구성

---

### ⚠️ P2 — IAM Role 부착 사전 검증 없음

certbot DNS-01이 Route53에 TXT 레코드를 생성하려면 proxy-01 EC2에 IAM Role이 부착되어 있어야 함. playbook이 이를 사전에 확인하지 않아 certbot 단계에서야 오류 발생.

**현재 플레이북 흐름**:
```
1. APT 패키지 설치
2. certs 디렉토리 생성
3. certbot certonly --dns-route53  ← IAM Role 없으면 여기서 실패
```

**개선 방법**: certbot 전에 AWS 자격증명 확인 task 추가

```yaml
- name: Route53 IAM Role 확인
  uri:
    url: http://169.254.169.254/latest/meta-data/iam/security-credentials/
    return_content: yes
  register: iam_role_check
  failed_when: iam_role_check.content == ""
```

---

### ⚠️ P2 — PEM 생성 `creates:` 조건 — 재발급 시 갱신 안 됨

```yaml
- name: HAProxy PEM 파일 생성
  shell: |
    cat fullchain.pem privkey.pem > {{ haproxy_cert_path }}
  args:
    creates: "{{ haproxy_cert_path }}"  # PEM 존재하면 skip
```

인증서를 수동 삭제 후 재발급해도 PEM 파일이 남아 있으면 갱신되지 않음. deploy hook(`haproxy-renew-hook.sh.j2`)이 자동 갱신은 처리하지만, 수동 재발급 시나리오에서 문제.

**개선 방법**: `creates:` 조건 제거하고 항상 재생성하거나, force 옵션 추가

```yaml
- name: HAProxy PEM 파일 생성
  shell: |
    cat fullchain.pem privkey.pem > {{ haproxy_cert_path }}
    chmod 600 {{ haproxy_cert_path }}
  # creates 제거 — 항상 최신 인증서로 갱신
```

---

### ⚠️ P2 — healthcheck 엔드포인트 동작 미검증

```
# haproxy.cfg.j2
option httpchk GET /healthz
server worker-01 {{ ip }}:31080 check
```

`/healthz`는 ingress-nginx 컨트롤러 내부 포트(10254)의 healthcheck 엔드포인트. NodePort 31080으로 들어오는 `/healthz` 요청은 Ingress rule이 없어 default backend(404) 처리 가능성 있음.

- **현재 서비스 정상 동작 중** → 실제로 200 반환 중이거나 health check 실패에도 서비스 유지 중
- **확인 방법**: `curl -I http://<app-01-ip>:31080/healthz`
- 만약 404라면 healthcheck를 비활성화하거나 `/` 경로로 변경 필요

---

### ℹ️ P3 — certbot 자동갱신 cron 미검증

playbook이 Ubuntu 기본 `/etc/cron.d/certbot` 존재 여부를 assert하지 않음.

인증서 만료 90일이므로 실제 갱신 cron이 동작하는지 확인 권장:
```bash
systemctl status certbot.timer   # Ubuntu 22.04 기본 systemd timer
```

---

## `haproxy.cfg.j2` 설정 검토

| 항목 | 설정값 | 상태 |
|------|--------|------|
| TLS 버전 | TLS 1.2+ (SSLv3/TLS1.0/1.1 차단) | ✅ |
| cipher suite | Mozilla Intermediate (ECDHE 전용) | ✅ |
| stats 접근 | `127.0.0.1:8404` (localhost만) | ✅ |
| timeout | connect 5s / client 60s / server 60s | ✅ |
| X-Forwarded-* | Proto, Port, X-Real-IP 주입 | ✅ |
| backend | roundrobin (app-01, app-02) | ✅ |

---

## `k8s/ingress-nginx/values.yaml` 검토

| 항목 | 설정값 | 상태 |
|------|--------|------|
| NodePort http | 31080 | ✅ haproxy.cfg.j2와 일치 |
| proxy-real-ip-cidr | proxy-01(10.0.1.0/24) + proxy-02(10.0.3.0/24) 포함 | ✅ HA 대비 |
| use-forwarded-headers | true | ✅ |
| publish-status-address | `18.177.73.235` (proxy-01 EIP 하드코딩) | ⚠️ EIP 변경 시 수동 수정 필요 |
| replicaCount | 2 (app-01, app-02 분산) | ✅ |
| podAntiAffinity | preferredDuringScheduling | ✅ soft — 롤링 업데이트 deadlock 방지 |

---

## `haproxy-renew-hook.sh.j2` 검토

| 항목 | 상태 |
|------|------|
| `haproxy -c -f` 설정 검증 후 reload | ✅ |
| `set -euo pipefail` 오류 즉시 종료 | ✅ |
| `logger`로 syslog 기록 | ✅ |
| Slack/메일 알림 없음 | ℹ️ certbot 기본 메일 알림에 의존 |

---

## 이슈 요약

| 우선순위 | 항목 |
|----------|------|
| 🔴 즉시 | proxy-02 HA 미구현 (`feat/haproxy-ha` PR 우선순위 상향) |
| ⚠️ 단기 | IAM Role 사전 검증 task 추가 |
| ⚠️ 단기 | PEM 생성 `creates:` 조건 제거 |
| ⚠️ 단기 | healthcheck `/healthz` 실제 동작 확인 |
| ℹ️ 개선 | EIP 하드코딩(`publish-status-address`) 변수화 |
| ℹ️ 개선 | certbot timer 상태 assert 추가 |
