# Subdomain Routing 전환 가이드

## 개요

기존 경로 기반(`core-flow.site/admin`) 접근을 서브도메인 기반으로 전환하고,
ArgoCD UI를 외부에 노출한다.

| 서비스 | 변경 전 | 변경 후 |
|--------|---------|---------|
| Grafana | `https://core-flow.site/admin` + IP whitelist | `https://grafana.core-flow.site` |
| ArgoCD | 노출 없음 | `https://argocd.core-flow.site` |

---

## 트래픽 흐름

```
클라이언트
  ↓ DNS
Route53 A 레코드 (grafana/argocd.core-flow.site → 13.192.125.221)
  ↓ :443
HAProxy (proxy-01) — TLS 종단, X-Real-IP 주입
  ↓ NodePort 31080
ingress-nginx — Host 헤더 기반 L7 라우팅
  ↓
Grafana Service (monitoring ns) / ArgoCD Server (argocd ns)
```

---

## 변경 파일

### k8s/monitoring/custom/grafana-ingress.yaml
- host: `core-flow.site` → `grafana.core-flow.site`
- path: `/admin` → `/`
- `whitelist-source-range` annotation 제거 (팀원 재택 환경 대응)
- `serve_from_sub_path` 불필요하여 제거

### k8s/monitoring/values.yaml
- `grafana.ini.server.domain`: `core-flow.site` → `grafana.core-flow.site`
- `grafana.ini.server.root_url`: `https://core-flow.site/admin` → `https://grafana.core-flow.site`
- `serve_from_sub_path: true` 제거

### k8s/argocd/argocd-ingress.yaml (신규)
- host: `argocd.core-flow.site`
- ArgoCD 서버 HTTPS 백엔드 대응: `backend-protocol: HTTPS`, `proxy-ssl-verify: off`
- `k8s/argocd/` 하위 파일은 ArgoCD가 자체 관리하지 않으므로 **수동 apply 필요**

### ansible/13_install-haproxy.yml
- certbot 신규 발급: `*.core-flow.site` SAN 추가
- certbot 확장 로직 추가: 기존 인증서에 wildcard SAN 누락 시 `--expand` 자동 실행
- HAProxy PEM 재생성 조건 명시 (신규 발급 / expand / PEM 없을 때)
- HAProxy reload 트리거에 인증서 변경 조건 추가

### k8s/ingress-nginx/values.yaml
- `publish-status-address` EIP 하드코딩 TODO 주석 추가 (하단 알려진 이슈 참고)

---

## 머지 후 수동 작업

### 1. Route53 A 레코드 추가 (AWS 콘솔)
```
grafana.core-flow.site  →  13.192.125.221
argocd.core-flow.site   →  13.192.125.221
```

### 2. ArgoCD 앱 정의 갱신 (automation 서버)
```bash
kubectl apply -f k8s/argocd/monitoring-apps.yaml
kubectl apply -f k8s/argocd/ingress-apps.yaml
```

### 3. ArgoCD ingress 수동 apply
```bash
kubectl apply -f k8s/argocd/argocd-ingress.yaml
```

### 4. HAProxy 와일드카드 인증서 발급
```bash
cd ansible
ansible-playbook -i inventory/hosts.ini 13_install-haproxy.yml
```
- 기존 인증서가 있으면 `--expand`로 자동 처리됨
- 완료 후 `https://grafana.core-flow.site`, `https://argocd.core-flow.site` 접속 확인

---

## 알려진 이슈

### proxy-01 EIP 하드코딩 (`k8s/ingress-nginx/values.yaml`)

```yaml
publish-status-address: "18.177.73.235"  # 실제 현재 EIP: 13.192.125.221
```

`publish-status-address`는 ArgoCD가 베어메탈 환경에서 Ingress를 Progressing으로
멈추지 않도록 EXTERNAL-IP 필드에 값을 채우는 용도로, 실제 트래픽 라우팅과 무관하다.
EIP가 변경될 때마다 수동 업데이트가 필요한 구조이므로 별도 이슈로 개선 예정.

- **영향**: `kubectl get ingress`의 EXTERNAL-IP 표시가 틀리게 나옴
- **실제 트래픽**: 영향 없음 (Route53이 올바른 IP를 가리키면 정상 동작)
- **개선 방향**: Terraform output으로 EIP를 관리하고 values.yaml에 주입하는 방식 검토
