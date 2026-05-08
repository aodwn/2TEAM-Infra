#!/bin/bash
# ==============================================================================
# full-deploy.sh
# 목적: terraform apply부터 파드 생성까지 전체 자동화
#
# 사용법:
#   chmod +x k8s/scripts/full-deploy.sh
#   ./k8s/scripts/full-deploy.sh --runner-token YOUR_GITHUB_TOKEN
#
# 옵션:
#   --runner-token  GitHub Actions Self-hosted Runner 등록 토큰 (필수)
#   --skip-k8s      K8s 클러스터 구성 생략 (이미 구성된 경우)
#   --skip-harbor   Harbor 설치 생략 (이미 설치된 경우)
#
# 실행 순서:
#   1. Terraform apply (NAT 포함)
#   2. IP 추출 → 설정 파일 자동 업데이트
#   3. Ansible site.yml (K8s, NFS, Harbor, Docker, K8s 리소스, Runner)
#   4. Terraform apply (NAT 제거)
# ==============================================================================
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$(dirname "$SCRIPT_DIR")")"  # k8s/scripts → 레포 루트
ANSIBLE_DIR="$REPO_DIR/ansible"
TERRAFORM_DIR="$REPO_DIR/terraform/onpre"
K8S_DIR="$REPO_DIR/k8s"

# ── 인자 파싱 ─────────────────────────────────────────────────────────────────
RUNNER_TOKEN=""
ARGOCD_USERNAME="${ARGOCD_USERNAME:-}"
ARGOCD_PAT="${ARGOCD_PAT:-}"
SKIP_K8S=false
SKIP_HARBOR=false

for arg in "$@"; do
  case $arg in
    --runner-token=*)
      RUNNER_TOKEN="${arg#*=}"
      ;;
    --runner-token)
      RUNNER_TOKEN="$2"
      shift
      ;;
    --argocd-username=*)
      ARGOCD_USERNAME="${arg#*=}"
      ;;
    --argocd-pat=*)
      ARGOCD_PAT="${arg#*=}"
      ;;
    --skip-k8s)
      SKIP_K8S=true
      ;;
    --skip-harbor)
      SKIP_HARBOR=true
      ;;
  esac
  shift
done

if [ -z "$RUNNER_TOKEN" ]; then
  echo "오류: --runner-token 이 필요합니다."
  echo "사용법: ./k8s/scripts/full-deploy.sh --runner-token YOUR_TOKEN --argocd-username USER --argocd-pat TOKEN"
  exit 1
fi

if [ -z "$ARGOCD_USERNAME" ] || [ -z "$ARGOCD_PAT" ]; then
  echo "오류: --argocd-username 과 --argocd-pat 이 필요합니다."
  echo "또는 환경변수 ARGOCD_USERNAME, ARGOCD_PAT 를 설정하세요."
  exit 1
fi

# jq 설치 확인
if ! command -v jq &> /dev/null; then
  echo "jq 설치 중..."
  sudo apt-get install -y jq
fi

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log()  { echo -e "${GREEN}[$(date '+%H:%M:%S')] $1${NC}"; }
warn() { echo -e "${YELLOW}[$(date '+%H:%M:%S')] $1${NC}"; }

# ==============================================================================
# 1단계: Terraform apply (NAT 포함)
# ==============================================================================
log "1단계: Terraform apply (NAT 붙이기)"
cd "$TERRAFORM_DIR"

terraform init -input=false
terraform apply -var="management_bootstrap=true" -auto-approve -input=false

log "Terraform apply 완료"

# ==============================================================================
# 2단계: IP 추출 및 설정 파일 자동 업데이트
# terraform apply 후 생성된 실제 IP를 관련 파일에 반영
#
# 업데이트 대상:
#   - ansible/inventory/hosts.ini    (terraform이 자동 생성 → 확인용)
#   - ansible/group_vars/web.yml     (harbor_ip)
#   - ansible/group_vars/all.yml     (db_primary_ip)
#   - k8s/charts/hometax/values.yaml (nfs.server, image repository, db.host)
#   - k8s/prod/configmap-onprem.yaml (DB_HOST)
#   - k8s/vault|monitoring|argocd/values.yaml (image repository)
# ==============================================================================
log "2단계: IP 추출 및 설정 파일 업데이트"

STORAGE_IP=$(terraform output -raw storage_private_ip)
AUTOMATION_IP=$(terraform output -raw automation_private_ip)
DB_PRIMARY_IP=$(terraform output -json db_private_ips | jq -r '.[0]')

log "Storage IP (Harbor + NFS): $STORAGE_IP"
log "Automation IP (Control Plane): $AUTOMATION_IP"
log "DB Primary IP: $DB_PRIMARY_IP"

# ansible/group_vars/web.yml 업데이트
sed -i "s|harbor_ip:.*|harbor_ip: \"$STORAGE_IP\"|" \
  "$ANSIBLE_DIR/group_vars/web.yml"

# ansible/group_vars/all.yml DB IP 업데이트
sed -i "s|db_primary_ip:.*|db_primary_ip: \"$DB_PRIMARY_IP\"|" \
  "$ANSIBLE_DIR/group_vars/all.yml"

# k8s/charts/hometax/values.yaml 업데이트
sed -i "s|server:.*$|server: \"$STORAGE_IP\"|" \
  "$K8S_DIR/charts/hometax/values.yaml"
sed -i "s|host:.*$|host: \"$DB_PRIMARY_IP\"|" \
  "$K8S_DIR/charts/hometax/values.yaml"
sed -i "s|repository: \"[0-9.]\{7,15\}/nts-dr/frontend\"|repository: \"$STORAGE_IP/nts-dr/frontend\"|" \
  "$K8S_DIR/charts/hometax/values.yaml"
sed -i "s|repository: \"[0-9.]\{7,15\}/nts-dr/backend\"|repository: \"$STORAGE_IP/nts-dr/backend\"|" \
  "$K8S_DIR/charts/hometax/values.yaml"

# k8s/prod/configmap-onprem.yaml DB_HOST 업데이트
sed -i "s|DB_HOST:.*|DB_HOST: \"$DB_PRIMARY_IP\"|" \
  "$K8S_DIR/prod/configmap-onprem.yaml"

# k8s/vault, monitoring, argocd values.yaml 이미지 경로 업데이트
for dir in vault monitoring argocd; do
  if [ -f "$K8S_DIR/$dir/values.yaml" ]; then
    sed -i "s|repository: \"[0-9.]\{7,15\}/library/|repository: \"$STORAGE_IP/library/|g" \
      "$K8S_DIR/$dir/values.yaml"
  fi
done

log "설정 파일 업데이트 완료"

# EC2 userdata 실행 대기
log "EC2 userdata 실행 대기 중 (3분)..."
sleep 180

# ==============================================================================
# 3단계: Ansible 전체 실행
# inventory/hosts.ini → terraform apply 시 자동 생성된 실제 IP 파일 사용
# ==============================================================================
log "3단계: Ansible 플레이북 실행"
cd "$ANSIBLE_DIR"

# inventory/hosts.ini 존재 확인
if [ ! -f "inventory/hosts.ini" ]; then
  echo "오류: ansible/inventory/hosts.ini 가 없습니다."
  echo "terraform apply 가 완료되었는지 확인하세요."
  exit 1
fi

if [ "$SKIP_K8S" = true ]; then
  warn "K8s 클러스터 구성 생략"
  for pb in 7_install-nfs.yml 8_install-harbor.yml \
            10_configure-docker-registry.yml \
            11_setup-k8s-resources.yml \
            9_install-runner.yml; do
    ansible-playbook -i inventory/hosts.ini "$pb" \
      -e "runner_token=$RUNNER_TOKEN" \
      -e "argocd_username=$ARGOCD_USERNAME" \
      -e "argocd_pat=$ARGOCD_PAT" -v
  done
else
  # ★ inventory.ini(고정IP) 아닌 inventory/hosts.ini(동적IP) 사용
  ansible-playbook \
    -i inventory/hosts.ini \
    site.yml \
    -e "runner_token=$RUNNER_TOKEN" \
    -e "argocd_username=$ARGOCD_USERNAME" \
    -e "argocd_pat=$ARGOCD_PAT" \
    -v
fi

log "Ansible 플레이북 실행 완료"

# ==============================================================================
# 4단계: Terraform apply (NAT 제거)
# ==============================================================================
log "4단계: NAT 제거 (보안)"
cd "$TERRAFORM_DIR"

terraform apply -var="management_bootstrap=false" -auto-approve -input=false

log "NAT 제거 완료"

# ==============================================================================
# 완료
# ==============================================================================
log "전체 배포 완료!"
echo ""
echo "확인 명령어 (Control Plane 접속 후):"
echo "  kubectl get nodes"
echo "  kubectl get pods -n prod"
echo "  helm list -A"
echo ""
BASTION_IP=$(terraform output -raw bastion_public_ip 2>/dev/null || echo "확인 필요")
echo "Control Plane 접속:"
echo "  ssh -J ubuntu@$BASTION_IP ubuntu@$AUTOMATION_IP"