# 자동화 점검 문서 인덱스

> 점검일: 2026-04-17  
> 브랜치: `fix/automation-infra`

## 구성

| 파일 | 대상 | 담당 |
|------|------|------|
| [infra-check.md](./infra-check.md) | K8s, PostgreSQL, NFS, Harbor | 팀원 |
| [haproxy-check.md](./haproxy-check.md) | HAProxy, Let's Encrypt, ingress-nginx | 본인 |
| [argocd-check.md](./argocd-check.md) | ArgoCD 설치 자동화, Application CR | 본인 |
| [monitoring-check.md](./monitoring-check.md) | Prometheus, Grafana, Loki, Blackbox | 본인 |

## 우선순위 요약

### 🔴 즉시 수정 필요

| # | 파일 | 항목 |
|---|------|------|
| 1 | argocd-check.md | `ingress-apps.yaml` apply 태스크 누락 (`11_setup-k8s-resources.yml`) |
| 2 | argocd-check.md | values git push → ArgoCD Application 생성 순서 역전 |
| 3 | haproxy-check.md | proxy-02 HA 미구현 (proxy-01 단일 장애점) |

### ⚠️ 단기 수정 필요

| # | 파일 | 항목 |
|---|------|------|
| 4 | monitoring-check.md | Blackbox ServiceMonitor `release: prometheus` → `monitoring-stack` 레이블 불일치 |
| 5 | argocd-check.md | `harbor-01` 호스트명 → `storage-01`로 통일 |
| 6 | infra-check.md | `s3_bucket` 이름 불일치 (`all.yml` vs CLAUDE.md) |
| 7 | infra-check.md | Harbor 재설치 idempotency 없음 |
| 8 | infra-check.md | `library` Harbor 프로젝트 자동 생성 누락 |
| 9 | haproxy-check.md | IAM Role 부착 사전 검증 없음 |
| 10 | monitoring-check.md | Grafana whitelist 단일 IP — 팀원 접근 불가 |

### ℹ️ 개선 권장

| # | 파일 | 항목 |
|---|------|------|
| 11 | infra-check.md | 민감 정보 평문 (`all.yml`) — Vault 이관 예정 |
| 12 | infra-check.md | `pg_basebackup` `no_log` 누락 |
| 13 | haproxy-check.md | healthcheck `/healthz` NodePort 경유 실제 동작 미검증 |
| 14 | argocd-check.md | `argocd_pat` 미전달 시 silent skip |
