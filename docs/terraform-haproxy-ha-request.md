# Terraform 작업 요청: HAProxy Active-Standby HA

## 배경

HAProxy를 proxy-01 단일 노드에서 **Active-Standby HA** 구성으로 전환합니다.

- **Ansible 작업 완료** (`fix/haproxy-add` 브랜치): proxy-02에도 HAProxy 설치 + 자동 Failover 스크립트 배치
- **Terraform 작업 필요**: proxy-02에 IAM 권한 부여 (아래 내용 참고)

---

## HA 동작 방식

```
평상시:  인터넷 → VIP EIP → proxy-01 (HAProxy 활성)
                             proxy-02 (HAProxy 대기, EIP 없음)

장애 시: proxy-02가 30초마다 proxy-01 헬스체크
         → 3회 연속 실패(약 90초) 감지
         → AWS API(ec2:AssociateAddress)로 VIP EIP를 proxy-02로 이동
         → 인터넷 → VIP EIP → proxy-02 (자동 전환)

복구 시: 수동으로 haproxy-failover.sh proxy-01 실행 → EIP 원복
```

---

## Terraform 변경 사항 (2개 파일)

### 1. `terraform/onpre/iam_proxy.tf`

기존 IAM 역할(`ec2-proxy-route53-role`)에 **EIP 재연결 권한을 추가**합니다.

```hcl
resource "aws_iam_role_policy" "proxy_route53" {
  name = "route53-dns-challenge"
  role = aws_iam_role.proxy_route53.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "Route53ListZones"
        Effect = "Allow"
        Action = [
          "route53:ListHostedZones",
          "route53:GetChange"
        ]
        Resource = "*"
      },
      {
        Sid    = "Route53ChangeRecord"
        Effect = "Allow"
        Action = [
          "route53:ChangeResourceRecordSets",
          "route53:ListResourceRecordSets"
        ]
        Resource = data.aws_route53_zone.core_flow.arn
      },
      # ↓ 아래 블록 추가
      {
        Sid    = "EC2EIPFailover"
        Effect = "Allow"
        Action = [
          "ec2:AssociateAddress",
          "ec2:DisassociateAddress",
          "ec2:DescribeAddresses",
          "ec2:DescribeInstances"
        ]
        Resource = "*"
      }
    ]
  })
}
```

### 2. `terraform/onpre/instances.tf`

proxy-02에도 IAM 프로파일을 부착합니다. (현재 proxy-01만 부착되어 있음)

```hcl
# 변경 전 (line 177)
iam_instance_profile = count.index == 0 ? aws_iam_instance_profile.proxy_route53.name : null

# 변경 후
iam_instance_profile = aws_iam_instance_profile.proxy_route53.name
```

---

## 변경 후 적용 순서

```bash
cd terraform/onpre
terraform plan   # 변경 사항 확인 (IAM policy 업데이트 + proxy-02 profile 부착)
terraform apply
```

> **영향 범위**: IAM 정책 업데이트 + proxy-02 인스턴스 IAM 프로파일 부착
> 인스턴스 재시작 없이 적용됩니다.

---

## Terraform 완료 후 Ansible 실행

```bash
cd ansible
ansible-playbook -i inventory/hosts.ini 13_install-haproxy.yml
```

proxy-01, proxy-02 모두 HAProxy 설치 + proxy-02에 자동 Failover 스크립트가 배치됩니다.
