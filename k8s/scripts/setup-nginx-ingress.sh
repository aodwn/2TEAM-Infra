#!/bin/bash
# ============================================================
# setup-nginx-ingress.sh
# EKS 클러스터에 nginx ingress controller 설치 (Internal NLB)
#
# 목적:
#   CloudFront VPC Origin → Internal NLB → nginx → EKS 파드
#   경로를 구성하기 위한 nginx ingress 설치 스크립트
#
# 실행 조건:
#   - EKS 클러스터가 Running 상태
#   - kubectl context "cloud-cluster" 등록 완료
#   - helm 설치 완료
#   - Terraform 3-compute apply 완료 (nginx NLB SG 생성 후)
#
# 실행:
#   cd <repo-root>
#   ./k8s/scripts/setup-nginx-ingress.sh
#
# 참고:
#   EKS private endpoint 환경이므로 automation-01 또는
#   VPC 내부 접근 가능한 호스트에서 실행해야 합니다.
# ============================================================

set -euo pipefail

CLOUD_CONTEXT="cloud-cluster"
NAMESPACE="ingress-nginx"
RELEASE_NAME="ingress-nginx"
CHART_VERSION="4.10.1"
REGION="ap-northeast-2"
TIMEOUT=180

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }

# ── Step 1: nginx NLB SG ID 조회 (Terraform이 생성한 SG) ─────
log "Step 1: nginx NLB Security Group ID 조회"
NLB_SG_ID=$(aws ec2 describe-security-groups \
  --region "${REGION}" \
  --filters "Name=group-name,Values=hometax-nginx-nlb-sg" \
  --query "SecurityGroups[0].GroupId" \
  --output text 2>/dev/null || true)

if [[ -z "${NLB_SG_ID}" || "${NLB_SG_ID}" == "None" ]]; then
  log "  [ERROR] nginx NLB SG를 찾을 수 없습니다."
  log "  → Terraform 3-compute apply를 먼저 실행하세요:"
  log "    cd terraform/cloud/3-compute && terraform apply"
  exit 1
fi

log "  [OK] NLB SG ID: ${NLB_SG_ID}"

# ── Step 2: helm repo 추가 ────────────────────────────────────
log "Step 2: helm repo 등록"
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx --force-update
helm repo update
log "  [OK] helm repo 준비 완료"

# ── Step 3: 기존 설치 확인 후 install or upgrade ──────────────
log "Step 3: nginx ingress 설치 (Internal NLB + SG)"

helm upgrade --install "${RELEASE_NAME}" ingress-nginx/ingress-nginx \
  --version "${CHART_VERSION}" \
  --namespace "${NAMESPACE}" \
  --create-namespace \
  --kube-context "${CLOUD_CONTEXT}" \
  --set controller.service.type=LoadBalancer \
  --set controller.service.annotations."service\.beta\.kubernetes\.io/aws-load-balancer-type"="external" \
  --set controller.service.annotations."service\.beta\.kubernetes\.io/aws-load-balancer-nlb-target-type"="ip" \
  --set controller.service.annotations."service\.beta\.kubernetes\.io/aws-load-balancer-scheme"="internal" \
  --set controller.service.annotations."service\.beta\.kubernetes\.io/aws-load-balancer-cross-zone-load-balancing-enabled"="true" \
  --set controller.service.annotations."service\.beta\.kubernetes\.io/aws-load-balancer-security-groups"="${NLB_SG_ID}" \
  --wait --timeout "${TIMEOUT}s"

log "  [OK] helm 배포 완료"

# ── Step 4: NLB DNS 프로비저닝 대기 ──────────────────────────
log "Step 4: NLB DNS 프로비저닝 대기 (최대 ${TIMEOUT}초)"

ELAPSED=0
NLB_DNS=""
while [[ -z "${NLB_DNS}" && ${ELAPSED} -lt ${TIMEOUT} ]]; do
  NLB_DNS=$(kubectl get svc "${RELEASE_NAME}-controller" \
    -n "${NAMESPACE}" \
    --context "${CLOUD_CONTEXT}" \
    -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)
  if [[ -z "${NLB_DNS}" ]]; then
    sleep 10
    ELAPSED=$((ELAPSED + 10))
    log "  대기 중... (${ELAPSED}/${TIMEOUT}초)"
  fi
done

if [[ -z "${NLB_DNS}" ]]; then
  log "  [ERROR] NLB DNS 조회 실패 — AWS 콘솔에서 NLB 생성 상태 확인 필요"
  exit 1
fi

log "  [OK] NLB DNS: ${NLB_DNS}"

# ── Step 5: NLB ARN 조회 ─────────────────────────────────────
log "Step 5: NLB ARN 조회"
NLB_ARN=$(aws elbv2 describe-load-balancers --region "${REGION}" \
  --query "LoadBalancers[?DNSName=='${NLB_DNS}'].LoadBalancerArn" \
  --output text)

if [[ -z "${NLB_ARN}" ]]; then
  log "  [WARN] NLB ARN 조회 실패 — terraform apply 후 자동으로 VPC Origin이 연결됩니다."
else
  log "  [OK] NLB ARN: ${NLB_ARN}"
fi

log "================================================================"
log " nginx ingress 설치 완료"
log " NLB DNS : ${NLB_DNS}"
log " NLB SG  : ${NLB_SG_ID}"
log ""
log " 다음 단계: terraform apply (3-compute)"
log "   cd terraform/cloud/3-compute"
log "   terraform apply"
log " → CloudFront VPC Origin이 이 NLB ARN으로 자동 연결됩니다."
log "================================================================"
