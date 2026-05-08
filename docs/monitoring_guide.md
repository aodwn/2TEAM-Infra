# 모니터링 운영 가이드

## 1. 배포 후 검증 절차

ArgoCD auto-sync 또는 수동 sync 후 아래 순서로 검증합니다.

### 1-1. Prometheus Target 상태 확인

```bash
# automation(master)에서 port-forward
kubectl port-forward svc/monitoring-stack-kube-prom-prometheus 9090:9090 -n monitoring --address 0.0.0.0 &

# 로컬 PC에서 SSH 터널
ssh -i hybrid-cloud-dr-key.pem \
  -J ubuntu@<bastion-EIP> \
  -L 9090:localhost:9090 \
  ubuntu@10.0.50.177
```

브라우저에서 `http://localhost:9090/targets` 접속 후 아래 항목 확인:

| Job | 예상 Target 수 | 확인 포인트 |
|-----|---------------|-------------|
| `external-node-exporter` | 6 (db x2, proxy x2, bastion x1, storage x1) | 모두 `UP` 상태 |
| `postgres-exporter` | 2 (db-01, db-02) | 모두 `UP` 상태 |
| `node-exporter` (K8s DaemonSet) | 4 (master, worker1, worker2, monitoring) | 모두 `UP` 상태 |
| `serviceMonitor/monitoring/blackbox-exporter` | 2 (HAProxy probe) | 모두 `UP` 상태 |
| `serviceMonitor/monitoring/backend-servicemonitor` | 2 (backend 파드) | 모두 `UP` 상태 |

**Target이 DOWN인 경우 체크리스트**:
1. SG 규칙 확인 — monitoring SG에서 해당 포트 egress 열려 있는지
2. 에이전트 동작 확인 — `ssh ubuntu@<target-ip> 'systemctl status node_exporter'`
3. 방화벽 확인 — `ssh ubuntu@<target-ip> 'curl -s localhost:9100/metrics | head -5'`

### 1-2. Grafana 접근

**Production 접근 (권장) — `https://core-flow.site/admin`**

브라우저에서 바로 접속합니다. 경로는 HAProxy → ingress-nginx → Grafana 순으로 라우팅되며, Grafana의 `serve_from_sub_path: true` 설정으로 `/admin` 프리픽스가 그대로 전달됩니다.

- **접근 제어**: ingress-nginx의 `whitelist-source-range` annotation으로 IP 화이트리스트 적용
  - 정의 파일: `k8s/monitoring/custom/grafana-ingress.yaml`
  - 허용 IP 변경: annotation 수정 → commit/push → ArgoCD(`monitoring-custom`) 자동 sync (수동 sync 시 `argocd app sync monitoring-custom`)
  - 화이트리스트 운영 상세는 [`docs/haproxy_guide.md`](haproxy_guide.md)의 "IP whitelist 관리" 섹션 참조
- **초기 계정**: `admin` / `k8s/monitoring/values.yaml`의 `grafana.adminPassword` 값 (배포 직후 UI에서 반드시 변경)
- **차단(403) 발생 시**:
  ```bash
  # 1) 내 현재 공인 IP 확인
  curl -s https://api.ipify.org
  # 2) grafana-ingress.yaml의 whitelist-source-range에 해당 IP/32 추가 → commit
  # 3) ingress-nginx 로그에서 차단 확인
  kubectl logs -n ingress-nginx -l app.kubernetes.io/name=ingress-nginx --tail=50 | grep 403
  ```

**초기 검증 / 트러블슈팅용 port-forward (fallback)**

IP 화이트리스트 설정 전이거나 Ingress 경로에 문제가 있을 때 사용합니다.

```bash
# automation(master)에서 port-forward
kubectl port-forward svc/monitoring-stack-grafana 3000:80 -n monitoring --address 0.0.0.0 &

# 로컬 PC에서 SSH 터널
ssh -i hybrid-cloud-dr-key.pem \
  -J ubuntu@<bastion-EIP> \
  -L 3000:localhost:3000 \
  ubuntu@10.0.50.177

# 브라우저: http://localhost:3000
```

**메트릭 검증 (Explore → Prometheus)**:
```promql
# 외부 VM Node Exporter 수집 확인 — 결과 6개 이상이면 정상
count(up{job="external-node-exporter"} == 1)

# PostgreSQL Exporter 수집 확인
pg_up{job="postgres-exporter"}

# PostgreSQL 레플리케이션 지연 확인
pg_stat_replication_pg_wal_lsn_diff

# Backend(Spring Boot) JVM 메트릭 수집 확인
jvm_memory_used_bytes{job="backend-servicemonitor"}

# Backend HTTP 요청 처리량
rate(http_server_requests_seconds_count[5m])
```

**로그 검증 (Explore → Loki)**:
```logql
# 외부 VM 로그 수신 확인 — 결과가 있으면 Promtail → Loki 경로 정상
{job="varlogs"}

# DB 노드 로그
{job="postgresql"}

# Proxy 노드 로그
{job="haproxy"}
```

### 1-3. PostgreSQL Exporter 동작 확인 (Ansible 실행 후)

```bash
# 1. Ansible 실행
cd ansible
ansible-playbook -i inventory/hosts.ini 12_install-monitoring-agents.yml

# 2. DB 노드에서 exporter 동작 확인
ssh -J ubuntu@<bastion-EIP> ubuntu@10.0.20.27 \
  'curl -s localhost:9187/metrics | grep pg_up'
# → pg_up 1 이면 정상

# 3. Prometheus에서 Target 확인
# http://localhost:9090/targets → postgres-exporter job UP 확인
```

### 1-4. Loki NodePort 확인

```bash
# monitoring 노드에서 Loki NodePort 열림 확인
ssh -J ubuntu@<bastion-EIP> ubuntu@10.0.50.71 \
  'curl -s localhost:31000/ready'
# → ready 출력이면 정상

# 외부 VM에서 Loki 접근 확인
ssh -J ubuntu@<bastion-EIP> ubuntu@10.0.20.27 \
  'curl -s --connect-timeout 5 http://10.0.50.71:31000/ready'
# → ready 출력이면 Promtail push 경로 정상
```

---

## 2. 주요 대시보드

### 2-1. kube-prometheus-stack 기본 제공 대시보드

설치 시 자동 등록되는 대시보드입니다. Grafana 좌측 메뉴 → Dashboards에서 확인할 수 있습니다.

| 대시보드 | 용도 | 주요 확인 항목 |
|----------|------|---------------|
| **Node Exporter / Nodes** | 서버 인프라 상태 | CPU, Memory, Disk I/O, Network — 모든 노드 (K8s + 외부 VM) |
| **Kubernetes / Compute Resources / Cluster** | K8s 클러스터 전체 리소스 | 네임스페이스별 CPU/Memory 사용량, 요청 대비 실사용 비율 |
| **Kubernetes / Compute Resources / Namespace (Pods)** | 네임스페이스별 파드 리소스 | `prod` 네임스페이스의 frontend/backend 파드 리소스 사용 |
| **Kubernetes / Compute Resources / Pod** | 개별 파드 상세 | 특정 파드의 CPU throttling, OOM 위험 확인 |
| **Alertmanager / Overview** | 알림 현황 | 발생한 alert 목록, silence 상태 |

### 2-2. 추가 Import 권장 대시보드

Grafana에서 **Dashboards → Import → Dashboard ID 입력**으로 추가합니다.

| Dashboard ID | 이름 | 용도 | 우선순위 |
|-------------|------|------|---------|
| **1860** | Node Exporter Full | 기본 제공보다 상세한 서버 메트릭 (디스크별, NIC별, 파일시스템별) | 필수 |
| **9628** | PostgreSQL Database | DB 커넥션 수, 트랜잭션 비율, 레플리케이션 지연, 캐시 히트율 | 필수 |
| **7587** | Blackbox Exporter | HAProxy 엔드포인트 응답시간, HTTP 상태코드, SSL 인증서 만료 | 권장 |
| **12464** | Spring Boot Statistics | Backend JVM 힙, GC, HTTP 요청 처리량/에러율, HikariCP 커넥션 풀 | 권장 (ServiceMonitor 적용 완료) |

### 2-3. 대시보드 Import 방법

```
1. Grafana → 좌측 메뉴 + → Import
2. "Import via grafana.com" 입력란에 Dashboard ID(예: 1860) 입력
3. Load 클릭
4. Data Source에서 "Prometheus" 선택
5. Import 클릭
```

> **참고**: Harbor 환경(인터넷 차단)에서는 grafana.com에 직접 접속이 불가할 수 있습니다. 이 경우 로컬 PC에서 `https://grafana.com/api/dashboards/<ID>/revisions/latest/download` 으로 JSON을 다운받아 **Import via panel json**으로 붙여넣기합니다.

---

## 3. 일상 운영 시 확인 포인트

### 인프라 레벨

| 점검 항목 | PromQL 쿼리 | 임계값 |
|-----------|-------------|--------|
| CPU 사용률 | `100 - (avg by(instance)(rate(node_cpu_seconds_total{mode="idle"}[5m])) * 100)` | > 80% 주의 |
| 메모리 사용률 | `(1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes) * 100` | > 85% 주의 |
| 디스크 사용률 | `(1 - node_filesystem_avail_bytes{fstype!="tmpfs"} / node_filesystem_size_bytes) * 100` | > 80% 주의 |
| 디스크 I/O 대기 | `rate(node_disk_io_time_seconds_total[5m])` | > 0.5 주의 |

### PostgreSQL 레벨

| 점검 항목 | PromQL 쿼리 | 임계값 |
|-----------|-------------|--------|
| 활성 커넥션 수 | `pg_stat_activity_count{state="active"}` | max_connections의 80% 초과 시 주의 |
| 레플리케이션 지연 | `pg_stat_replication_pg_wal_lsn_diff` | > 100MB 주의 |
| 캐시 히트율 | `pg_stat_database_blks_hit / (pg_stat_database_blks_hit + pg_stat_database_blks_read)` | < 0.95 주의 |
| 트랜잭션 롤백 비율 | `rate(pg_stat_database_xact_rollback[5m]) / rate(pg_stat_database_xact_commit[5m])` | > 0.05 주의 |

### 서비스 레벨

| 점검 항목 | 확인 방법 | 임계값 |
|-----------|----------|--------|
| HAProxy 응답 | Blackbox Exporter 대시보드 — `probe_success` | 0이면 다운 |
| 파드 재시작 횟수 | `kube_pod_container_status_restarts_total{namespace="prod"}` | 증가 추세면 조사 필요 |
| HPA 스케일 상태 | `kube_horizontalpodautoscaler_status_current_replicas` | max에 도달하면 리소스 부족 가능 |
| Backend HTTP 에러율 | `rate(http_server_requests_seconds_count{status=~"5.."}[5m])` | 증가 추세면 조사 필요 |
| Backend JVM 힙 사용률 | `jvm_memory_used_bytes{area="heap"} / jvm_memory_max_bytes{area="heap"}` | > 0.85 주의 |
| Backend DB 커넥션 풀 | `hikaricp_connections_active` | max에 근접하면 풀 부족 가능 |

---

## 4. Alertmanager 알림 설정

### 4-1. 구성 개요

```
Prometheus (규칙 평가) → Alertmanager (그룹화/라우팅) → Slack #monitoring-alerts
```

- **Alert 규칙**: `values.yaml`의 `additionalPrometheusRulesMap` + `k8s/monitoring/custom/traffic-overload-rules.yaml`
- **Receiver**: Slack Incoming Webhook (채널: `#monitoring-alerts`)
- **Webhook URL**: `ansible/group_vars/all.yml`의 `slack_webhook_url` 변수로 관리
- **확인**: Prometheus UI → `http://localhost:9090/alerts`

### 4-2. 등록된 Alert 규칙

**인프라 / DB / 서비스** (`values.yaml`):

| 알람 | 조건 | 대기 시간 | 심각도 | 복구 알림 |
|------|------|-----------|--------|-----------|
| `NodeDown` | 외부 VM Node Exporter 무응답 | 2m | critical | ✅ |
| `PostgreSQLDown` | PostgreSQL Exporter 연결 실패 | 1m | critical | ✅ |
| `HAProxyDown` | Blackbox probe 실패 | 2m | critical | ✅ |
| `DiskUsageHigh` | 디스크 사용률 > 85% | 5m | warning | ✅ |
| `MemoryUsageHigh` | 메모리 사용률 > 90% | 5m | warning | ✅ |
| `ReplicationLagHigh` | WAL 지연 > 100MB | 5m | warning | ✅ |
| `PodCrashLooping` | prod 파드 15분 내 재시작 > 3회 | 5m | warning | ✅ |
| `PodNotReady` | prod 파드 Ready 아님 | 5m | warning | ✅ |

**트래픽 과부하 시나리오** (`traffic-overload-rules.yaml`):

| 알람 | 조건 | 대기 시간 | 심각도 | 복구 알림 |
|------|------|-----------|--------|-----------|
| `HpaResourceHighUsage` | pod CPU > 70% OR Memory > 80% | 1m | warning | ✅ |
| `NodeCpuHighUsage` | 노드 CPU > 70% 지속 | 2m | warning | ✅ |
| `BurstTrigger` | pod CPU > 70% + HPA 최대 레플리카 동시 | 1m | **critical** | ✅ |

**억제 (null receiver)**:

| 알람 | 억제 이유 |
|------|----------|
| `Watchdog` | heartbeat 알람 (항상 발화) |
| `KubeControllerManagerDown` / `KubeSchedulerDown` / `KubeProxyDown` | Kubespray 환경 false positive |
| `TargetDown` (kube 내부 job) | 위 컴포넌트 scrape 실패 연쇄 |
| `KubePodNotReady` (built-in) | 전체 네임스페이스 노이즈 (prod 한정 커스텀 룰 `PodNotReady`로 대체) |

### 4-3. Alert 상태

| 상태 | 의미 |
|------|------|
| **Inactive** (녹색) | 정상 — 조건 미충족 |
| **Pending** (노랑) | 조건 충족, 대기 시간 경과 전 |
| **Firing** (빨강) | 알림 발생 — Slack으로 전송됨 |
| **Resolved** | 조건 해소 — Slack에 복구 알림 전송 |

### 4-4. 알림 테스트 방법

```bash
# critical 테스트 알람 발송 (amtool 사용)
kubectl exec -n monitoring alertmanager-monitoring-stack-kube-prom-alertmanager-0 -- \
  amtool alert add alertname=SlackTest severity=critical instance=test-server \
  --alertmanager.url=http://localhost:9093

# Slack #monitoring-alerts 에서 확인:
# :red_circle: [발생] SlackTest
# (10초 후) :large_green_circle: [해소] SlackTest

# 라우팅 확인
kubectl exec -n monitoring alertmanager-monitoring-stack-kube-prom-alertmanager-0 -- \
  amtool config routes --alertmanager.url=http://localhost:9093
```

### 4-5. 실제 시나리오 테스트

| 시나리오 | 트리거 | 예상 결과 | 복구 |
|----------|--------|-----------|------|
| NodeDown | `sudo systemctl stop node_exporter` (외부 VM) | 2분 후 :red_circle: [발생] | `start node_exporter` → :large_green_circle: [해소] |
| PostgreSQLDown | `sudo systemctl stop postgresql` | 1분 후 :red_circle: [발생] | `start postgresql` → :large_green_circle: [해소] |
| HAProxyDown | `sudo systemctl stop haproxy` | 2분 후 :red_circle: [발생] | `start haproxy` → :large_green_circle: [해소] |

---

## 5. Security Group 요구사항

모니터링 스택 관련 SG 규칙의 상세 현황은 [`docs/monitoring_sg.md`](monitoring_sg.md)를 참조하세요.

**Target이 DOWN인 경우** 대부분 SG 누락이 원인입니다. 아래 순서로 확인:
1. `docs/monitoring_sg.md`에서 해당 계층의 필요 규칙 확인
2. AWS 콘솔에서 대상 SG의 Inbound/Outbound 규칙 확인
3. 누락된 규칙 수동 추가 후 Terraform 담당자에게 코드 반영 요청

---

## 6. ArgoCD 기반 배포 구조

모니터링 스택은 ArgoCD Application 4개로 분리되어 자동 배포됩니다. 정의 파일: `k8s/argocd/monitoring-apps.yaml`

### 6-1. Application 구성

| Application | 방식 | Source | 역할 |
|-------------|------|--------|------|
| `monitoring-stack` | Helm (multi-source) | `kube-prometheus-stack` 차트 + `k8s/monitoring/values.yaml` | Prometheus, Grafana, Alertmanager, kube-state-metrics, node-exporter |
| `loki-stack` | Helm (multi-source) | `loki-stack` 차트 + `k8s/monitoring/loki-values.yaml` | Loki (로그 저장) |
| `blackbox-exporter` | Helm (multi-source) | `prometheus-blackbox-exporter` 차트 + `k8s/monitoring/blackbox-values.yaml` | HAProxy 엔드포인트 헬스체크 |
| `monitoring-custom` | Directory (single source) | `k8s/monitoring/custom/` 하위 YAML 전체 | 커스텀 리소스 (ServiceMonitor, PrometheusRule 등) |

### 6-2. `monitoring-custom` 동작 방식

- **패턴**: ArgoCD의 `source.directory.recurse: true` 사용
- **동작**: `k8s/monitoring/custom/` 디렉토리 하위의 모든 YAML을 **Helm 렌더링 없이** 있는 그대로 클러스터에 apply
- **추가 방법**: 새 ServiceMonitor/PrometheusRule이 필요하면 해당 디렉토리에 YAML 파일을 추가하고 commit만 하면 ArgoCD가 자동 감지·배포. 별도 Application이나 Ansible 태스크를 추가할 필요 없음

### 6-3. `targetRevision` 운영 규칙

- 작업 중인 feature 브랜치에서 검증할 때는 `targetRevision`을 해당 브랜치명(예: `feat/monitoring`)으로 설정
- 검증 완료 후 `develop` 병합 시점에 4개 Application 전부의 `targetRevision`을 `develop`으로 전환
- 전환하지 않으면 병합 후에도 ArgoCD가 이전 브랜치를 계속 바라보므로 새로운 변경이 반영되지 않음

---

## 7. 관련 파일

| 파일 | 역할 |
|------|------|
| `k8s/argocd/monitoring-apps.yaml` | ArgoCD Application 정의 (monitoring-stack, loki-stack, blackbox-exporter, monitoring-custom) |
| `k8s/monitoring/values.yaml` | Prometheus 설정 (additionalScrapeConfigs 포함) |
| `k8s/monitoring/loki-values.yaml` | Loki 설정 (NodePort 포함) |
| `k8s/monitoring/blackbox-values.yaml` | Blackbox Exporter 헬스체크 대상 |
| `k8s/monitoring/custom/backend-servicemonitor.yaml` | Backend Spring Boot 메트릭 수집 (ServiceMonitor) |
| `ansible/12_install-monitoring-agents.yml` | VM 에이전트 설치 (Node Exporter, Promtail, PostgreSQL Exporter) |
| `ansible/templates/promtail-config.yml.j2` | Promtail 로그 수집 대상 설정 |
| `ansible/templates/postgres_exporter.service.j2` | PostgreSQL Exporter systemd 설정 |
| `docs/monitoring_sg.md` | 모니터링 관련 SG 규칙 현황 (Terraform 반영 필요 항목 포함) |
