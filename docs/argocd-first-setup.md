# ArgoCD 초기 설치 및 트러블슈팅 기록

## 1. 개요

- **목적**: ArgoCD를 통한 GitOps 기반 자동 배포 구성
- **설치 방식**: Helm (argo/argo-cd v5.51.6)
- **배포 대상**: K8s Control Plane (master 노드)
- **Ansible 플레이북**: `ansible/11_setup-k8s-resources.yml`

---

## 2. 설치 흐름

```
1. Namespace 생성 (prod, monitoring, cicd, vault, argocd)
2. Harbor imagePullSecret 생성 (각 namespace별)
3. Helm repo 등록 (hashicorp, prometheus, argo)
4. 오픈소스 이미지 Harbor 업로드 (push-images-to-harbor.sh)
5. hometax Helm 설치
6. ArgoCD Helm 설치
7. ArgoCD Application CRD 적용
8. 파드 상태 확인
```

---

## 3. 트러블슈팅

### 3-1. Namespace 생성 실패 — Git Merge Conflict 미해결

**에러**:
```
error: error validating "namespaces.yaml": error validating data: invalid object to validate
```

**원인**: `k8s/cluster/namespaces.yaml`에 Git merge conflict 마커(`<<<<<<< HEAD`, `>>>>>>> develop`)가 해결되지 않은 채 커밋되어 있었음

**해결**: conflict 마커 제거, 양쪽 브랜치 내용 병합
```yaml
# 최종 네임스페이스 목록
- prod
- monitoring
- cicd
- vault      # develop 브랜치에서 추가
- argocd     # label: env: argocd로 통일
```

---

### 3-2. ArgoCD Helm 설치 타임아웃 — Harbor 이미지 없음

**에러**:
```
Error: context deadline exceeded  (5분 타임아웃)
```

**파드 상태**: 전체 7개 파드 `ErrImagePull` / `ImagePullBackOff`

**상세 에러**:
```
Failed to pull image "10.0.40.201/library/argocd:v2.9.0": not found
```

**원인**: `push-images-to-harbor.sh` 스크립트가 잘못된 Harbor 주소(`harbor.10.0.40.111/library`)를 사용하여 이미지가 `10.0.40.201`에 push되지 않음

**해결**: VM에서 수동으로 이미지 push
```bash
docker pull quay.io/argoproj/argocd:v2.9.0
docker pull redis:7.0.11

docker tag quay.io/argoproj/argocd:v2.9.0 10.0.40.201/library/argocd:v2.9.0
docker tag redis:7.0.11 10.0.40.201/library/redis:7.0.11

docker login 10.0.40.201 -u admin -p <password>
docker push 10.0.40.201/library/argocd:v2.9.0
docker push 10.0.40.201/library/redis:7.0.11
```

---

### 3-3. ArgoCD 파드가 Worker 노드에 배치됨

**현상**: `kubectl get pods -n argocd -o wide` 결과 모든 파드가 worker1, worker2에 스케줄링

**원인**: 
- Control Plane에 `node-role.kubernetes.io/control-plane:NoSchedule` taint가 설정되어 있음
- ArgoCD Helm values에 tolerations/nodeSelector 미설정
- `global.nodeSelector`/`global.tolerations`는 argo-cd chart v5.51.6에서 지원하지 않음

**해결**: `k8s/argocd/values.yaml`에 **컴포넌트별로** nodeSelector + tolerations 추가
```yaml
# 모든 컴포넌트(server, controller, repoServer, redis, dex, applicationSet, notifications)에 개별 설정
server:
  nodeSelector:
    node-role.kubernetes.io/control-plane: ""
  tolerations:
    - key: node-role.kubernetes.io/control-plane
      effect: NoSchedule
# ... (나머지 6개 컴포넌트도 동일)
```

**확인**: `kubectl get pods -n argocd -o wide` → NODE 컬럼이 `master`인지 확인

---

### 3-4. ArgoCD 웹 UI 접속 불가 — NodePort 타임아웃

**현상**: `https://localhost:8443` 접속 시 `ERR_TIMED_OUT`

**네트워크 경로**:
```
로컬 브라우저 → SSH 터널(bastion) → master:30443(NodePort)
```

**원인**: Bastion → Master 간 포트 30443/9443이 보안그룹에서 허용되지 않아 SSH -L 터널이 동작하지 않음

**해결**: SSH Jump Host 방식으로 직접 master에 연결
```bash
# 로컬에서 실행
ssh -i hybrid-cloud-dr-key.pem \
  -J ubuntu@<bastion-EIP> \
  -L 8443:localhost:9443 \
  ubuntu@<master-private-IP> \
  "kubectl port-forward svc/argocd-server -n argocd 9443:443 --address 127.0.0.1"
```

**접속**: `https://localhost:8443`

---

## 4. ArgoCD 접속 정보

| 항목 | 값 |
|------|-----|
| URL | `https://localhost:8443` (SSH Jump + port-forward) |
| ID | `admin` |
| PW | 초기 비밀번호 확인 명령어 참조 |

```bash
# 초기 admin 비밀번호 확인
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath="{.data.password}" | base64 -d && echo
```

---

## 5. ArgoCD GitOps 동작 방식

```
[BE/FE CI] → Harbor 이미지 push → values.yaml 태그 업데이트 → Git push
    ↓
[ArgoCD] → Git 폴링 (~3분) → 변경 감지 → Helm 차트 자동 배포 (prod namespace)
```

- **감시 대상**: `https://github.com/2Team-Sessac/2TEAM-Infra` main 브랜치, `k8s/charts/hometax/` 경로
- **자동 동기화**: prune(삭제), selfHeal(복구) 활성화
- **Application 이름**: `nts-dr`

---

## 6. 관련 파일

| 파일 | 역할 |
|------|------|
| `k8s/argocd/values.yaml` | ArgoCD Helm 설치 설정 (이미지, 노드 배치) |
| `k8s/argocd/application.yaml` | ArgoCD Application CRD (GitOps 대상 정의) |
| `k8s/charts/hometax/values.yaml` | 애플리케이션 Helm values (ArgoCD가 감시) |
| `ansible/11_setup-k8s-resources.yml` | 전체 설치 자동화 플레이북 |
| `k8s/cluster/namespaces.yaml` | K8s 네임스페이스 정의 |

---

## 7. 참고사항

- `push-images-to-harbor.sh`는 여전히 이전 IP(`10.0.40.111`)를 사용 중 — 별도 담당자 수정 필요
- `.github/workflows/deploy.yml` (Helm upgrade CI)는 ArgoCD 정상 동작 확인 후 삭제 예정
- ArgoCD Helm chart v5.51.6에서는 `global` 레벨의 nodeSelector/tolerations 미지원 → 컴포넌트별 설정 필수
