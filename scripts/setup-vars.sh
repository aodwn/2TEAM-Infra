#!/bin/bash
# ============================================================
# setup-vars.sh
# terraform apply 완료 후 ansible/group_vars/all.yml 자동 업데이트
#
# 업데이트 항목:
#   - rds_endpoint              (3-compute output)
#   - rds_password              (AWS Secrets Manager — RDS 자동 관리 패스워드)
#   - ecr_frontend_url          (1-network output)
#   - ecr_backend_url           (1-network output)
#   - harbor_ecr_access_key     (1-network output, sensitive)
#   - harbor_ecr_secret_key     (1-network output, sensitive)
#   - publish-status-address    (onpre output — proxy VIP EIP → ingress-nginx/values.yaml)
#
# 실행 조건:
#   - terraform/cloud/1-network apply 완료
#   - terraform/cloud/3-compute apply 완료
#   - AWS CLI 설정 완료 (ap-northeast-2)
#
# 실행:
#   cd <repo-root>
#   bash scripts/setup-vars.sh
# ============================================================

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ALL_YML="${REPO_ROOT}/ansible/group_vars/all.yml"
TF_1NET="${REPO_ROOT}/terraform/cloud/1-network"
TF_3COM="${REPO_ROOT}/terraform/cloud/3-compute"
TF_ONPRE="${REPO_ROOT}/terraform/onpre"
REGION="ap-northeast-2"
INGRESS_NGINX_VALUES="${REPO_ROOT}/k8s/ingress-nginx/values.yaml"

echo "======================================================="
echo "  setup-vars.sh 시작: $(date)"
echo "======================================================="

# ── 헬퍼 함수 ────────────────────────────────────────────────
update_var() {
  local key="$1"
  local value="$2"
  if [ -z "${value}" ] || [ "${value}" = "None" ]; then
    echo "  [SKIP] ${key} — 값 없음 (terraform apply 완료 여부 확인)"
    return
  fi
  # key: "value" 형태로 교체 (주석 뒤 줄 포함 방지를 위해 ^key: 패턴 사용)
  sed -i "s|^${key}:.*|${key}: \"${value}\"|" "${ALL_YML}"
  echo "  [OK] ${key} 업데이트 완료"
}

# ── Step 1. 1-network terraform output 조회 ──────────────────
echo ""
echo "[Step 1] 1-network terraform output 조회"

ECR_FRONTEND=$(terraform -chdir="${TF_1NET}" output -raw ecr_frontend_url 2>/dev/null || echo "")
ECR_BACKEND=$(terraform -chdir="${TF_1NET}" output -raw ecr_backend_url 2>/dev/null || echo "")
HARBOR_KEY=$(terraform -chdir="${TF_1NET}" output -raw harbor_replication_access_key_id 2>/dev/null || echo "")
HARBOR_SECRET=$(terraform -chdir="${TF_1NET}" output -raw harbor_replication_secret_access_key 2>/dev/null || echo "")

update_var "ecr_frontend_url" "${ECR_FRONTEND}"
update_var "ecr_backend_url" "${ECR_BACKEND}"
update_var "harbor_ecr_access_key" "${HARBOR_KEY}"
update_var "harbor_ecr_secret_key" "${HARBOR_SECRET}"

# ── Step 2. 3-compute terraform output 조회 ──────────────────
echo ""
echo "[Step 2] 3-compute terraform output 조회"

RDS_ENDPOINT=$(terraform -chdir="${TF_3COM}" output -raw rds_host 2>/dev/null || echo "")
update_var "rds_endpoint" "${RDS_ENDPOINT}"

# values-dr.yaml의 db.host도 동기화 (Helm burst 배포 시 사용)
DR_VALUES="${REPO_ROOT}/k8s/charts/hometax/values-dr.yaml"
if [ -n "${RDS_ENDPOINT}" ] && [ "${RDS_ENDPOINT}" != "None" ]; then
  sed -i "s|^  host:.*|  host: \"${RDS_ENDPOINT}\"|" "${DR_VALUES}"
  echo "  [OK] values-dr.yaml db.host 업데이트 완료"
fi

# ── Step 3. RDS 패스워드 — Secrets Manager 조회 ──────────────
echo ""
echo "[Step 3] RDS 패스워드 Secrets Manager 조회"

DB_INSTANCE_ID="seoul-dr-replica"
SECRET_ARN=$(aws rds describe-db-instances \
  --db-instance-identifier "${DB_INSTANCE_ID}" \
  --region "${REGION}" \
  --query 'DBInstances[0].MasterUserSecret.SecretArn' \
  --output text 2>/dev/null || echo "")

if [ -z "${SECRET_ARN}" ] || [ "${SECRET_ARN}" = "None" ]; then
  echo "  [SKIP] rds_password — RDS 인스턴스 또는 Secret ARN 조회 실패"
else
  RDS_PASSWORD=$(aws secretsmanager get-secret-value \
    --secret-id "${SECRET_ARN}" \
    --region "${REGION}" \
    --query 'SecretString' \
    --output text 2>/dev/null | jq -r '.password' || echo "")
  update_var "rds_password" "${RDS_PASSWORD}"
fi

# ── Step 4. proxy VIP EIP → ingress-nginx publish-status-address 갱신 ──
echo ""
echo "[Step 4] proxy VIP EIP → ingress-nginx values.yaml 갱신"

PROXY_VIP=$(terraform -chdir="${TF_ONPRE}" output -raw proxy_vip_public_ip 2>/dev/null || echo "")
if [ -n "${PROXY_VIP}" ] && [ "${PROXY_VIP}" != "None" ]; then
  sed -i "s|publish-status-address:.*|publish-status-address: \"${PROXY_VIP}\"|" "${INGRESS_NGINX_VALUES}"
  echo "  [OK] ingress-nginx publish-status-address → ${PROXY_VIP}"
else
  echo "  [SKIP] proxy_vip_public_ip — terraform output 조회 실패"
fi

# ── Step 5. lookup('pipe') 잔재 제거 ─────────────────────────
# harbor_ecr_access_key/secret_key가 lookup('pipe') 형태로 남아있으면 교체됐으므로 확인
echo ""
echo "[Step 5] all.yml lookup 잔재 확인"
if grep -q "lookup('pipe'" "${ALL_YML}"; then
  echo "  [WARN] lookup('pipe') 잔재가 남아있습니다. 수동 확인 필요:"
  grep -n "lookup('pipe'" "${ALL_YML}"
else
  echo "  [OK] lookup 잔재 없음"
fi

# ── 완료 ─────────────────────────────────────────────────────
echo ""
echo "======================================================="
echo "  setup-vars.sh 완료: $(date)"
echo "  all.yml 경로: ${ALL_YML}"
echo "  내용 확인: grep -E 'rds_|ecr_|harbor_ecr' ${ALL_YML}"
echo "======================================================="
