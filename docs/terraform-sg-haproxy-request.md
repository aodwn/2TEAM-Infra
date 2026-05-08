# HAProxy 개통 과정 — AWS 보안 그룹 수동 추가 내역 및 Terraform 코드화 가이드

> 작성: 인프라팀 (HAProxy / K8s 세팅 담당)
> 브랜치: `feat/haproxy-setup`
> 관련 트러블슈팅: `docs/haproxy_trouble_shooting.md` 8~14번 항목

HAProxy + ingress-nginx + K8s 전체 경로를 개통하는 과정에서 AWS 콘솔로 수동 추가한 보안 그룹 규칙 내역과, 이를 `terraform/onpre/security_groups.tf`에 반영하는 방법을 정리한다.

---

## 1. proxy-sg — TCP 31080 아웃바운드 추가

### 수동 추가 내용 (콘솔)
- **SG**: Hybrid-Cloud-DR-sg-proxy
- **방향**: outbound
- **프로토콜/포트**: TCP 31080
- **대상**: 10.0.10.0/24, 10.0.11.0/24 (K8s 워커 서브넷)
- **목적**: HAProxy → ingress-nginx NodePort (HTTP)
- **트러블슈팅**: TS-08 — 503 해결

### 배경
기존 Terraform 코드(`proxy_to_app_nodeport_egress`, `app_from_proxy_nodeport_ingress`)가 포트 **30080**으로 작성되어 있으나, 실제 ingress-nginx NodePort는 **31080** (`k8s/ingress-nginx/values.yaml` 기준). 포트 불일치로 인해 HAProxy → ingress-nginx 경로가 차단되어 503 발생.

### Terraform 코드화 방법
`security_groups.tf`의 기존 두 규칙 포트를 30080 → 31080으로 수정:

```hcl
# 기존: proxy_to_app_nodeport_egress (30080 → 31080으로 수정)
resource "aws_security_group_rule" "proxy_to_app_nodeport_egress" {
  type                     = "egress"
  description              = "ingress-nginx NodePort/31080 (HTTP) from proxy SG"
  from_port                = 31080
  to_port                  = 31080
  protocol                 = "tcp"
  security_group_id        = aws_security_group.proxy.id
  source_security_group_id = aws_security_group.app.id
}

# 기존: app_from_proxy_nodeport_ingress (30080 → 31080으로 수정)
resource "aws_security_group_rule" "app_from_proxy_nodeport_ingress" {
  type                     = "ingress"
  description              = "ingress-nginx NodePort/31080 (HTTP) from proxy SG only"
  from_port                = 31080
  to_port                  = 31080
  protocol                 = "tcp"
  security_group_id        = aws_security_group.app.id
  source_security_group_id = aws_security_group.proxy.id
}
```

> `terraform apply` 후 콘솔에서 수동 추가한 CIDR 기반 31080 규칙(설명: `temp-test`)은 수동 삭제 필요.

---

## 2. monitoring-sg — Calico VXLAN 및 K8s API 규칙 추가

### 수동 추가 내용 (콘솔)
- **SG**: Hybrid-Cloud-DR-sg-monitoring

| 방향 | 프로토콜 | 포트 | 소스/대상 | 목적 | 트러블슈팅 |
|---|---|---|---|---|---|
| inbound | UDP | 4789 | 10.0.0.0/16 | Calico VXLAN — worker → monitoring | TS-11 (504 해결) |
| outbound | TCP | 6443 | 10.0.50.0/24 | Calico CNI → K8s API (control plane) | TS-10 (Init:0/1 해결) |
| outbound | UDP | 4789 | 10.0.0.0/16 | Calico VXLAN — monitoring → worker | TS-11 (504 해결) |

### Terraform 코드화 방법
`security_groups.tf` 하단 독립 규칙 블록에 추가:

```hcl
# monitoring-sg Calico VXLAN inbound (UDP 4789)
resource "aws_security_group_rule" "monitoring_calico_vxlan_ingress" {
  type              = "ingress"
  description       = "Calico VXLAN (UDP 4789) from VPC - pod-to-pod overlay network"
  from_port         = 4789
  to_port           = 4789
  protocol          = "udp"
  security_group_id = aws_security_group.monitoring.id
  cidr_blocks       = [var.vpc_cidr]
}

# monitoring-sg Calico VXLAN outbound (UDP 4789)
resource "aws_security_group_rule" "monitoring_calico_vxlan_egress" {
  type              = "egress"
  description       = "Calico VXLAN (UDP 4789) to VPC - pod-to-pod overlay network"
  from_port         = 4789
  to_port           = 4789
  protocol          = "udp"
  security_group_id = aws_security_group.monitoring.id
  cidr_blocks       = [var.vpc_cidr]
}

# monitoring-sg → K8s API (TCP 6443) outbound
resource "aws_security_group_rule" "monitoring_to_k8s_api_egress" {
  type              = "egress"
  description       = "K8s API server (6443) to control plane - Calico CNI initialization"
  from_port         = 6443
  to_port           = 6443
  protocol          = "tcp"
  security_group_id = aws_security_group.monitoring.id
  cidr_blocks       = [var.management_subnet_cidr]
}
```

---

## 3. automation-sg — K8s API 인바운드 추가

### 수동 추가 내용 (콘솔)
- **SG**: Hybrid-Cloud-DR-sg-automation

| 방향 | 프로토콜 | 포트 | 소스/대상 | 목적 | 트러블슈팅 |
|---|---|---|---|---|---|
| inbound | TCP | 6443 | monitoring-sg | K8s API ← monitoring node Calico CNI | TS-10 (Init:0/1 해결) |

### Terraform 코드화 방법

```hcl
# automation-sg ← K8s API (TCP 6443) from monitoring-sg
resource "aws_security_group_rule" "automation_from_monitoring_k8s_api_ingress" {
  type                     = "ingress"
  description              = "K8s API server (6443) from monitoring SG - Calico CNI init"
  from_port                = 6443
  to_port                  = 6443
  protocol                 = "tcp"
  security_group_id        = aws_security_group.automation.id
  source_security_group_id = aws_security_group.monitoring.id
}
```

---

## 4. app-sg — Calico VXLAN 규칙 추가

### 수동 추가 내용 (콘솔)
- **SG**: Hybrid-Cloud-DR-sg-app

| 방향 | 프로토콜 | 포트 | 소스/대상 | 목적 | 트러블슈팅 |
|---|---|---|---|---|---|
| inbound | UDP | 4789 | 10.0.50.0/24 | Calico VXLAN — monitoring → worker | TS-11 (504 해결) |
| outbound | UDP | 4789 | 10.0.50.0/24 | Calico VXLAN — worker → monitoring | TS-11 (504 해결) |

### Terraform 코드화 방법
app-sg에는 이미 VPC 전체 CIDR(`10.0.0.0/16`) 기준 UDP 4789 규칙이 인라인으로 있어 이 규칙들이 기능상 커버됨. 별도 추가 불필요. 수동 추가한 규칙은 콘솔에서 삭제해도 무방.

```hcl
# 이미 security_groups.tf의 aws_security_group.app 인라인 블록에 포함됨:
# ingress { udp 4789 from var.vpc_cidr }  # TS-06
# egress  { udp 4789 to   var.vpc_cidr }  # TS-06
```

---

## 5. app-sg — DB 및 NFS 아웃바운드 추가

### 수동 추가 내용 (콘솔)
- **SG**: Hybrid-Cloud-DR-sg-app

| 방향 | 프로토콜 | 포트 | 소스/대상 | 목적 |
|---|---|---|---|---|
| outbound | TCP | 5432 | db-sg | K8s 워커 → PostgreSQL |
| outbound | TCP | 2049 | storage-sg | K8s 워커 → NFS 마운트 |

### 역방향 규칙 상태

| SG | 방향 | 포트 | 콘솔 상태 | Terraform |
|---|---|---|---|---|
| db-sg inbound | TCP 5432 from app-sg | 5432 | ❌ 미적용 → **수동 추가 필요** | `db_from_app_ingress` 존재 → `terraform apply` 시 자동 반영 |
| storage-sg inbound | TCP 2049 from app-sg | 2049 | ❌ 미적용 | `storage_from_app_ingress` 존재 → `terraform apply` 시 자동 반영 |

### Terraform 코드화 방법
두 규칙 모두 `security_groups.tf`에 이미 존재. `terraform apply`만 실행하면 반영됨.

```hcl
# 이미 security_groups.tf에 존재:
resource "aws_security_group_rule" "app_to_db_egress" {
  type                     = "egress"
  description              = "PostgreSQL query to DB SG"
  from_port                = 5432
  to_port                  = 5432
  protocol                 = "tcp"
  security_group_id        = aws_security_group.app.id
  source_security_group_id = aws_security_group.db.id
}

resource "aws_security_group_rule" "app_to_storage_egress" {
  type                     = "egress"
  description              = "NFS mount to storage SG"
  from_port                = 2049
  to_port                  = 2049
  protocol                 = "tcp"
  security_group_id        = aws_security_group.app.id
  source_security_group_id = aws_security_group.storage.id
}
```

---

## 6. terraform apply 순서

```bash
cd terraform/onpre

# 1. 변경 예상 확인
terraform plan

# 2. 적용
terraform apply

# 3. apply 후 콘솔에서 수동 추가한 임시 규칙 삭제
#    - proxy-sg outbound TCP 31080 CIDR 기반 규칙 (설명: temp-test)
#    - app-sg inbound/outbound UDP 4789 10.0.50.0/24 CIDR 규칙
```

---

## 7. 변경 후 검증

```bash
# HAProxy → ingress-nginx 연결 확인
curl -sk https://core-flow.site/            # 프론트엔드 응답

# Grafana 접속 확인 (whitelist IP 내에서)
curl -sk https://core-flow.site/admin       # Grafana 로그인 페이지
```

---

## 8. 보안 그룹 트러블슈팅 전체 흐름

이번 개통 과정에서 SG 규칙 누락으로 발생한 장애를 단계별로 정리한다. 각 단계에서 어느 SG 구간이 막혀 있었는지 파악하면 유사 환경 구성 시 참고할 수 있다.

### 트래픽 경로 전체도

```
[Internet]
    │ TCP 443
    ▼
[proxy-sg] inbound: TCP 80, 443 (0.0.0.0/0)
    │
[HAProxy] — TLS 종단, X-Forwarded-For 주입
    │ TCP 31080
    ▼
[proxy-sg] outbound: TCP 31080 → app-sg     ← TS-08: 이 규칙 누락으로 503 발생
    │
[app-sg]   inbound: TCP 31080 from proxy-sg
    │
[ingress-nginx NodePort :31080]
    │
    ├── 같은 노드 파드: 직접 라우팅
    │
    └── 다른 노드 파드: Calico VXLAN (UDP 4789)
            │
            ├── [worker → worker]
            │   app-sg outbound UDP 4789 → app-sg
            │   app-sg inbound  UDP 4789 from app-sg
            │   (VPC CIDR 기준으로 기존 Terraform에 이미 존재)
            │
            └── [worker → monitoring]
                app-sg     outbound UDP 4789 → 10.0.50.0/24   ← TS-11: 수동 추가
                monitoring-sg inbound  UDP 4789 from VPC       ← TS-11: 수동 추가
                monitoring-sg outbound UDP 4789 → VPC          ← TS-11: 수동 추가
                app-sg     inbound  UDP 4789 from 10.0.50.0/24 ← TS-11: 수동 추가
                    │
                [Grafana pod — monitoring node]
```

### Calico CNI 초기화 경로 (파드 생성 시 1회)

```
[monitoring node — Grafana 파드 생성]
    │ Calico CNI plugin 실행
    │ TCP 443 → K8s API (10.233.0.1 → SNAT → automation 노드)
    ▼
[monitoring-sg] outbound: TCP 6443 → 10.0.50.0/24  ← TS-10: 수동 추가
    │
[automation-sg] inbound: TCP 6443 from monitoring-sg ← TS-10: 수동 추가
    │
[K8s API Server] → ClusterInformation 조회 응답
    │
[Calico CNI 초기화 완료] → 파드 네트워크 구성 완료
```

### 장애 연쇄 순서 및 원인 SG

| 단계 | 증상 | 차단된 SG 구간 | 조치 |
|---|---|---|---|
| TS-08 | 503 | proxy-sg outbound TCP **31080** 누락 (30080과 포트 불일치) | proxy-sg outbound 31080 추가 |
| TS-09 | 403 | SG 문제 아님 — ingress-nginx `proxy-real-ip-cidr` 설정 부족 | values.yaml CIDR 확장 |
| TS-10 | Init:0/1 | monitoring-sg outbound TCP 6443, automation-sg inbound TCP 6443 누락 | 양방향 6443 추가 |
| TS-11 | 504 /admin | monitoring-sg UDP 4789 inbound, app-sg UDP 4789 outbound/inbound 누락 | VXLAN 4방향 추가 |
| TS-13 | 504 / | SG 문제 아님 — K8s NetworkPolicy 포트 오설정 (3000 → 80) | networkpolicy.yaml 수정 |
| TS-14 | 무한 로딩 | app-sg → db-sg TCP 5432 (Terraform 미적용 상태) | terraform apply 또는 수동 확인 |

### 최종 정상 동작 SG 규칙 완성 상태

```
proxy-sg  ──[TCP 31080 out]──► app-sg   ──[ingress-nginx]──► frontend/backend pod
                                │
                                └──[UDP 4789 out]──► monitoring-sg ──► Grafana pod
                                                         │
                                        [TCP 6443 out]──► automation-sg (K8s API)
```
