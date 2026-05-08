# 모니터링 스택 설치 및 트러블슈팅 기록

## 1. 개요

- **목적**: K8s 클러스터 및 인프라 전체에 대한 메트릭/로그/헬스체크 모니터링 구성
- **설치 방식**: ArgoCD GitOps (Helm multi-source — 공식 차트 + Git values)
- **배포 대상**: 전용 monitoring 워커 노드 (10.0.50.71, `dedicated=monitoring:NoSchedule` taint)
- **네임스페이스**: `monitoring`
- **브랜치**: `feat/monitoring`

### 설치 컴포넌트

| 컴포넌트 | Helm 차트 | 버전 | 역할 |
|----------|-----------|------|------|
| kube-prometheus-stack | prometheus-community | 51.2.0 | Prometheus, Grafana, Alertmanager, Node Exporter, kube-state-metrics |
| loki-stack | grafana | 2.9.11 | Loki (로그 수집), Promtail (DaemonSet) |
| prometheus-blackbox-exporter | prometheus-community | 8.2.0 | 엔드포인트 헬스체크 (HAProxy 등) |
| local-path-provisioner | rancher | 0.0.27 | hostPath 기반 PV 프로비저닝 |

---

## 2. 사전 조건

- K8s 클러스터 동작 중 (master + worker1 + worker2)
- ArgoCD 설치 완료 (NodePort 30443)
- Harbor 레지스트리 동작 중 (10.0.40.201:443, self-signed 인증서)
- `push-images-to-harbor.sh` 스크립트로 모니터링 이미지 17개 Harbor에 push 완료

### Harbor에 push해야 할 이미지 목록

```
quay.io/prometheus/prometheus:v2.47.0
grafana/grafana:10.2.0
quay.io/prometheus/alertmanager:v0.26.0
quay.io/prometheus/node-exporter:v1.6.1
registry.k8s.io/kube-state-metrics/kube-state-metrics:v2.10.0
grafana/loki:2.9.2
grafana/promtail:2.9.2
quay.io/prometheus/blackbox-exporter:v0.24.0
rancher/local-path-provisioner:v0.0.27
busybox:1.36
quay.io/prometheus-operator/prometheus-operator:v0.68.0
quay.io/prometheus-operator/prometheus-config-reloader:v0.68.0
quay.io/kiwigrid/k8s-sidecar:1.25.2
```

---

## 3. 설치 흐름

```
1. monitoring 워커 노드 K8s 조인 (Kubespray scale.yml)
2. local-path-provisioner 설치 (StorageClass)
3. Harbor에 모니터링 이미지 push (push-images-to-harbor.sh)
4. containerd Harbor 인증서 등록 (monitoring 노드)
5. ArgoCD Application 3개 생성 (monitoring-apps.yaml)
6. ArgoCD 자동 sync → 파드 배포
7. E2E 검증 (Grafana 접속, 대시보드 확인)
```

### 3-1. monitoring 워커 노드 추가

```bash
# automation 서버에서 실행
cd ~/kubespray
ansible-playbook -i inventory/mycluster/hosts.yaml scale.yml -b
```

- `k8s/cluster/kubespray-hosts.yaml`에 monitoring 노드 정의 (terraform apply 시 자동 생성)
- 노드 label: `node-role.kubernetes.io/monitoring=true`
- 노드 taint: `dedicated=monitoring:NoSchedule`

### 3-2. local-path-provisioner 설치

EBS CSI Driver가 없는 환경이므로, hostPath 기반 `local-path` StorageClass를 사용합니다.

> **자동화 완료**: `ansible/11_setup-k8s-resources.yml`에 local-path-provisioner 설치 태스크가 추가되었습니다. namespace 생성 직후 StorageClass 존재 여부를 확인하고, 없으면 자동 설치합니다.

```bash
# 수동 실행 시
kubectl apply -f https://raw.githubusercontent.com/rancher/local-path-provisioner/v0.0.27/deploy/local-path-storage.yaml
```

### 3-3. Harbor 이미지 push

```bash
# automation 서버에서 실행
cd ~/2TEAM-Infra
export HARBOR_PASSWORD=Harbor12345
bash k8s/scripts/push-images-to-harbor.sh

# 확인
curl -sk -u admin:Harbor12345 https://10.0.40.201/v2/_catalog | jq
```

### 3-4. containerd Harbor 인증서 등록 (monitoring 노드)

> **자동화 완료**: `ansible/10_configure-docker-registry.yml`의 Play 2 대상에 `monitoring` 그룹이 추가되었습니다. `site.yml` 실행 시 monitoring 노드에도 Harbor containerd 인증서가 자동 등록됩니다.

~~monitoring 노드는 kubespray로 조인 시 containerd Harbor 인증서가 자동 설정되지 않으므로 수동 등록이 필요합니다.~~

```bash
# 수동 실행 시 (자동화 이전 방법)
ssh ubuntu@10.0.50.71 'sudo bash -c "
  mkdir -p /etc/containerd/certs.d/10.0.40.201
  echo | openssl s_client -connect 10.0.40.201:443 -showcerts 2>/dev/null | \
    openssl x509 -outform PEM > /etc/containerd/certs.d/10.0.40.201/ca.crt
  cp /etc/containerd/certs.d/10.0.40.201/ca.crt /usr/local/share/ca-certificates/harbor.crt
  update-ca-certificates
  systemctl restart containerd
"'

# 확인
ssh ubuntu@10.0.50.71 'sudo crictl pull 10.0.40.201/library/blackbox-exporter:v0.24.0'
```

### 3-5. ArgoCD Application 생성

```bash
kubectl apply -f k8s/argocd/monitoring-apps.yaml
```

`monitoring-apps.yaml`은 3개 Application CR을 정의합니다:
- `monitoring-stack` (kube-prometheus-stack)
- `loki-stack`
- `blackbox-exporter`

모두 `syncPolicy.automated` (prune + selfHeal) 설정으로 Git push 시 자동 배포됩니다.

---

## 4. 접속 정보

### Grafana

| 항목 | 값 |
|------|-----|
| ID | `admin` |
| PW | values.yaml의 `grafana.adminPassword` 값 |

```bash
# 1) automation(master)에서 port-forward
kubectl port-forward svc/monitoring-stack-grafana 3000:80 -n monitoring --address 0.0.0.0 &

# 2) 로컬 PC에서 SSH 터널
ssh -i hybrid-cloud-dr-key.pem \
  -J ubuntu@<bastion-EIP> \
  -L 3000:localhost:3000 \
  ubuntu@10.0.50.177

# 3) 브라우저: http://localhost:3000
```

### 등록된 Data Sources

| 이름 | URL | 비고 |
|------|-----|------|
| Prometheus | 자동 등록 (kube-prometheus-stack 내장) | 메트릭 |
| Loki | `http://loki-stack:3100` | 로그 (values.yaml additionalDataSources로 자동 등록) |

---

## 5. 트러블슈팅

### TS-01. Harbor IP 하드코딩 불일치 (10.0.40.111 → 10.0.40.201)

**에러**: `Failed to pull image "10.0.40.111/library/prometheus:v2.47.0"` — connection refused

**원인**: EC2 재부팅 후 NFS/Harbor 서버의 private IP가 `10.0.40.111` → `10.0.40.201`로 변경되었으나, values 파일들이 옛 IP를 하드코딩

**해결**: 3개 values 파일의 Harbor IP 일괄 변경
```
k8s/monitoring/values.yaml
k8s/monitoring/loki-values.yaml
k8s/monitoring/blackbox-values.yaml
```

**커밋**: `b6f31e5`

---

### TS-02. imagePullSecret 이름 불일치

**에러**: `Unable to retrieve some image pull secrets (harbor-pull-secret)`

**원인**: values.yaml에서 `harbor-pull-secret`으로 참조하고 있었으나, Ansible이 실제 생성하는 Secret 이름은 `harbor-secret`

**해결**: `global.imagePullSecrets[0].name`을 `harbor-secret`으로 변경

**커밋**: `b6f31e5`

---

### TS-03. StorageClass `gp3` 미존재

**에러**: PVC가 `Pending` 상태 — `storageclass.storage.k8s.io "gp3" not found`

**원인**: EBS CSI Driver가 설치되어 있지 않은 bare-metal 시뮬레이션 환경

**해결**: `local-path-provisioner` 설치 후 storageClassName을 `gp3` → `local-path`로 변경

**커밋**: `b6f31e5`

---

### TS-04. Docker masked 상태에서 push-images 스크립트 무음 실패

**현상**: `push-images-to-harbor.sh` 실행 시 모든 이미지에 "완료" 출력되지만 Harbor catalog에 이미지 없음

**원인**: master 노드에서 Kubespray가 Docker를 `systemctl mask` 처리 (containerd 전용). 스크립트에 `set -e`가 없어 docker 명령 실패를 무시하고 계속 진행

**해결**:
```bash
sudo systemctl unmask docker
sudo systemctl start docker
# 이후 스크립트 재실행
```

> **자동화 완료**: `push-images-to-harbor.sh`에 `set -e`와 Docker masked 상태 자동 감지/unmask 로직이 추가되었습니다. 스크립트 실행 시 Docker가 masked 상태이면 자동으로 unmask 후 시작합니다.

---

### TS-05. Helm 차트 registry/repository 결합 문제

**에러**: `Failed to pull image "quay.io/10.0.40.201/library/alertmanager:v0.26.0"`

**원인**: kube-prometheus-stack 차트가 이미지 경로를 `{defaultRegistry}/{repository}:{tag}`로 조합. `repository`에 `10.0.40.201/library/alertmanager`를 넣으면 기본 registry(`quay.io/`)가 앞에 붙음

**해결**: `registry`와 `repository`를 분리
```yaml
# Before (잘못됨)
image:
  repository: "10.0.40.201/library/alertmanager"

# After (정상)
image:
  registry: "10.0.40.201"
  repository: library/alertmanager
  tag: "v0.26.0"
```

**커밋**: `cf77705`

> **주의**: 이 패턴은 kube-prometheus-stack 자체 컴포넌트에만 적용됩니다. grafana subchart와 loki-stack chart는 반대 패턴이 필요합니다 (TS-08 참조).

---

### TS-06. Security Group — monitoring → Harbor 443 차단

**에러**: `dial tcp 10.0.40.201:443: i/o timeout` (monitoring 노드에서 Harbor 접근 불가)

**원인**: Storage SG의 443 인바운드에 `app SG`, `automation SG`만 등록. monitoring 노드가 K8s 워커로 추가되었지만 `monitoring SG`가 누락

**해결**: AWS 콘솔에서 수동 추가 후 Terraform 담당자에게 코드 반영 요청

| 대상 SG | 방향 | 포트 | 소스/대상 | 설명 |
|---------|------|------|-----------|------|
| `Hybrid-Cloud-DR-sg-storage` | Inbound | 443/TCP | `..sg-monitoring` | **필수** — Harbor 이미지 pull |
| `Hybrid-Cloud-DR-sg-automation` | Inbound | 6443/TCP | `..sg-monitoring` | 권장 — kubelet → API server |
| `Hybrid-Cloud-DR-sg-monitoring` | Inbound | 10250/TCP | `..sg-automation` | 권장 — kubectl logs/exec |
| `Hybrid-Cloud-DR-sg-monitoring` | In/Out | 4789/UDP | 10.0.0.0/16 | 권장 — Calico VXLAN |
| `Hybrid-Cloud-DR-sg-monitoring` | Outbound | 6443/TCP | `..sg-automation` | 권장 — kubelet → API server |

**검증**:
```bash
ssh ubuntu@10.0.50.71 'curl -sk --connect-timeout 5 https://10.0.40.201/v2/_catalog'
# → {"errors":[{"code":"UNAUTHORIZED",...}]} = 네트워크 연결 성공
```

---

### TS-07. containerd Harbor 인증서 미설정 (monitoring 노드)

**에러**: `x509: certificate signed by unknown authority` (또는 이미지 pull 실패)

**원인**: `ansible/10_configure-docker-registry.yml`의 containerd 인증서 등록 대상이 `workers` 그룹뿐이며, monitoring 노드는 `[workers]`에 포함되지 않음

**해결**: monitoring 노드에 수동으로 Harbor CA 인증서 등록 (3-4절 참조)

**근본 해결**: `ansible/10_configure-docker-registry.yml`의 대상 호스트에 `monitoring` 그룹 추가 필요

---

### TS-08. grafana/loki subchart — registry 필드 무시

**에러**: `Failed to pull image "docker.io/library/grafana:10.2.0"` — pull access denied

**원인**: kube-prometheus-stack의 grafana subchart와 loki-stack chart는 `image.registry` 필드를 지원하지 않음. `registry`를 무시하고 `repository` 값만 사용하여 기본 registry `docker.io`가 적용됨

**해결**: 해당 subchart들은 `repository`에 전체 경로를 포함
```yaml
# grafana subchart (values.yaml)
grafana:
  image:
    repository: "10.0.40.201/library/grafana"   # registry 필드 없이 전체 경로
    tag: "10.2.0"
  sidecar:
    image:
      repository: "10.0.40.201/library/k8s-sidecar"
      tag: "1.25.2"

# loki-stack (loki-values.yaml)
loki:
  image:
    repository: "10.0.40.201/library/loki"
    tag: "2.9.2"
```

**커밋**: `1bb91d4`

> **핵심**: Helm 차트마다 image 설정 방식이 다릅니다.
> - kube-prometheus-stack 자체 컴포넌트: `registry` + `repository` 분리 (TS-05)
> - grafana subchart, loki-stack: `repository`에 전체 경로 포함 (TS-08)

---

### TS-09. ArgoCD Application 삭제 후 고아 리소스 잔존

**현상**: `kubectl delete application <name> -n argocd` 실행 후 monitoring 네임스페이스의 Pod, Service, PVC 등이 삭제되지 않음

**원인**: ArgoCD가 sync 실패 상태에서 cascade delete를 정상 수행하지 못함

**해결**: 네임스페이스 전체 삭제 후 재생성
```bash
kubectl delete namespace monitoring
# Terminating 완료 대기
kubectl get ns monitoring  # NotFound 확인

# 클러스터 범위 잔여 리소스 정리
kubectl delete clusterrole,clusterrolebinding -l app.kubernetes.io/instance=monitoring-stack
kubectl delete clusterrole,clusterrolebinding -l app.kubernetes.io/instance=loki-stack
kubectl delete clusterrole,clusterrolebinding -l app.kubernetes.io/instance=blackbox-exporter

# Application 재생성
kubectl apply -f k8s/argocd/monitoring-apps.yaml
```

---

## 5-1. 누락 작업 보완

초기 모니터링 스택 구축 시 아래 3개 설정이 누락되어, K8s 클러스터 노드(4개)만 메트릭 수집이 되고 외부 VM(DB, Proxy, Bastion, Storage)은 Grafana에 표시되지 않는 상태였습니다.

### 누락 1: 외부 VM Node Exporter 스크레이핑 설정

**현상**: `12_install-monitoring-agents.yml`로 외부 VM에 Node Exporter를 설치했으나, Prometheus에 스크레이핑 설정이 없어 Grafana Node Exporter 대시보드에 K8s 노드 4개만 표시

**원인**: `values.yaml`에 `additionalScrapeConfigs`가 없어 Prometheus가 외부 VM의 9100 포트를 수집하지 않음

**해결**: `k8s/monitoring/values.yaml`의 `prometheus.prometheusSpec.additionalScrapeConfigs`에 외부 VM 6대의 Node Exporter target 추가
- DB: `10.0.20.27:9100`, `10.0.21.18:9100`
- Proxy: `10.0.1.78:9100`, `10.0.3.17:9100`
- Bastion: `10.0.2.240:9100`
- Storage: `10.0.40.201:9100`

### 누락 2: PostgreSQL Exporter 미설치

**현상**: DB 커넥션 수, 레플리케이션 지연, 쿼리 성능 등 PostgreSQL 전용 메트릭을 수집할 수단이 없음

**원인**: Node Exporter는 OS 레벨 메트릭만 수집하며, PostgreSQL 내부 메트릭을 위해서는 별도의 postgres_exporter가 필요

**해결**:
- `ansible/12_install-monitoring-agents.yml`에 PostgreSQL Exporter(v0.15.0) 설치 play 추가 (대상: `db` 그룹)
- `ansible/templates/postgres_exporter.service.j2` systemd 서비스 템플릿 생성
- `values.yaml`의 `additionalScrapeConfigs`에 postgres-exporter job 추가 (포트 9187)
- SG: DB SG ingress 9187 from monitoring SG, monitoring SG egress 9187 to DB — 이미 열림

### 누락 3: Loki NodePort 미노출

**현상**: 외부 VM의 Promtail이 `http://10.0.50.71:31000`으로 로그를 push하지만, Loki Service가 ClusterIP 타입이라 외부에서 접근 불가

**원인**: `loki-values.yaml`에 Service 타입 설정이 없어 기본값 ClusterIP 적용

**해결**: `k8s/monitoring/loki-values.yaml`에 `loki.service.type: NodePort`, `nodePort: 31000` 설정 추가

---

## 6. 관련 파일

| 파일 | 역할 |
|------|------|
| `k8s/monitoring/values.yaml` | kube-prometheus-stack Helm values |
| `k8s/monitoring/loki-values.yaml` | loki-stack Helm values |
| `k8s/monitoring/blackbox-values.yaml` | blackbox-exporter Helm values |
| `k8s/argocd/monitoring-apps.yaml` | ArgoCD Application CR 3개 (multi-source) |
| `k8s/scripts/push-images-to-harbor.sh` | Harbor 이미지 push 스크립트 |
| `k8s/cluster/kubespray-hosts.yaml` | Kubespray 인벤토리 (monitoring 노드 정의) |
| `ansible/10_configure-docker-registry.yml` | containerd/Docker Harbor 인증서 등록 |
| `ansible/11_setup-k8s-resources.yml` | K8s 리소스 설치 자동화 (monitoring-apps 포함) |
| `ansible/12_install-monitoring-agents.yml` | Node Exporter + Promtail + PostgreSQL Exporter 설치 |
| `ansible/templates/postgres_exporter.service.j2` | PostgreSQL Exporter systemd 서비스 템플릿 |
| `terraform/onpre/security_groups.tf` | AWS Security Group 규칙 |

---

## 7. 참고사항

- `monitoring-apps.yaml`의 `targetRevision`이 현재 `feat/monitoring`으로 설정됨 — main 머지 후 `main`으로 변경 필요
- ~~`push-images-to-harbor.sh`에 `set -e` 미적용 — Docker 오류 시 무음 실패 위험~~ → `set -e` 및 Docker unmask 자동화 적용 완료
- ~~`ansible/10_configure-docker-registry.yml`의 containerd 인증서 등록 대상에 `monitoring` 그룹 추가 필요~~ → monitoring 그룹 추가 완료
- Grafana adminPassword가 values.yaml에 평문 저장됨 — Vault 연동 권장
- blackbox-exporter의 HAProxy target IP (`10.0.1.78`, `10.0.3.17`)는 EC2 재부팅 시 변경될 수 있음
