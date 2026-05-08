#!/bin/bash
# ============================================================
# burst.sh
# 온프레미스 HPA MaxReplicas 도달 → 서울 EKS로 버스트 트래픽 분산
#
# 트리거 조건:
#   backend HPA currentReplicas == maxReplicas (기본값: 4)
#
# 동작:
#   1. HPA 상태 확인
#   2. 서울 EKS에 ECR 이미지 기반 앱 배포 (Karpenter 노드 자동 프로비저닝)
#   3. Route53 가중치 변경 (onprem: 100→70, cloud: 0→30)
#
# 실행:
#   cd <repo-root>
#   ./k8s/scripts/burst.sh
#
# 롤백:
#   ./k8s/scripts/burst.sh --rollback
# ============================================================

set -euo pipefail

# ── 설정값 ───────────────────────────────────────────────────
ONPREM_CONTEXT="kubernetes-admin@cluster.local"
CLOUD_CONTEXT="cloud-cluster"
NAMESPACE="prod"
HELM_RELEASE="hometax"
HELM_CHART="k8s/charts/hometax"
LOG_FILE="burst-log.txt"

# Route53
HOSTED_ZONE_ID="Z09821662227RFW2W1C9L"
RECORD_NAME="core-flow.site"
REGION="ap-northeast-2"


# ── 플래그 파싱 ──────────────────────────────────────────────
ROLLBACK=false
FORCE=false
for arg in "$@"; do
  case "${arg}" in
    --rollback) ROLLBACK=true ;;
    --force)    FORCE=true ;;
  esac
done

# ── 실행 위치 확인 ───────────────────────────────────────────
if [ ! -f "${HELM_CHART}/values.yaml" ]; then
  echo "오류: repo 루트에서 실행하세요. 현재 위치: $(pwd)"
  exit 1
fi

START_TIME=$(date +%s)

# ════════════════════════════════════════════════════════════
# 롤백 모드: Route53 원복 + 서울 EKS 배포 제거
# ════════════════════════════════════════════════════════════
if [ "${ROLLBACK}" = "true" ]; then
  echo "======================================================="
  echo "  BURST 롤백 시작: $(date)"
  echo "======================================================="
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] BURST 롤백 시작" >> "${LOG_FILE}"

  echo ""
  echo "[Rollback-1] Route53 가중치 원복 (onprem: 100, cloud: 0)"
  ONPREM_IP=$(aws route53 list-resource-record-sets \
    --hosted-zone-id "${HOSTED_ZONE_ID}" \
    --query "ResourceRecordSets[?SetIdentifier=='onpremise'].ResourceRecords[0].Value" \
    --output text 2>/dev/null)

  aws route53 change-resource-record-sets \
    --hosted-zone-id "${HOSTED_ZONE_ID}" \
    --change-batch "{
      \"Changes\": [{
        \"Action\": \"UPSERT\",
        \"ResourceRecordSet\": {
          \"Name\": \"${RECORD_NAME}\",
          \"Type\": \"A\",
          \"SetIdentifier\": \"onpremise\",
          \"Weight\": 100,
          \"TTL\": 30,
          \"ResourceRecords\": [{\"Value\": \"${ONPREM_IP}\"}]
        }
      }]
    }" > /dev/null
  echo "  onpremise weight → 100 [OK]"

  ALB_DNS=$(aws route53 list-resource-record-sets \
    --hosted-zone-id "${HOSTED_ZONE_ID}" \
    --query "ResourceRecordSets[?SetIdentifier=='cloud'].AliasTarget.DNSName" \
    --output text 2>/dev/null)
  ALB_ZONE=$(aws route53 list-resource-record-sets \
    --hosted-zone-id "${HOSTED_ZONE_ID}" \
    --query "ResourceRecordSets[?SetIdentifier=='cloud'].AliasTarget.HostedZoneId" \
    --output text 2>/dev/null)

  aws route53 change-resource-record-sets \
    --hosted-zone-id "${HOSTED_ZONE_ID}" \
    --change-batch "{
      \"Changes\": [{
        \"Action\": \"UPSERT\",
        \"ResourceRecordSet\": {
          \"Name\": \"${RECORD_NAME}\",
          \"Type\": \"A\",
          \"SetIdentifier\": \"cloud\",
          \"Weight\": 0,
          \"AliasTarget\": {
            \"DNSName\": \"${ALB_DNS}\",
            \"EvaluateTargetHealth\": false,
            \"HostedZoneId\": \"${ALB_ZONE}\"
          }
        }
      }]
    }" > /dev/null
  echo "  cloud weight → 0 [OK]"

  echo ""
  echo "[Rollback-2] 서울 EKS hometax 배포 제거"
  helm uninstall "${HELM_RELEASE}" --kube-context "${CLOUD_CONTEXT}" -n "${NAMESPACE}" 2>/dev/null || echo "  (이미 제거됨)"
  echo "  [OK]"

  END_TIME=$(date +%s)
  echo ""
  echo "======================================================="
  echo "  BURST 롤백 완료: $(date) / $(( END_TIME - START_TIME ))초"
  echo "======================================================="
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] BURST 롤백 완료" >> "${LOG_FILE}"
  exit 0
fi

# ════════════════════════════════════════════════════════════
# 버스트 모드
# ════════════════════════════════════════════════════════════

# ── 상태 체크: 이미 Burst 활성 상태면 즉시 종료 ──────────────
CLOUD_WEIGHT=$(aws route53 list-resource-record-sets \
  --hosted-zone-id "${HOSTED_ZONE_ID}" \
  --query "ResourceRecordSets[?SetIdentifier=='cloud'].Weight" \
  --output text 2>/dev/null || echo "0")

if [ "${CLOUD_WEIGHT:-0}" -gt "0" ]; then
  echo "  [INFO] 이미 Burst 활성 상태 (cloud weight: ${CLOUD_WEIGHT}) — 종료"
  exit 0
fi

echo "======================================================="
echo "  BURST 시작: $(date)"
echo "  온프레미스 과부하 → 서울 EKS 트래픽 분산"
echo "======================================================="
echo "[$(date '+%Y-%m-%d %H:%M:%S')] BURST 시작" >> "${LOG_FILE}"

# ── Step 1. 온프레미스 HPA 상태 확인 ─────────────────────────
echo ""
echo "[Step 1] 온프레미스 HPA 상태 확인"
BACKEND_CURRENT=$(kubectl --context "${ONPREM_CONTEXT}" get hpa backend-hpa \
  -n "${NAMESPACE}" -o jsonpath='{.status.currentReplicas}' 2>/dev/null || echo "0")
BACKEND_MAX=$(kubectl --context "${ONPREM_CONTEXT}" get hpa backend-hpa \
  -n "${NAMESPACE}" -o jsonpath='{.spec.maxReplicas}' 2>/dev/null || echo "4")

echo "  backend HPA: ${BACKEND_CURRENT} / ${BACKEND_MAX}"

if [ "${BACKEND_CURRENT}" -lt "${BACKEND_MAX}" ]; then
  echo "  [INFO] HPA가 maxReplicas에 도달하지 않았습니다."
  if [ "${FORCE}" = "true" ]; then
    echo "  [--force] 강제 실행 모드 — 프롬프트 생략"
  else
    read -rp "  수동으로 Burst를 강제 실행하시겠습니까? (yes/no): " CONFIRM
    [ "${CONFIRM}" != "yes" ] && { echo "  Burst 중단."; exit 0; }
  fi
fi
echo "  [OK] Step 1 완료"

# ── Step 2. 서울 EKS 이미 배포 여부 확인 ─────────────────────
echo ""
echo "[Step 2] 서울 EKS 배포 상태 확인"
EXISTING=$(helm status "${HELM_RELEASE}" --kube-context "${CLOUD_CONTEXT}" \
  -n "${NAMESPACE}" 2>/dev/null | grep STATUS || echo "NOT_FOUND")

if echo "${EXISTING}" | grep -q "deployed"; then
  echo "  이미 배포됨 — Step 3-4 건너뜁니다."
  SKIP_DEPLOY=true
else
  echo "  미배포 상태 — 신규 배포합니다."
  SKIP_DEPLOY=false
fi
echo "  [OK] Step 2 완료"

# ── Step 3. 서울 EKS Helm 배포 (ECR 이미지 + RDS) ───────────────
# app-secret은 15_setup-eks-karpenter.yml 초기 구성 시 생성됨
if [ "${SKIP_DEPLOY}" = "false" ]; then
  echo ""
  echo "[Step 3] 서울 EKS Helm upgrade (ECR 이미지 + RDS DB)"
  DR_VALUES="${HELM_CHART}/values-dr.yaml"
  helm upgrade --install "${HELM_RELEASE}" "${HELM_CHART}" \
    --kube-context "${CLOUD_CONTEXT}" \
    -f "${HELM_CHART}/values.yaml" \
    -f "${HELM_CHART}/image-tags.yaml" \
    -f "${DR_VALUES}" \
    -n "${NAMESPACE}" \
    --create-namespace \
    --wait \
    --timeout 5m
  echo "  [OK] Step 3 완료"

  # ── Step 4. replicas 보장 (scale to 0 이후에도 기동) ─────────
  echo ""
  echo "[Step 4] EKS 파드 replicas 보장 (최소 1)"
  kubectl --context "${CLOUD_CONTEXT}" scale deployment backend frontend \
    --replicas=1 -n "${NAMESPACE}" 2>/dev/null || true
  kubectl --context "${CLOUD_CONTEXT}" rollout status deployment/backend \
    -n "${NAMESPACE}" --timeout=120s
  kubectl --context "${CLOUD_CONTEXT}" rollout status deployment/frontend \
    -n "${NAMESPACE}" --timeout=120s
  kubectl --context "${CLOUD_CONTEXT}" get pods -n "${NAMESPACE}"
  echo "  [OK] Step 4 완료"
fi

# 이미 배포된 상태였을 때도 replicas 보장
if [ "${SKIP_DEPLOY}" = "true" ]; then
  echo ""
  echo "[Step 4] EKS 파드 replicas 보장 (최소 1)"
  kubectl --context "${CLOUD_CONTEXT}" scale deployment backend frontend \
    --replicas=1 -n "${NAMESPACE}" 2>/dev/null || true
  kubectl --context "${CLOUD_CONTEXT}" rollout status deployment/backend \
    -n "${NAMESPACE}" --timeout=120s
  kubectl --context "${CLOUD_CONTEXT}" rollout status deployment/frontend \
    -n "${NAMESPACE}" --timeout=120s
  kubectl --context "${CLOUD_CONTEXT}" get pods -n "${NAMESPACE}"
  echo "  [OK] Step 4 완료"
fi

# ── Step 5. 역방향 DMS 태스크 시작 (RDS→온프레미스) ──────────
# 버스트 시작 시점부터 RDS 변경사항을 온프레미스로 복제 시작
# → 페일백 시 CDC lag이 실제로 측정되고 데이터 유실 없이 원복 가능
echo ""
echo "[Step 5] 역방향 DMS 태스크 시작 (RDS→온프레미스 CDC)"
ANSIBLE_DIR="ansible"
DMS_TASK_ARN_REVERSE=$(grep 'dms_task_arn_reverse' "${ANSIBLE_DIR}/group_vars/all.yml" \
  | head -1 | awk '{print $2}' | tr -d '"')

if [ -n "${DMS_TASK_ARN_REVERSE}" ] && [ "${DMS_TASK_ARN_REVERSE}" != "TODO" ]; then
  DMS_STATUS=$(aws dms describe-replication-tasks \
    --filters Name=replication-task-arn,Values="${DMS_TASK_ARN_REVERSE}" \
    --region "${REGION}" \
    --query 'ReplicationTasks[0].Status' \
    --output text 2>/dev/null || echo "unknown")
  echo "  현재 DMS 태스크 상태: ${DMS_STATUS}"

  if [ "${DMS_STATUS}" = "stopped" ] || [ "${DMS_STATUS}" = "ready" ]; then
    aws dms start-replication-task \
      --replication-task-arn "${DMS_TASK_ARN_REVERSE}" \
      --start-replication-task-type start-replication \
      --region "${REGION}" > /dev/null 2>&1
    echo "  [OK] 역방향 DMS 태스크 시작 요청 완료"
  elif [ "${DMS_STATUS}" = "running" ]; then
    echo "  [OK] 이미 running 상태 — skip"
  else
    echo "  [WARN] DMS 태스크 상태: ${DMS_STATUS} — 수동 확인 필요"
  fi
else
  echo "  [WARN] dms_task_arn_reverse 미설정 — skip"
fi
echo "  [OK] Step 5 완료"

# ── Step 6. Route53 가중치 변경 (onprem: 60, cloud: 40) ───────
echo ""
echo "[Step 6] Route53 가중치 변경 → onprem: 60 / cloud: 40"

ONPREM_IP=$(aws route53 list-resource-record-sets \
  --hosted-zone-id "${HOSTED_ZONE_ID}" \
  --query "ResourceRecordSets[?SetIdentifier=='onpremise'].ResourceRecords[0].Value" \
  --output text 2>/dev/null)

HEALTH_CHECK_ID=$(aws route53 list-resource-record-sets \
  --hosted-zone-id "${HOSTED_ZONE_ID}" \
  --query "ResourceRecordSets[?SetIdentifier=='onpremise'].HealthCheckId" \
  --output text 2>/dev/null | tr -d '[:space:]')

# HealthCheckId가 있을 때만 JSON 필드 포함 (없으면 API 오류 방지)
if [ -n "${HEALTH_CHECK_ID}" ] && [ "${HEALTH_CHECK_ID}" != "None" ]; then
  HC_FIELD="\"HealthCheckId\": \"${HEALTH_CHECK_ID}\","
else
  HC_FIELD=""
fi

aws route53 change-resource-record-sets \
  --hosted-zone-id "${HOSTED_ZONE_ID}" \
  --change-batch "{
    \"Changes\": [{
      \"Action\": \"UPSERT\",
      \"ResourceRecordSet\": {
        \"Name\": \"${RECORD_NAME}\",
        \"Type\": \"A\",
        \"SetIdentifier\": \"onpremise\",
        \"Weight\": 60,
        ${HC_FIELD}
        \"TTL\": 30,
        \"ResourceRecords\": [{\"Value\": \"${ONPREM_IP}\"}]
      }
    }]
  }" > /dev/null
echo "  onpremise weight → 60 [OK]"

ALB_DNS=$(aws route53 list-resource-record-sets \
  --hosted-zone-id "${HOSTED_ZONE_ID}" \
  --query "ResourceRecordSets[?SetIdentifier=='cloud'].AliasTarget.DNSName" \
  --output text 2>/dev/null)
ALB_ZONE=$(aws route53 list-resource-record-sets \
  --hosted-zone-id "${HOSTED_ZONE_ID}" \
  --query "ResourceRecordSets[?SetIdentifier=='cloud'].AliasTarget.HostedZoneId" \
  --output text 2>/dev/null)

aws route53 change-resource-record-sets \
  --hosted-zone-id "${HOSTED_ZONE_ID}" \
  --change-batch "{
    \"Changes\": [{
      \"Action\": \"UPSERT\",
      \"ResourceRecordSet\": {
        \"Name\": \"${RECORD_NAME}\",
        \"Type\": \"A\",
        \"SetIdentifier\": \"cloud\",
        \"Weight\": 40,
        \"AliasTarget\": {
          \"DNSName\": \"${ALB_DNS}\",
          \"EvaluateTargetHealth\": false,
          \"HostedZoneId\": \"${ALB_ZONE}\"
        }
      }
    }]
  }" > /dev/null
echo "  cloud weight → 40 [OK]"
sleep 10

# ── Step 7. 최종 상태 출력 ────────────────────────────────────
echo ""
echo "[Step 7] 최종 상태 확인"
kubectl --context "${CLOUD_CONTEXT}" get pods -n "${NAMESPACE}"
echo ""
kubectl --context "${CLOUD_CONTEXT}" get nodes

END_TIME=$(date +%s)
ELAPSED=$((END_TIME - START_TIME))
echo ""
echo "======================================================="
echo "  BURST 완료: $(date)"
echo "  소요 시간: ${ELAPSED}초"
echo "  Route53: onprem=60 / cloud=40"
echo "  롤백: ./k8s/scripts/burst.sh --rollback"
echo "======================================================="
echo "[$(date '+%Y-%m-%d %H:%M:%S')] BURST 완료 / ${ELAPSED}초" >> "${LOG_FILE}"
