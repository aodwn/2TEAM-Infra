# ArgoCD 개선 작업 기록 (2026-04)

## 1. 개요

- **브랜치**: `fix/argocd-improve`
- **작업일**: 2026-04-18
- **목적**: ArgoCD 운영 안전성 강화, GitHub Webhook 연동, 배포 이벤트 알람 추가

---

## 2. 변경 사항 요약

### 2-1. nts-dr `prune: false` 변경
**파일**: `k8s/argocd/application.yaml`

`prune: true` 상태에서는 `k8s/charts/hometax/templates/` 파일을 실수로 삭제하고 push하면 운영 Deployment가 클러스터에서 자동 제거된다. 서비스 중단으로 직결되므로 `false`로 변경.

> 모니터링 앱(loki, blackbox, monitoring-custom, monitoring-stack)은 GitOps로 완전 관리해도 안전하므로 `prune: true` 유지.

---

### 2-2. ServerSideApply 일관성 확보
**파일**: `k8s/argocd/monitoring-apps.yaml`

`monitoring-stack`, `ingress-nginx`에만 `ServerSideApply=true`가 설정되어 있었고 `loki-stack`, `blackbox-exporter`, `monitoring-custom`은 누락 상태였다. CRD annotation 크기 초과 시 sync 실패 위험이 있어 전체 모니터링 앱에 통일 적용.

---

### 2-3. GitHub Webhook 연동
**파일**: `k8s/argocd/values.yaml.j2`, `ansible/11_setup-k8s-resources.yml`

기존 3분 폴링 방식을 Webhook으로 전환. CI가 `image-tags.yaml` push 완료 후 즉시 ArgoCD sync가 트리거된다.

**구성 요소**:
- `argocd-cm`: `timeout.reconciliation: "0"` (폴링 비활성화)
- `argocd-secret`: `webhook.github.secret` 등록
- GitHub repo: `https://argocd.core-flow.site/api/webhook` Webhook 등록

**Ansible 재실행 시 webhook secret 주입**:
```bash
ansible-playbook -i inventory/hosts.ini 11_setup-k8s-resources.yml \
  -e "argocd_username=<GitHub 계정>" \
  -e "argocd_pat=<PAT>" \
  -e "argocd_webhook_secret=<GitHub Webhook에 등록한 값>"
```

---

### 2-4. ArgoCD Notifications → Slack 연동
**파일**: `k8s/argocd/values.yaml.j2`

Alertmanager(인프라 이상 알람)와 보완 관계로, **배포 이벤트** 알람을 동일 Slack 채널(`#monitoring-alerts`)로 전송.

| 알람 종류 | 발송 주체 | 트리거 |
|---|---|---|
| NodeDown, DiskHigh 등 | Alertmanager | 인프라 이상 감지 |
| 배포 성공 / 배포 실패 | ArgoCD Notifications | sync 완료/에러 |

기존 `slack_webhook_url` 변수 재활용. Ansible Helm upgrade 시 자동 적용.

> **적용 확인 필요**: Helm upgrade 후 ArgoCD Notifications 컨트롤러 재시작 및 Slack 수신 테스트 필요.

---

## 3. 적용 순서

```
1. argocd.core-flow.site 서브도메인 PR 머지
2. 이 PR(fix/argocd-improve) 머지
3. Ansible 재실행 (argocd_webhook_secret 변수 포함)
4. GitHub Webhook 등록 확인 (Settings → Webhooks → Recent Deliveries)
5. Slack #monitoring-alerts 채널에서 배포 알람 수신 확인
```

---

## 4. 향후 작업 (미포함)

### ApplicationSet (EKS 연동 시)

EKS를 상시 트래픽 + DR 용도로 붙일 경우, ApplicationSet으로 온프레미스/EKS 두 클러스터에 동일 앱을 동시 배포 관리.

```yaml
kind: ApplicationSet
spec:
  generators:
    - list:
        elements:
          - cluster: onprem
          - cluster: eks
  template:
    spec:
      destination:
        server: '{{cluster.server}}'
```

### Alertmanager IP → 노드명 변환

`NodeDown` 알람에서 `10.0.1.56:9100` 대신 `proxy-01 (10.0.1.56:9100)` 형식으로 표시.
`additionalScrapeConfigs`에 개별 `node_name` 레이블 추가 필요.
