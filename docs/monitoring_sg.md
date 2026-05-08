# 모니터링 Security Group 규칙 현황

모니터링 스택(Prometheus, Grafana, Loki, Alertmanager) 운영에 필요한 SG 규칙을 정리합니다.

> **참고**: Terraform 코드는 `terraform/onpre/security_groups.tf`에 위치합니다.

---

## 1. 메트릭 수집 (Prometheus → 외부 VM)

Prometheus가 각 계층의 Node Exporter(9100), PostgreSQL Exporter(9187)를 스크레이핑합니다.

### 1-1. monitoring SG — Outbound (Prometheus 스크레이핑 egress)

| 포트 | 대상 | 설명 | Terraform 상태 |
|------|------|------|---------------|
| 9100/TCP | proxy 서브넷 (10.0.1.0/24, 10.0.3.0/24) | Proxy Node Exporter | Terraform 반영 완료 |
| 9100/TCP | app 서브넷 (10.0.10.0/24, 10.0.11.0/24) | App Node Exporter | Terraform 반영 완료 |
| 9100/TCP | db 서브넷 (10.0.20.0/24, 10.0.21.0/24) | DB Node Exporter | Terraform 반영 완료 |
| 9187/TCP | db 서브넷 (10.0.20.0/24, 10.0.21.0/24) | PostgreSQL Exporter | Terraform 반영 완료 |
| 9100/TCP | storage 서브넷 (10.0.40.0/24) | Storage Node Exporter | Terraform 반영 완료 |
| 9100/TCP | management 서브넷 (10.0.50.0/24) | Monitoring/Automation Node Exporter | Terraform 반영 완료 |
| 9100/TCP | bastion 서브넷 (10.0.2.0/24) | Bastion Node Exporter | **수동 추가 완료 — Terraform 반영 필요** |

### 1-2. 대상 SG — Inbound (스크레이핑 수신 허용)

| 대상 SG | 포트 | 소스 | 설명 | Terraform 상태 |
|---------|------|------|------|---------------|
| `sg-proxy` | 9100/TCP | `sg-monitoring` | Proxy Node Exporter | Terraform 반영 완료 |
| `sg-app` | 9100/TCP | `sg-monitoring` | App Node Exporter | Terraform 반영 완료 |
| `sg-db` | 9100/TCP | `sg-monitoring` | DB Node Exporter | Terraform 반영 완료 |
| `sg-db` | 9187/TCP | `sg-monitoring` | PostgreSQL Exporter | Terraform 반영 완료 |
| `sg-storage` | 9100/TCP | `sg-monitoring` | Storage Node Exporter | Terraform 반영 완료 |
| `sg-automation` | 9100/TCP | `sg-monitoring` | Control Plane Node Exporter | Terraform 반영 완료 |
| `sg-bastion` | 9100/TCP | `sg-monitoring` | Bastion Node Exporter | **수동 추가 완료 — Terraform 반영 필요** |

---

## 2. 로그 수집 (외부 VM Promtail → Loki NodePort)

외부 VM의 Promtail이 monitoring 노드의 Loki NodePort(31000)로 로그를 push합니다.

### 2-1. monitoring SG — Inbound (Loki NodePort 수신)

| 대상 SG | 포트 | 소스 | 설명 | Terraform 상태 |
|---------|------|------|------|---------------|
| `sg-monitoring` | 31000/TCP | `sg-db` | DB Promtail → Loki | **수동 추가 완료 — Terraform 반영 필요** |
| `sg-monitoring` | 31000/TCP | `sg-proxy` | Proxy Promtail → Loki | **수동 추가 완료 — Terraform 반영 필요** |
| `sg-monitoring` | 31000/TCP | `sg-bastion` | Bastion Promtail → Loki | **수동 추가 완료 — Terraform 반영 필요** |
| `sg-monitoring` | 31000/TCP | `sg-storage` | Storage Promtail → Loki | **수동 추가 완료 — Terraform 반영 필요** |

### 2-2. 외부 VM SG — Outbound (Promtail push egress)

| 대상 SG | 포트 | 대상 | 설명 | Terraform 상태 |
|---------|------|------|------|---------------|
| `sg-db` | 31000/TCP | management 서브넷 (10.0.50.0/24) | DB → Loki push | **수동 추가 완료 — Terraform 반영 필요** |
| `sg-proxy` | 31000/TCP | management 서브넷 (10.0.50.0/24) | Proxy → Loki push | **수동 추가 완료 — Terraform 반영 필요** |
| `sg-bastion` | 31000/TCP | management 서브넷 (10.0.50.0/24) | Bastion → Loki push | **수동 추가 완료 — Terraform 반영 필요** |
| `sg-storage` | 31000/TCP | management 서브넷 (10.0.50.0/24) | Storage → Loki push | **수동 추가 완료 — Terraform 반영 필요** |

---

## 3. Ansible 에이전트 설치 (automation → 외부 VM SSH)

`12_install-monitoring-agents.yml` 실행 시 automation 노드가 외부 VM에 SSH 접근합니다.

### automation SG — Outbound

| 포트 | 대상 | 설명 | Terraform 상태 |
|------|------|------|---------------|
| 22/TCP | app 서브넷 | App 노드 SSH | Terraform 반영 완료 |
| 22/TCP | proxy 서브넷 | Proxy 노드 SSH | Terraform 반영 완료 |
| 22/TCP | db 서브넷 | DB 노드 SSH | Terraform 반영 완료 |
| 22/TCP | storage 서브넷 | Storage 노드 SSH | Terraform 반영 완료 |
| 22/TCP | bastion 서브넷 (10.0.2.0/24) | Bastion 노드 SSH | **수동 추가 완료 — Terraform 반영 필요** |

### 대상 SG — Inbound

| 대상 SG | 포트 | 소스 | Terraform 상태 |
|---------|------|------|---------------|
| `sg-proxy` | 22/TCP | `sg-automation` | Terraform 반영 완료 |
| `sg-bastion` | 22/TCP | `sg-automation` | **수동 추가 완료 — Terraform 반영 필요** |

---

## 4. Harbor 이미지 pull (monitoring → storage)

monitoring 노드가 K8s 워커로서 Harbor에서 컨테이너 이미지를 pull합니다.

| 대상 SG | 방향 | 포트 | 소스 | Terraform 상태 |
|---------|------|------|------|---------------|
| `sg-storage` | Inbound | 443/TCP | `sg-monitoring` | **수동 추가 완료 — Terraform 반영 필요** |

---

## 5. K8s 노드 간 통신 (monitoring ↔ automation)

monitoring 노드가 K8s 워커로 참여하면서 필요한 control plane ↔ worker 통신입니다.

| 대상 SG | 방향 | 포트 | 소스 | 설명 | Terraform 상태 |
|---------|------|------|------|------|---------------|
| `sg-automation` | Inbound | 6443/TCP | `sg-monitoring` | kubelet → API server | **수동 추가 완료 — Terraform 반영 필요** |
| `sg-monitoring` | Inbound | 10250/TCP | `sg-automation` | API server → kubelet (logs/exec) | **수동 추가 완료 — Terraform 반영 필요** |
| `sg-monitoring` | In/Out | 4789/UDP | VPC CIDR | Calico VXLAN overlay | **수동 추가 완료 — Terraform 반영 필요** |

---

## 6. UI 접속 (bastion → monitoring)

Grafana/Prometheus UI는 bastion SSH 터널을 통해서만 접속합니다.

| 대상 SG | 방향 | 포트 | 소스 | 설명 | Terraform 상태 |
|---------|------|------|------|------|---------------|
| `sg-monitoring` | Inbound | 3000/TCP | `sg-bastion` | Grafana UI | Terraform 반영 완료 |
| `sg-monitoring` | Inbound | 9090/TCP | `sg-bastion` | Prometheus UI | Terraform 반영 완료 |
| `sg-bastion` | Outbound | 3000/TCP | management 서브넷 | Grafana 터널 | Terraform 반영 완료 |
| `sg-bastion` | Outbound | 9090/TCP | management 서브넷 | Prometheus 터널 | Terraform 반영 완료 |

---

## 요약: Terraform 반영 필요 항목

| # | 대상 SG | 방향 | 포트 | 소스/대상 | 용도 |
|---|---------|------|------|-----------|------|
| 1 | `sg-monitoring` | Outbound | 9100/TCP | bastion 서브넷 (10.0.2.0/24) | Bastion Node Exporter 스크레이핑 |
| 2 | `sg-bastion` | Inbound | 9100/TCP | `sg-monitoring` | Bastion Node Exporter 수신 허용 |
| 3 | `sg-monitoring` | Inbound | 31000/TCP | `sg-db`, `sg-proxy`, `sg-bastion`, `sg-storage` | Loki NodePort 수신 |
| 4 | `sg-db` | Outbound | 31000/TCP | management 서브넷 (10.0.50.0/24) | Promtail → Loki push |
| 5 | `sg-proxy` | Outbound | 31000/TCP | management 서브넷 (10.0.50.0/24) | Promtail → Loki push |
| 6 | `sg-bastion` | Outbound | 31000/TCP | management 서브넷 (10.0.50.0/24) | Promtail → Loki push |
| 7 | `sg-storage` | Outbound | 31000/TCP | management 서브넷 (10.0.50.0/24) | Promtail → Loki push |
| 8 | `sg-bastion` | Inbound | 22/TCP | `sg-automation` | Ansible 에이전트 설치 |
| 9 | `sg-automation` | Outbound | 22/TCP | bastion 서브넷 (10.0.2.0/24) | Ansible SSH |
| 10 | `sg-storage` | Inbound | 443/TCP | `sg-monitoring` | Harbor 이미지 pull |
| 11 | `sg-automation` | Inbound | 6443/TCP | `sg-monitoring` | K8s API server |
| 12 | `sg-monitoring` | Inbound | 10250/TCP | `sg-automation` | kubelet API |
| 13 | `sg-monitoring` | In/Out | 4789/UDP | VPC CIDR | Calico VXLAN |
