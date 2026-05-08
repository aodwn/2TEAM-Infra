# 모니터링 개선 작업 기록 (2026-04)

> **관련 이슈**: [#60 \[TASK\] 알림 전환, PostgreSQL 대시보드 추가](https://github.com/2Team-Sessac/2TEAM-Infra/issues/60)  
> **작업 브랜치**: `feat/monitoring-slack-pg-dashboard`  
> **작업일**: 2026-04-16

---

## 1. 작업 목적

| 항목 | 이전 | 이후 |
|------|------|------|
| 알림 채널 | Discord Webhook (Slack 호환 우회) | Slack Incoming Webhook (native) |
| 알람 라우팅 | 단일 receiver (전부 동일 처리) | critical 즉시 / warning 낮은 빈도 2단계 |
| 복구 알림 | critical만 수신 | critical + warning 모두 수신 |
| K8s 내부 오탐 | KubeControllerManagerDown 등 지속 발화 | null receiver로 억제 |
| 헬스체크 범위 | 전체 네임스페이스 (vault 노이즈 포함) | prod 네임스페이스 한정 커스텀 룰 |
| PostgreSQL 시각화 | 없음 | Grafana 대시보드 (ID 9628) ConfigMap 프로비저닝 |
| Loki datasource | 연결 실패 (잘못된 서비스명·포트) | loki-stack:3100 정상 연결 |

---

## 2. 변경 내용

### 2-1. Slack 알림 전환

**파일**: `ansible/group_vars/all.yml`, `k8s/monitoring/values.yaml(.j2)`

- `discord_webhook_url` → `slack_webhook_url` 변수명 변경
- Alertmanager receiver: `discord` → `slack-critical` / `slack-warning` 2개로 분리
- 채널: `#monitoring-alerts`

### 2-2. Alertmanager 라우팅 재구성

```
기본(slack-warning, repeat 12h)
├── Watchdog              → null (heartbeat 억제)
├── KubeControllerManagerDown
│   KubeSchedulerDown
│   KubeProxyDown         → null (Kubespray false positive)
├── TargetDown
│   (kube 내부 job)       → null (연쇄 오탐 억제)
├── KubePodNotReady       → null (prod 한정 커스텀 룰로 대체)
└── severity: critical    → slack-critical (group_wait 10s, repeat 1h)
```

**slack-critical**: `:red_circle: [발생]` / `:large_green_circle: [해소]`, `send_resolved: true`  
**slack-warning**: `:warning: [경고]` / `:large_green_circle: [복구]`, `send_resolved: true`

### 2-3. Alert Rules 개선

**파일**: `k8s/monitoring/values.yaml(.j2)`, `k8s/monitoring/custom/traffic-overload-rules.yaml`

**values.yaml 커스텀 룰 추가**:

| 알람 | 조건 | 심각도 |
|------|------|--------|
| `NodeDown` | 외부 VM Node Exporter 2분 무응답 | critical |
| `PostgreSQLDown` | PostgreSQL Exporter 연결 실패 1분 | critical |
| `HAProxyDown` | Blackbox probe 실패 2분 | critical |
| `DiskUsageHigh` | 디스크 사용률 > 85% 5분 | warning |
| `MemoryUsageHigh` | 메모리 사용률 > 90% 5분 | warning |
| `ReplicationLagHigh` | WAL 지연 > 100MB 5분 | warning |
| `PodCrashLooping` | prod 파드 15분 내 재시작 > 3회 | warning |
| `PodNotReady` | prod 파드 5분 이상 Ready 아님 (신규) | warning |

**traffic-overload-rules.yaml (기존 5개 → 3개 간소화)**:

| 알람 | 조건 | 심각도 |
|------|------|--------|
| `HpaResourceHighUsage` | pod CPU > 70% OR Memory > 80% 1분 | warning |
| `NodeCpuHighUsage` | 노드 CPU > 70% 2분 지속 (신규) | warning |
| `BurstTrigger` | pod CPU > 70% + HPA 최대 레플리카 동시 | **critical** |

### 2-4. PostgreSQL Grafana 대시보드

**파일**: `k8s/monitoring/dashboards/postgres-overview.json`, `k8s/monitoring/custom/postgres-dashboard-configmap.yaml`, `k8s/monitoring/values.yaml(.j2)`

- 인터넷 격리 환경(air-gapped) 대응: Grafana 대시보드 ID 9628 JSON 로컬 저장
- `${DS_PROMETHEUS}` → `Prometheus` datasource명으로 사전 치환
- ConfigMap에 `grafana_dashboard: "1"` 라벨 → k8s-sidecar 자동 감지·로드
- `grafana.sidecar.dashboards.enabled: true` 설정 추가

### 2-5. Loki Datasource 수정

**파일**: `k8s/monitoring/values.yaml(.j2)`

| 항목 | 이전 | 이후 | 원인 |
|------|------|------|------|
| 서비스명 | `loki` | `loki-stack` | Helm 릴리즈명 기준으로 서비스명 생성 |
| 포트 | `31000` (NodePort) | `3100` (ClusterIP 서비스 포트) | NodePort는 외부 접근용, 클러스터 내부는 서비스 포트 사용 |

### 2-6. Ansible 차트 버전 고정

**파일**: `ansible/11_setup-k8s-resources.yml`

```bash
# 수정 전 (버그)
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack \
  -f values.yaml -n monitoring

# 수정 후
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack \
  --version 51.2.0 \   # ← 추가
  -f values.yaml -n monitoring
```

---

## 3. 트러블슈팅 기록

### 3-1. 모니터링 스택 장애 (2026-04-16)

**증상**: Grafana ImagePullBackOff, monitoring-stack 파드 전체 비정상

**근본 원인 체인**:

```
1. ansible-playbook -e ansible_connection=local 로 전체 플레이북 실행
   → hostvars 미해석 → Harbor IP가 10.0.40.201 (잘못된 값)으로 렌더링
   → values.yaml 오염

2. 타 AI(Gemini) 가이드로 helm release 삭제 후 재설치
   → --version 미지정 → 최신 차트(v60+) 설치
   → 신버전 차트: repository 값 앞에 docker.io/, quay.io/ 자동 추가
   → "docker.io/10.0.40.253/library/grafana:10.2.0" 형태로 이미지 경로 오염

3. namespace 재생성 과정에서 harbor-secret 유실
   → 이미지 pull 인증 실패
```

**복구 절차**:

```bash
# 1. harbor-secret 재생성
kubectl create secret docker-registry harbor-secret \
  --docker-server=10.0.40.253 \
  --docker-username=admin \
  --docker-password=<password> \
  -n monitoring

# 2. Grafana PVC 삭제 (버전 충돌로 인한 immutable 필드 에러 해소)
kubectl delete pod -n monitoring -l app.kubernetes.io/name=grafana
kubectl delete pvc monitoring-stack-grafana -n monitoring

# 3. 버전 고정 후 재설치
helm upgrade --install monitoring-stack prometheus-community/kube-prometheus-stack \
  --version 51.2.0 \
  -f ~/2TEAM-Infra/k8s/monitoring/values.yaml \
  -n monitoring --timeout 10m
```

**교훈**:
- `ansible_connection=local`은 전체 플레이북에 절대 사용 금지 (hostvars 미해석)
- helm upgrade 시 반드시 `--version` 고정 — 버전 없이 실행 시 최신 차트로 업그레이드되어 이미지 경로 처리 방식 변경 가능
- harbor-secret은 namespace 재생성 시 유실 — 복구 절차에 항상 포함

---

### 3-2. Alertmanager 설정 미반영

**증상**: values.yaml 변경 후 Slack 알람 포맷이 이전 상태로 발송됨

**원인**: Ansible 플레이북이 `monitoring`이라는 별도 release name으로 중복 설치하여 ArgoCD의 `monitoring-stack`과 공존

```bash
# 확인
helm list -n monitoring
# monitoring        (Ansible이 설치한 중복 release)
# monitoring-stack  (ArgoCD가 관리하는 정상 release)

# 해결: 중복 release 제거
helm uninstall monitoring -n monitoring
```

---

### 3-3. Loki Datasource 연결 실패

**증상**: Grafana → Loki → Test 시 "Unable to connect with Loki"

**원인 1**: 서비스명 오기재
```yaml
# 잘못된 설정
url: http://loki.monitoring.svc.cluster.local:3100

# 올바른 설정 (Helm 릴리즈명 loki-stack 기준)
url: http://loki-stack.monitoring.svc.cluster.local:3100
```

확인 방법: `kubectl get svc -n monitoring | grep loki` → `loki-stack 3100:31000/TCP`

**원인 2**: NodePort를 클러스터 내부 URL에 사용
```yaml
# 잘못된 설정 (NodePort는 외부 접근용)
url: http://loki-stack.monitoring.svc.cluster.local:31000

# 올바른 설정 (ClusterIP 서비스 포트)
url: http://loki-stack.monitoring.svc.cluster.local:3100
```

포트 구조: `3100` (ClusterIP 서비스 포트, 클러스터 내부) ↔ `31000` (NodePort, 외부 VM promtail용)

---

### 3-4. ArgoCD monitoring-custom 브랜치 불일치

**증상**: postgres-dashboard-configmap.yaml이 클러스터에 배포 안 됨

**원인**: `monitoring-custom` ArgoCD app의 `targetRevision`이 `develop`으로 고정되어 있어 feature 브랜치의 신규 파일을 인식 못함

**해결**:
```bash
kubectl patch application monitoring-custom -n argocd \
  --type=json \
  -p '[{"op":"replace","path":"/spec/source/targetRevision","value":"feat/monitoring-slack-pg-dashboard"}]'
```

> **운영 규칙**: feature 브랜치 작업 완료 후 develop 머지 시점에 모든 ArgoCD app의 `targetRevision`을 `develop`으로 복구해야 함

---

## 4. 알람 테스트 방법

```bash
# critical 테스트 알람 발송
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
