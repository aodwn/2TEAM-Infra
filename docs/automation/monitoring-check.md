# Monitoring 자동화 점검

> 대상: `k8s/monitoring/`, `ansible/12_install-monitoring-agents.yml`, `k8s/prod/` (NetworkPolicy, Ingress)  
> 점검일: 2026-04-17

---

## 구성 개요

```
k8s/monitoring/
  ├── values.yaml.j2          # kube-prometheus-stack Helm values (Ansible 렌더링)
  ├── loki-values.yaml.j2     # loki-stack Helm values
  ├── blackbox-values.yaml.j2 # blackbox-exporter Helm values
  └── custom/
      ├── grafana-ingress.yaml          # /admin → Grafana Ingress
      ├── backend-servicemonitor.yaml   # backend 메트릭 수집
      ├── traffic-overload-rules.yaml   # PrometheusRule (시나리오 1)
      └── postgres-dashboard-configmap.yaml

ansible/12_install-monitoring-agents.yml  # Node Exporter, Promtail, Postgres Exporter (VM)

k8s/prod/networkpolicy.yaml  # backend → DB, frontend → backend 격리
k8s/prod/ingress.yaml        # app-ingress, admin-ingress
```

---

## 이슈 목록

### ⚠️ P2 — Blackbox ServiceMonitor 레이블 불일치

```yaml
# k8s/monitoring/blackbox-values.yaml.j2
serviceMonitor:
  defaults:
    labels:
      release: prometheus   # ❌ 잘못된 레이블
```

kube-prometheus-stack의 Helm release name이 `monitoring-stack`이므로 Prometheus가 `release: monitoring-stack` 레이블을 가진 ServiceMonitor만 discovery함. 현재 설정으로는 **Blackbox 메트릭이 Prometheus에 수집되지 않음**.

**수정**:

```yaml
serviceMonitor:
  defaults:
    labels:
      release: monitoring-stack   # ✅
```

**영향**: HAProxy 엔드포인트 헬스체크(`HAProxyDown` alert) 미동작 가능성.

---

### ⚠️ P2 — Grafana whitelist 단일 IP

```yaml
# k8s/monitoring/custom/grafana-ingress.yaml
nginx.ingress.kubernetes.io/whitelist-source-range: "211.34.202.232/32"
```

현재 단일 IP만 허용. TODO 주석으로 팀원 IP 추가 예정이라고 되어 있으나 미처리 상태. 해당 IP 외 팀원은 `/admin` 접근 불가.

**수정**: 팀원 IP 수집 후 CIDR 추가

```yaml
nginx.ingress.kubernetes.io/whitelist-source-range: "211.34.202.232/32,<팀원2 IP>/32,<팀원3 IP>/32"
```

---

### ⚠️ P2 — `ansible/12_install-monitoring-agents.yml` — bootstrap 모드 의존

에이전트 바이너리를 automation-01(`delegate_to: localhost`)에서 GitHub Releases에서 직접 다운로드:

```yaml
- name: Download Node Exporter
  get_url:
    url: "https://github.com/prometheus/node_exporter/.../v{{ node_exporter_version }}/..."
  delegate_to: localhost   # automation-01에서 다운로드
```

격리 환경 복원 후(`management_bootstrap=false`) 재설치 시 automation-01이 인터넷 접근 불가 → 실패.

**조치**: `management_bootstrap=true` 상태에서만 에이전트 설치 가능함을 명시. 재설치 필요 시 bootstrap 모드 임시 적용 필요.

---

### ℹ️ P3 — Promtail 바이너리 경로

```yaml
- name: Install Promtail binary
  copy:
    src: "/tmp/promtail-linux-amd64"
    dest: "/usr/local/bin/promtail-linux-amd64"   # 파일명에 OS/아키텍처 포함
```

`promtail.service.j2`의 `ExecStart` 경로가 `/usr/local/bin/promtail-linux-amd64`와 일치하는지 확인 필요. 불일치 시 서비스 시작 실패.

---

## `k8s/monitoring/values.yaml.j2` 검토

### Prometheus 설정

| 항목 | 설정 | 상태 |
|------|------|------|
| 이미지 | Harbor 미러 (`library/prometheus:v2.47.0`) | ✅ |
| retention | 30d | ✅ |
| storage | `local-path` 50Gi | ✅ |
| 노드 배치 | `monitoring` 노드 전용 | ✅ |
| `serviceMonitorSelectorNilUsesHelmValues` | false | ✅ 모든 namespace ServiceMonitor 수집 |

### 외부 VM scrape (additionalScrapeConfigs)

| 대상 | 포트 | 상태 |
|------|------|------|
| db-01, db-02 Node Exporter | :9100 | ✅ |
| proxy-01, proxy-02 Node Exporter | :9100 | ✅ |
| bastion-01 Node Exporter | :9100 | ✅ |
| storage-01 Node Exporter | :9100 | ✅ |
| db-01, db-02 Postgres Exporter | :9187 | ✅ |

모두 `hostvars` 동적 참조 → hosts.ini 기반 자동 반영. ✅

### Grafana 설정

| 항목 | 설정 | 상태 |
|------|------|------|
| 이미지 | Harbor 미러 (`library/grafana:10.2.0`) | ✅ |
| persistence | `local-path` 5Gi | ✅ |
| datasource | Prometheus + Loki 자동 설정 | ✅ |
| `serve_from_sub_path` | true (`/admin` subpath) | ✅ |
| `root_url` | `https://core-flow.site/admin` | ✅ |
| adminPassword | `Admin12345` 평문 | ⚠️ Vault 이관 예정 |

### Alertmanager 설정

| 항목 | 상태 |
|------|------|
| Watchdog / KubeControllerManagerDown 등 false positive 억제 | ✅ |
| critical → `slack-critical` (즉시, 1h repeat) | ✅ |
| warning → `slack-warning` (10m group, 12h repeat) | ✅ |
| resolved 알림 포함 | ✅ |

### Alert Rules

| Rule | 조건 | 상태 |
|------|------|------|
| NodeDown | `up == 0` for 2m | ✅ |
| DiskUsageHigh | >85% for 5m | ✅ |
| MemoryUsageHigh | >90% for 5m | ✅ |
| PostgreSQLDown | `pg_up == 0` for 1m | ✅ |
| ReplicationLagHigh | WAL >100MB for 5m | ✅ |
| PodCrashLooping | 15분 내 3회 재시작 | ✅ |
| HAProxyDown | `probe_success == 0` for 2m | ⚠️ Blackbox 레이블 불일치로 미동작 가능 |
| PodNotReady | prod 파드 5분 이상 비정상 | ✅ |

---

## `k8s/prod/` 관련 점검

### `ingress.yaml`

| 항목 | 상태 | 비고 |
|------|------|------|
| `app-ingress` (`core-flow.site`) | ✅ | `/` → frontend, `/api` → backend |
| `admin-ingress` | 🔴 dead code | host `admin.example.com` (TODO 미처리), whitelist `172.16.0.0/16` (미설정) — 실제 Grafana는 `grafana-ingress.yaml`이 담당 |

`admin-ingress`는 실제로 사용하지 않는 리소스. 클러스터에 apply되어 있다면 삭제 또는 정리 필요.

### `networkpolicy.yaml`

| 항목 | 상태 | 비고 |
|------|------|------|
| frontend: ingress-nginx → :80 | ✅ | |
| frontend: monitoring → :80 | ℹ️ | Prometheus가 수집하는 metrics 포트와 일치하는지 확인 필요 |
| backend: frontend → :8080 | ✅ | |
| backend: ingress-nginx → :8080 | ✅ | |
| backend: monitoring → :8080 | ✅ | |
| backend egress: DB Primary `10.0.20.233/32` | ✅ | |
| backend egress: DB Standby 미허용 | ℹ️ | Read Replica 사용 시 추가 필요 |
| DNS (kube-system :53) | ✅ | |

---

## 이슈 요약

| 우선순위 | 항목 |
|----------|------|
| ⚠️ 즉시 | Blackbox `release: prometheus` → `monitoring-stack` 수정 (HAProxyDown alert 미동작) |
| ⚠️ 단기 | Grafana whitelist 팀원 IP 추가 |
| ⚠️ 단기 | `admin-ingress` (dead code) 정리 |
| ⚠️ 단기 | 모니터링 에이전트 bootstrap 모드 의존성 명시 |
| ℹ️ 개선 | Promtail 바이너리 경로 service.j2와 일치 여부 확인 |
| ℹ️ 개선 | Grafana adminPassword Vault 이관 |
