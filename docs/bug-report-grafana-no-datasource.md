---
name: 🐛 버그 및 에러 리포트 (Bug Report)
about: 인프라 배포 실패, 통신 에러, 설정 버그 제보
title: '[BUG] Grafana "No data sources found" — Prometheus/Loki datasource 미등록'
labels: 'bug'
assignees: ''
---

## 🚨 문제 상황 (현상)

- `ansible/12_install-monitoring-agents.yml` 실행 이후 Grafana 대시보드 접속 시 Data Source 드롭다운에 **"No data sources found"** 표시
- Node Exporter / Nodes 대시보드의 모든 패널이 **"No data"** 상태
- Prometheus UI(`/targets`)에서는 `external-node-exporter`, `postgres-exporter`, `backend-servicemonitor` 정상 수집 확인됨
- Grafana API로 등록된 datasource 조회 시 **Loki 1개만** 반환 (Prometheus 미등록)

```bash
curl -s -u admin:'<password>' http://localhost:3000/api/datasources | python3 -m json.tool
# 결과: Loki 1개만 반환, Prometheus 없음
```

## 🔍 에러 로그 (필수)

```bash
# kubectl logs -n monitoring <grafana-pod> -c grafana-sc-datasources --tail=80

{"time": "2026-04-15T15:11:34.157129+00:00", "msg": "Writing /etc/grafana/provisioning/datasources/loki-stack-datasource.yaml (ascii)", "level": "INFO"}
{"time": "2026-04-15T15:11:34.157779+00:00", "msg": "Received unknown exception: 'latin-1' codec can't encode characters in position 0-2: ordinal not in range(256)\n", "level": "ERROR"}
Traceback (most recent call last):
  File "/app/resources.py", line 374, in _watch_resource_loop
    _watch_resource_iterator(*args)
  File "/app/resources.py", line 362, in _watch_resource_iterator
    request(request_url, request_method, enable_5xx, request_payload)
  File "/app/helpers.py", line 120, in request
    auth = HTTPBasicAuth(username.encode(encoding), password.encode(encoding))
                                                    ^^^^^^^^^^^^^^^^^^^^^^^^^
UnicodeEncodeError: 'latin-1' codec can't encode characters in position 0-2: ordinal not in range(256)

{"time": "2026-04-15T15:11:39.182479+00:00", "msg": "Writing /etc/grafana/provisioning/datasources/datasource.yaml (ascii)", "level": "INFO"}
{"time": "2026-04-15T15:11:39.182889+00:00", "msg": "Received unknown exception: 'latin-1' codec can't encode characters in position 0-2: ordinal not in range(256)\n", "level": "ERROR"}
```

## 🔎 원인 분석

| 항목 | 내용 |
|------|------|
| **1차 원인** | `k8s/monitoring/values.yaml`의 `adminPassword`에 한글 포함 |
| **장애 경로** | `grafana-sc-datasources` 컨테이너가 ConfigMap 파일 작성 후 Grafana API 핫리로드 시도 → `HTTPBasicAuth` 인증에서 `latin-1` 인코딩 실패 → 크래시 → datasource 미등록 |
| **2차 원인** | `additionalDataSources`에 Loki만 정의, Prometheus 누락 + 서비스 URL 오기입 |
| **왜 Loki는 남아있나** | PVC 퍼시스턴스(`persistence.enabled: true`) 상태에서 이전 성공 시 SQLite DB에 잔존 |

### 실제 Prometheus 서비스명

```bash
kubectl get svc -n monitoring | grep prometheus
# monitoring-stack-kube-prom-prometheus   ClusterIP   10.233.63.181   9090/TCP
```

기입된 URL(`monitoring-kube-prometheus-prometheus`)과 실제 서비스명(`monitoring-stack-kube-prom-prometheus`) 불일치.

## 🏗️ 관련 디렉토리 및 기술 스택

- [x] `k8s/monitoring/` — Helm values (values.yaml, values.yaml.j2)
- [x] kube-prometheus-stack v51.2.0 — `grafana-sc-datasources` 사이드카
- [ ] `ansible/` — 직접 원인 아님, 트리거 역할만

## ✅ 해결 방법 (PR #58)

**1. `adminPassword` ASCII로 변경** — latin-1 인코딩 오류 제거

**2. `additionalDataSources` → `datasources` 전환** — sidecar 의존성 제거, Helm Secret 직접 마운트

**3. Prometheus datasource 명시 추가 + URL 교정**

```yaml
# 변경 전
grafana:
  adminPassword: "초기값"                     # 한글 → latin-1 인코딩 실패
  additionalDataSources:                      # sidecar 의존 방식
    - name: Loki
      ...

# 변경 후
grafana:
  adminPassword: "Admin12345"                 # ASCII
  datasources:                                # Secret 직접 마운트
    datasources.yaml:
      apiVersion: 1
      datasources:
        - name: Prometheus
          type: prometheus
          url: http://monitoring-stack-kube-prom-prometheus.monitoring.svc.cluster.local:9090
          isDefault: true
        - name: Loki
          type: loki
          url: http://loki.monitoring.svc.cluster.local:31000
```

## 🔗 참고

- Fix PR: [#58 fix(monitoring): Grafana datasource 오류 수정](https://github.com/2Team-Sessac/2TEAM-Infra/pull/58)
- k8s-sidecar는 ASCII 범위를 벗어난 문자(`한글` 등)를 `adminPassword`에 사용 불가
