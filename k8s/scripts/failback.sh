#!/bin/bash
# ============================================================
# failback.sh
# 서울 클라우드(RDS DR) -> 도쿄 온프레미스 원복
#
# 복구 경로는 온프레미스 DB 상태에 따라 자동 분기:
#
#   [Case A] DB 정상
#     DMS CDC lag 확인 -> DMS 중단 -> ConfigMap 원복 -> 파드 재시작
#
#   [Case B] DB 손상/유실
#     ansible 14_failback-db.yml 실행
#     (pg_basebackup RDS->db-01 -> Standby 편입 -> Primary 승격
#      -> Route53 원복 -> DMS 재시작)
#     -> ConfigMap 원복 -> 파드 재시작
#
# 전제 조건:
#   - 도쿄 온프레미스 서버 기동 완료
#   - automation-01에서 ansible-playbook 실행 가능 상태
#   - kubeconfig에 온프레미스 클러스터 context 등록 완료
#   - all.yml의 rds_endpoint / rds_password / dms_task_arn_reverse 설정 완료
#     (dms_task_arn_reverse = RDS→온프레미스 역방향 DMS 태스크 ARN)
#
# 실행:
#   cd <repo-root>
#   ./k8s/scripts/failback.sh
# ============================================================

set -euo pipefail

# ── 설정값 (환경에 맞게 수정) ─────────────────────────────────
ONPREM_CONTEXT="kubernetes-admin@cluster.local"
NAMESPACE="prod"
CONFIGMAP_ONPREM="k8s/prod/configmap-onprem.yaml"
LOG_FILE="rto-log.txt"
ANSIBLE_DIR="ansible"
INVENTORY="${ANSIBLE_DIR}/inventory/hosts.ini"
DMS_LAG_THRESHOLD=10   # CDC lag 허용치 (초). 이 이하면 동기화 완료로 판단

# ── 복구 시간 측정 시작 ───────────────────────────────────────
START_TIME=$(date +%s)
echo "======================================================="
echo "  FAILBACK 시작: $(date)"
echo "  서울(AWS RDS) -> 도쿄(온프레미스) 원복"
echo "======================================================="
echo "[$(date '+%Y-%m-%d %H:%M:%S')] FAILBACK 시작" >> "${LOG_FILE}"

# ── 실행 위치 확인 (repo 루트에서 실행) ──────────────────────
if [ ! -f "${CONFIGMAP_ONPREM}" ]; then
  echo "  [ERROR] repo 루트에서 실행하세요."
  echo "  현재 위치: $(pwd)"
  exit 1
fi

# ── Step 1. 도쿄 온프레미스 서버 기동 확인 ───────────────────
echo ""
echo "[Step 1] 도쿄 온프레미스 서버 기동 확인"
echo "  도쿄 EC2 인스턴스 및 K8s 클러스터가 기동된 상태인지 확인하세요."
read -rp "  서버 기동 확인 후 Enter 입력..."
echo "  [OK] Step 1 완료"

# ── Step 2. all.yml RDS 설정 확인 ────────────────────────────
# rds_endpoint / dms_task_arn: terraform apply (3-compute) 시 자동 주입
echo ""
echo "[Step 2] all.yml RDS 설정 확인"
RDS_ENDPOINT=$(grep '^rds_endpoint:' "${ANSIBLE_DIR}/group_vars/all.yml" \
  | head -1 | awk '{print $2}' | tr -d '"')
# dms_task_arn_reverse: RDS→온프레미스 역방향 DMS 태스크 ARN
# (failover.sh의 dms_task_arn은 온프레미스→RDS 정방향 — 혼동 주의)
DMS_TASK_ARN=$(grep 'dms_task_arn_reverse' "${ANSIBLE_DIR}/group_vars/all.yml" \
  | head -1 | awk '{print $2}' | tr -d '"')

if [ "${RDS_ENDPOINT}" = "TODO" ] || [ -z "${RDS_ENDPOINT}" ]; then
  echo "  [ERROR] all.yml의 rds_endpoint가 설정되지 않았습니다."
  echo "          terraform apply (3-compute) 를 먼저 실행하세요."
  exit 1
fi
if [ "${DMS_TASK_ARN}" = "TODO" ] || [ -z "${DMS_TASK_ARN}" ]; then
  echo "  [WARN] all.yml의 dms_task_arn_reverse가 설정되지 않았습니다. DMS 작업을 skip합니다."
fi
echo "  rds_endpoint:         ${RDS_ENDPOINT}"
echo "  dms_task_arn_reverse: ${DMS_TASK_ARN}"
echo "  [OK] Step 2 완료"

# ============================================================
# Step 3. 온프레미스 DB 상태 자동 점검
#   - ansible로 db_primary에 직접 명령 실행
#   - pg_isready: PostgreSQL 프로세스 기동 여부
#   - pg_dump /dev/null: 데이터 파일 무결성 확인
# ============================================================
echo ""
echo "[Step 3] 온프레미스 DB 상태 자동 점검"

DB_HEALTH="unknown"

# pg_isready 확인
PG_READY=$(ansible db_primary -i "${INVENTORY}" -m shell \
  -a "pg_isready -p 5432 -q && echo READY || echo NOT_READY" \
  --become-user postgres 2>/dev/null | grep -oE "\bREADY\b|\bNOT_READY\b" | tail -1 || echo "NOT_READY")

if echo "${PG_READY}" | grep -q "READY" && ! echo "${PG_READY}" | grep -q "NOT_READY"; then
  echo "  pg_isready: [PASS] PostgreSQL 응답 정상"

  # 데이터 무결성 확인 (pg_dump /dev/null)
  DB_NAME=$(grep 'db_name' "${ANSIBLE_DIR}/group_vars/all.yml" \
    | head -1 | awk '{print $2}' | tr -d '"')
  DB_USER=$(grep '^db_user' "${ANSIBLE_DIR}/group_vars/all.yml" \
    | head -1 | awk '{print $2}' | tr -d '"')
  DB_PASS=$(grep '^db_password' "${ANSIBLE_DIR}/group_vars/all.yml" \
    | head -1 | awk '{print $2}' | tr -d '"')

  DUMP_CHECK=$(ansible db_primary -i "${INVENTORY}" -m shell \
    -a "PGPASSWORD=${DB_PASS} pg_dump -h localhost -U ${DB_USER} ${DB_NAME} > /dev/null 2>&1 && echo INTACT || echo DAMAGED" \
    --become-user postgres 2>/dev/null | grep -E "INTACT|DAMAGED" | tail -1 || echo "DAMAGED")

  if echo "${DUMP_CHECK}" | grep -q "^INTACT"; then
    echo "  pg_dump 무결성: [PASS] 데이터 정상"
    DB_HEALTH="healthy"
  else
    echo "  pg_dump 무결성: [FAIL] 데이터 손상 감지"
    DB_HEALTH="damaged"
  fi
else
  echo "  pg_isready: [FAIL] PostgreSQL 응답 없음"
  DB_HEALTH="damaged"
fi

echo "  판정 결과: DB 상태 = ${DB_HEALTH}"

# ============================================================
# 분기: Case A (DB 정상) vs Case B (DB 손상)
# ============================================================

if [ "${DB_HEALTH}" = "healthy" ]; then

  # ── Case A: DB 정상 — CDC lag 확인 후 전환 ───────────────
  echo ""
  echo "[Case A] DB 정상 — CDC 동기화 확인 후 전환"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] Case A: CDC 동기화 경로" >> "${LOG_FILE}"

  # RDS→온프레미스 역방향 DMS CDC lag 확인
  # lag이 임계값 이하로 떨어진 뒤에 전환해야 데이터 유실 없음
  if [ "${DMS_TASK_ARN}" != "TODO" ] && [ -n "${DMS_TASK_ARN}" ]; then
    echo ""
    echo "[Step 4-A] 역방향 DMS 태스크 시작 (RDS→온프레미스)"

    # 태스크 현재 상태 확인
    DMS_STATUS=$(aws dms describe-replication-tasks \
      --filters Name=replication-task-arn,Values="${DMS_TASK_ARN}" \
      --region ap-northeast-2 \
      --query 'ReplicationTasks[0].Status' \
      --output text 2>/dev/null || echo "unknown")
    echo "  현재 DMS 태스크 상태: ${DMS_STATUS}"

    # stopped 상태일 때만 시작 (running이면 이미 진행 중)
    if [ "${DMS_STATUS}" = "stopped" ] || [ "${DMS_STATUS}" = "ready" ]; then
      aws dms start-replication-task \
        --replication-task-arn "${DMS_TASK_ARN}" \
        --start-replication-task-type resume-processing \
        --region ap-northeast-2 > /dev/null 2>&1
      echo "  [OK] DMS 태스크 시작 요청 완료 (resume-processing)"

      # running 상태 대기 (최대 60초)
      for i in $(seq 1 12); do
        sleep 5
        DMS_STATUS=$(aws dms describe-replication-tasks \
          --filters Name=replication-task-arn,Values="${DMS_TASK_ARN}" \
          --region ap-northeast-2 \
          --query 'ReplicationTasks[0].Status' \
          --output text 2>/dev/null || echo "unknown")
        echo "  DMS 태스크 상태: ${DMS_STATUS} (${i}/12)"
        if [ "${DMS_STATUS}" = "running" ]; then
          echo "  [OK] DMS 태스크 running 상태 확인"
          break
        fi
      done

      if [ "${DMS_STATUS}" != "running" ]; then
        echo "  [WARN] DMS 태스크가 running 상태가 되지 않았습니다 (현재: ${DMS_STATUS}). lag 확인을 skip합니다."
      fi
    else
      echo "  DMS 태스크가 이미 ${DMS_STATUS} 상태 — 시작 skip"
    fi

    echo ""
    echo "[Step 4-A] DMS(역방향 RDS→온프레미스) CDC lag 확인 (${DMS_LAG_THRESHOLD}초 이하 대기)"
    RETRY=0
    MAX_RETRY=24   # 최대 2분 대기 (5초 × 24)
    while [ "${RETRY}" -lt "${MAX_RETRY}" ]; do
      LAG=$(aws dms describe-replication-tasks \
        --filters Name=replication-task-arn,Values="${DMS_TASK_ARN}" \
        --region ap-northeast-2 \
        --query 'ReplicationTasks[0].ReplicationTaskStats.CDCLatencySource' \
        --output text 2>/dev/null || echo "9999")

      # None = 태스크 방금 시작, 통계 아직 수집 중 → 계속 대기
      if [ "${LAG}" = "None" ] || [ "${LAG}" = "null" ]; then
        RETRY=$((RETRY + 1))
        echo "  DMS 태스크 통계 수집 중 — 대기... (${RETRY}/${MAX_RETRY})"
        sleep 5
        continue
      fi

      echo "  현재 CDC lag: ${LAG}초"

      if [ "${LAG}" -le "${DMS_LAG_THRESHOLD}" ] 2>/dev/null; then
        echo "  [OK] CDC lag ${DMS_LAG_THRESHOLD}초 이하 — 동기화 완료"
        break
      fi

      RETRY=$((RETRY + 1))
      echo "  대기 중... (${RETRY}/${MAX_RETRY})"
      sleep 5
    done

    if [ "${RETRY}" -ge "${MAX_RETRY}" ]; then
      echo "  [WARN] CDC lag이 해소되지 않았습니다. 그래도 계속 진행하시겠습니까?"
      read -rp "  계속 진행하려면 Enter, 중단하려면 Ctrl+C ..."
    fi

    # 전환 완료 후 역방향 DMS 중단 — 온프레미스가 다시 Primary가 되므로 더 이상 불필요
    echo ""
    echo "[Step 4-A] 역방향 DMS 태스크 중단 (RDS→온프레미스 복제 종료)"
    aws dms stop-replication-task \
      --replication-task-arn "${DMS_TASK_ARN}" \
      --region ap-northeast-2 > /dev/null 2>&1 || true
    echo "  [OK] DMS 태스크 중단 완료"
  else
    echo "  [WARN] dms_task_arn_reverse 미설정 — DMS lag 확인 skip"
  fi

else

  # ── Case B: DB 손상 — pg_basebackup 전체 복구 ─────────────
  echo ""
  echo "[Case B] DB 손상 감지 — ansible 14_failback-db.yml 실행"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] Case B: pg_basebackup 복구 경로" >> "${LOG_FILE}"

  echo ""
  echo "[Step 4-B] ansible 14_failback-db.yml 실행"
  echo "  (pg_basebackup RDS->db-01 + Standby 편입 + Primary 승격 + Route53 + DMS 재시작)"
  ansible-playbook -i "${INVENTORY}" "${ANSIBLE_DIR}/14_failback-db.yml"
  if [ $? -ne 0 ]; then
    echo "  [ERROR] 14_failback-db.yml 실패. 로그 확인 후 재실행 필요."
    exit 1
  fi
  echo "  [OK] Step 4-B 완료"

fi

# ============================================================
# 이후 공통 처리 (Case A / B 동일)
# ============================================================

# ── Step 5. Route53 가중치 원복 (cloud weight → 0) ────────────
echo ""
echo "[Step 5] Route53 가중치 원복 (cloud weight → 0)"
HOSTED_ZONE_ID=$(grep 'route53_hosted_zone_id' "${ANSIBLE_DIR}/group_vars/all.yml" \
  | head -1 | awk '{print $2}' | tr -d '"')
CLOUDFRONT_DNS=$(grep 'cloudfront_domain' "${ANSIBLE_DIR}/group_vars/all.yml" \
  | head -1 | awk '{print $2}' | tr -d '"' || echo "d28pwawov09zx1.cloudfront.net")

aws route53 change-resource-record-sets \
  --hosted-zone-id "${HOSTED_ZONE_ID}" \
  --change-batch "{
    \"Changes\": [{
      \"Action\": \"UPSERT\",
      \"ResourceRecordSet\": {
        \"Name\": \"core-flow.site\",
        \"Type\": \"A\",
        \"SetIdentifier\": \"cloud\",
        \"Weight\": 0,
        \"AliasTarget\": {
          \"HostedZoneId\": \"Z2FDTNDATAQYW2\",
          \"DNSName\": \"${CLOUDFRONT_DNS}\",
          \"EvaluateTargetHealth\": false
        }
      }
    }]
  }" \
  --region ap-northeast-2 > /dev/null 2>&1 && \
  echo "  [OK] cloud weight → 0 완료" || \
  echo "  [WARN] Route53 가중치 원복 실패 — 수동 확인 필요"

# ── Step 6. kubectl context → 온프레미스 클러스터 ─────────────
echo ""
echo "[Step 6] kubectl context 확인 (온프레미스 클러스터)"
CURRENT_CONTEXT=$(kubectl config current-context 2>/dev/null || echo "none")
echo "  현재 context: ${CURRENT_CONTEXT}"
if [ "${CURRENT_CONTEXT}" != "${ONPREM_CONTEXT}" ]; then
  echo "  context 전환: ${ONPREM_CONTEXT}"
  kubectl config use-context "${ONPREM_CONTEXT}"
fi
echo "  [OK] Step 6 완료"

# ── Step 7. ConfigMap 원복 (온프레미스 DB 엔드포인트) ─────────
echo ""
echo "[Step 7] ConfigMap 원복 -> 온프레미스 DB 엔드포인트 적용"
kubectl apply -f "${CONFIGMAP_ONPREM}" -n "${NAMESPACE}"
echo "  [OK] Step 7 완료"

# ── Step 8. 파드 재시작 ───────────────────────────────────────
echo ""
echo "[Step 8] 파드 rollout restart (backend / frontend)"
kubectl rollout restart deployment/backend deployment/frontend -n "${NAMESPACE}"

# ── Step 9. 파드 정상화 대기 ──────────────────────────────────
echo ""
echo "[Step 9] 파드 Running 상태 대기..."
kubectl rollout status deployment/backend  -n "${NAMESPACE}" --timeout=120s
kubectl rollout status deployment/frontend -n "${NAMESPACE}" --timeout=120s
echo "  [OK] Step 9 완료"

# ── Step 10. 서비스 상태 최종 확인 ────────────────────────────
echo ""
echo "[Step 10] 서비스 상태 확인"
kubectl get pods -n "${NAMESPACE}"
echo ""
kubectl get svc  -n "${NAMESPACE}"

# ── 복구 시간 측정 완료 ───────────────────────────────────────
END_TIME=$(date +%s)
DURATION=$((END_TIME - START_TIME))
echo ""
echo "======================================================="
echo "  FAILBACK 완료 [${DB_HEALTH}] : $(date)"
echo "  소요 시간: ${DURATION}초 (약 $((DURATION / 60))분 $((DURATION % 60))초)"
echo "======================================================="
echo "[$(date '+%Y-%m-%d %H:%M:%S')] FAILBACK 완료 (${DB_HEALTH}) / 소요: ${DURATION}초" >> "${LOG_FILE}"
