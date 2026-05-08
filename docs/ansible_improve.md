# Ansible 모니터링 중복 설치 문제 개선 계획

> 작성일: 2026-04-19

---

## 1. 현재 문제

### 문제: 모니터링이 두 곳에서 설치됨

`site.yml` 실행 시 모니터링 설치가 두 단계에서 나뉘어 발생한다.

| 단계 | 파일 | 모니터링 관련 내용 |
|------|------|-------------------|
| 7단계 | `11_setup-k8s-resources.yml` | kube-prometheus-stack, loki-stack, blackbox-exporter ArgoCD App 배포 → **Node Exporter DaemonSet**, Promtail DaemonSet K8s 전체 노드에 배포됨 |
| 10단계 | `12_install-monitoring-agents.yml` | Node Exporter, Promtail, Postgres Exporter systemd 서비스로 VM에 설치 |

kube-prometheus-stack의 Node Exporter DaemonSet은 `tolerations: operator: Exists` 설정으로
taint 무관하게 **모든 K8s 노드에 강제 배포**된다.

현재는 두 파일의 대상 호스트가 달라 실제 이중 실행은 없지만,
인벤토리 그룹이 변경되면 같은 서버에 Node Exporter가 DaemonSet + systemd로 동시에 뜬다.
보호 장치가 주석 한 줄뿐이라 구조적으로 불안전하다.

### 추가 문제: `11_setup-k8s-resources.yml`에 모니터링 태스크가 플랫폼 태스크와 혼재

```
11_setup-k8s-resources.yml 실제 태스크 순서

  L22   namespace 생성
  L38   local-path-provisioner 설치
  L49   metrics-server 설치
  L65   app-secret 생성
  L74   imagePullSecret 생성
  L110  Helm repo 등록
  L124  Harbor 이미지 업로드
  L135  hometax Helm 설치
  L166  ArgoCD Helm 설치
  L194  ArgoCD Git Secret 생성
  L219  Vault Helm 설치
  L244  loki-values.yaml 렌더링          ← 모니터링
  L254  blackbox-values.yaml 렌더링      ← 모니터링
  L264  git push (hometax + 모니터링 values 혼재)
  L286  ArgoCD Application 생성 (hometax, ingress)
  L294  ArgoCD Monitoring Applications 생성  ← 모니터링
  L313  Backend ServiceMonitor 적용          ← 모니터링
  L322  PrometheusRule 적용                  ← 모니터링
```

모니터링만 재배포하거나 확인하려면 이 파일 전체를 봐야 하고,
실수로 플랫폼 태스크(ArgoCD 재설치, hometax 재배포)까지 다시 실행될 위험이 있다.

---

## 2. 현재 자동화 흐름 (site.yml)

```
[인프라]
  0단계  0_install-k8s.yml               K8s 클러스터 구성 (kubespray)
  1단계  7_install-nfs.yml               NFS 서버 설치
  2단계  8_install-harbor.yml            Harbor 레지스트리 설치
  3단계  1_install-postgresql.yml        PostgreSQL 14 설치
  4단계  2_setup-replication.yml         Primary / Standby 복제 설정
  5단계  3_setup-backup.yml              WAL 아카이빙 + pg_dump cron
  6단계  10_configure-docker-registry.yml  Harbor CA 인증서 전체 노드 배포

[ArgoCD / K8s 플랫폼]
  7단계  11_setup-k8s-resources.yml      K8s 리소스 초기화 + ArgoCD + Vault
                                         + hometax Helm 배포
                                         + ★ 모니터링 ArgoCD App 배포 (혼재)
  8단계  5_verify-all.yml               전체 상태 검증
  9단계  9_install-runner.yml            GitHub Actions Runner 설치

[모니터링]
  10단계 12_install-monitoring-agents.yml  VM Node/Postgres/Promtail systemd 설치

[네트워크]
  11단계 13_install-haproxy.yml          HAProxy + Let's Encrypt TLS
```

7단계에 모니터링 태스크가 끼어 있어 그룹 경계가 무너진 상태다.

---

## 3. 개선 후 자동화 흐름

`11_setup-k8s-resources.yml`에서 모니터링 태스크(L244~L328)를 분리해
`14_deploy-monitoring-stack.yml`을 신규 생성하고 `site.yml`에 추가한다.

```
[인프라]
  0단계  0_install-k8s.yml               K8s 클러스터 구성 (kubespray)
  1단계  7_install-nfs.yml               NFS 서버 설치
  2단계  8_install-harbor.yml            Harbor 레지스트리 설치
  3단계  1_install-postgresql.yml        PostgreSQL 14 설치
  4단계  2_setup-replication.yml         Primary / Standby 복제 설정
  5단계  3_setup-backup.yml              WAL 아카이빙 + pg_dump cron
  6단계  10_configure-docker-registry.yml  Harbor CA 인증서 전체 노드 배포

[ArgoCD / K8s 플랫폼]
  7단계  11_setup-k8s-resources.yml      K8s 리소스 초기화 + ArgoCD + Vault
                                         + hometax Helm 배포
                                         ★ 모니터링 태스크 제거됨
  8단계  5_verify-all.yml               전체 상태 검증
  9단계  9_install-runner.yml            GitHub Actions Runner 설치

[모니터링]
  10단계 12_install-monitoring-agents.yml  VM Node/Postgres/Promtail systemd 설치
  11단계 14_deploy-monitoring-stack.yml    ★ 신규 — K8s 모니터링 스택 배포
                                             (loki/blackbox values 렌더링 + git push
                                              + ArgoCD monitoring-apps.yaml 적용
                                              + ServiceMonitor, PrometheusRule 적용)

[네트워크]
  12단계 13_install-haproxy.yml          HAProxy + Let's Encrypt TLS
```

---

## 4. 실제 변경 사항

### 4-1. `14_deploy-monitoring-stack.yml` 신규 생성

`11_setup-k8s-resources.yml`에서 아래 태스크를 이 파일로 이동한다.

| 이동 대상 | 현재 위치 (11번 파일) |
|-----------|----------------------|
| loki-values.yaml 렌더링 | L244-252 |
| blackbox-values.yaml 렌더링 | L254-262 |
| 모니터링 values git push | L264-283 (hometax 부분 제외하고 분리) |
| ArgoCD Monitoring Applications 생성 (`monitoring-apps.yaml`) | L294-302 |
| Backend ServiceMonitor 적용 | L313-320 |
| PrometheusRule 적용 | L322-328 |

파일 내 태스크 순서:
```
1. loki-values.yaml 렌더링
2. blackbox-values.yaml 렌더링
3. git push — 모니터링 values만 커밋
     (k8s/monitoring/values.yaml, loki-values.yaml, blackbox-values.yaml)
4. kubectl apply -f k8s/argocd/monitoring-apps.yaml
     → monitoring-stack (kube-prometheus-stack)
     → loki-stack
     → blackbox-exporter
     → monitoring-custom
5. kubectl apply -f k8s/monitoring/custom/backend-servicemonitor.yaml
6. kubectl apply -f k8s/monitoring/custom/traffic-overload-rules.yaml
```

> 실행 선행 조건: ArgoCD가 설치되어 있어야 함 (7단계 완료 후)
> git push 시 `-e argocd_username=... -e argocd_pat=...` 필요

### 4-2. `11_setup-k8s-resources.yml` 수정

L244~L328 태스크 삭제.
L264의 git push에서 모니터링 values 3개 라인 제거, hometax values만 남긴다.

```yaml
# 변경 전 git add (L276-280)
git add k8s/charts/hometax/values.yaml \
        k8s/monitoring/values.yaml \
        k8s/monitoring/loki-values.yaml \
        k8s/monitoring/blackbox-values.yaml

# 변경 후 git add
git add k8s/charts/hometax/values.yaml
```

### 4-3. `12_install-monitoring-agents.yml` 주석 보강

현재 L13 한 줄 주석을 아래와 같이 보강해 K8s 노드 제외 의도를 명확히 한다.

```yaml
# 변경 전
- name: Install Monitoring Agents (Node Exporter & Promtail)
  # 설치 대상 그룹: K8s 워커/마스터 노드를 제외한 순수 VM 기반 인프라 노드들
  hosts: db, proxy, bastion, storage

# 변경 후
- name: Install Monitoring Agents (Node Exporter & Promtail)
  # [대상] K8s 클러스터 외부 VM 전용 (db, proxy, bastion, storage)
  # K8s 노드(app-01, app-02, monitoring-01, cp-01)는 제외
  #   → kube-prometheus-stack DaemonSet이 해당 노드의 Node Exporter를 담당
  #   → 이 플레이북을 K8s 노드 그룹에 추가하면 Node Exporter 이중 실행 발생
  hosts: db, proxy, bastion, storage
```

### 4-4. `site.yml` 수정

```yaml
# 변경 전
- import_playbook: 12_install-monitoring-agents.yml

# 변경 후
- import_playbook: 12_install-monitoring-agents.yml
- import_playbook: 14_deploy-monitoring-stack.yml    # 신규 추가
```

---

## 5. 변경 후 모니터링 대상 호스트 정리

```
[VM 레이어]  12_install-monitoring-agents.yml
  db-01, db-02     → Node Exporter + Promtail + Postgres Exporter (systemd)
  proxy-01, proxy-02 → Node Exporter + Promtail (systemd)
  bastion-01       → Node Exporter + Promtail (systemd)
  storage-01       → Node Exporter + Promtail (systemd)

[K8s 레이어]  14_deploy-monitoring-stack.yml (ArgoCD DaemonSet)
  app-01, app-02, monitoring-01, cp-01
                   → Node Exporter DaemonSet + Promtail DaemonSet

두 레이어 간 대상 호스트 겹침 없음 → Node Exporter 이중 실행 없음
```

---

## 6. 적용 순서

| 순서 | 작업 |
|------|------|
| 1 | `14_deploy-monitoring-stack.yml` 신규 파일 생성 (11번에서 L244~L328 이동) |
| 2 | `11_setup-k8s-resources.yml` L264 git push에서 monitoring values 3줄 제거 |
| 3 | `11_setup-k8s-resources.yml` L244~L328 태스크 삭제 |
| 4 | `12_install-monitoring-agents.yml` hosts 주석 보강 |
| 5 | `site.yml` 에 14번 import 추가 |
| 6 | `ansible-playbook site.yml --check` dry-run 검증 |
