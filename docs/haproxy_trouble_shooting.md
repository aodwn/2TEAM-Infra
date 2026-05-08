# HAProxy / Ingress / GitOps 트러블슈팅 기록

`feat/haproxy-setup` 브랜치에서 HAProxy + TLS 종단 + ingress-nginx + hometax 앱 + 모니터링 + ArgoCD GitOps 스택을 배포하며 마주친 이슈와 해결 과정을 정리한다. 각 항목은 **증상 → 원인 → 조치 → 검증** 순으로 기록했다.

---

## 1. ingress-nginx 롤링 업데이트 데드락 (anti-affinity)

### 증상
`k8s/ingress-nginx/values.yaml` 수정 후 ArgoCD sync 시 신규 controller 파드가 계속 `Pending`.

```
FailedScheduling: 0/4 nodes are available:
  2 node(s) didn't satisfy existing pods anti-affinity rules,
  2 node(s) had untolerated taint {node-role.kubernetes.io/control-plane: }
```

### 원인
- 워커 노드는 `app-01`, `app-02` **2대뿐**.
- 기존 values 는 `replicaCount: 2` + `requiredDuringSchedulingIgnoredDuringExecution` (Hard anti-affinity) 로 "같은 노드에 두 개 공존 금지"를 강제.
- Rolling update 시 `maxSurge=1` 로 새 파드 한 개를 더 띄우려는데, 이미 두 노드에 **기존** controller 가 앉아 있어 앉을 곳이 없음.
- Anti-affinity 는 **대칭적으로 평가**된다. 즉 "신규 파드가 Soft 로 바뀌어도, 기존 파드가 Hard 면 여전히 블록"되므로 values 만 고쳐도 업데이트가 안 풀림.

### 조치
1. `k8s/ingress-nginx/values.yaml` 에서 `required...` → `preferredDuringSchedulingIgnoredDuringExecution` (weight 100) 로 완화.
   ```yaml
   replicaCount: 2
   affinity:
     podAntiAffinity:
       preferredDuringSchedulingIgnoredDuringExecution:
         - weight: 100
           podAffinityTerm:
             labelSelector:
               matchExpressions:
                 - key: app.kubernetes.io/name
                   operator: In
                   values: [ingress-nginx]
                 - key: app.kubernetes.io/component
                   operator: In
                   values: [controller]
             topologyKey: kubernetes.io/hostname
   ```
2. 기존 controller 파드 중 **하나를 수동 삭제**하여 ReplicaSet 교체를 풀어줌.
   - ReplicaSet 해시로 OLD/NEW 구분: `7b4758f9bb`(OLD) vs `75578f8568`(NEW).
   - ⚠️ 처음엔 실수로 `ingress-nginx-admission-create-*` (완료된 Job 파드) 를 지워서 의미 없었음. Job 파드가 아니라 **controller ReplicaSet 에 속한 OLD 파드**를 지워야 한다.

### 검증
- `kubectl -n ingress-nginx get pods -o wide` → controller 2개가 `app-01`, `app-02` 에 분산 배치 확인.
- 이후 values 수정 → ArgoCD sync → Pending 없이 정상 rolling update.

### 교훈
2노드 환경에서 `replicas >= 노드 수` 일 때 Hard anti-affinity 는 배포 deadlock 을 부른다. 노드가 3대 이상으로 늘면 스케줄러가 Soft 라도 자연 분산하므로 HA 의도는 유지된다.

---

## 2. Ansible 변수 재귀 에러: `recursive loop detected in template string: {{ db_password }}`

### 증상
```
fatal: [automation-01]: FAILED! => {"msg": "recursive loop detected in template string:
  {{ db_password }}"}
```

### 원인
`ansible/group_vars/automation.yml` 에 다음과 같이 **자기 자신을 참조**하는 정의가 있었음.
```yaml
db_name: "{{ db_name }}"
db_password: "{{ db_password }}"
```
`all.yml` 에 `db_name`, `db_password` 가 이미 같은 이름으로 선언돼 있으므로 Ansible 은 자동 상속. 같은 이름으로 `{{ db_name }}` 를 다시 지정하면 Jinja2 가 자기 자신을 해석하려다 무한 루프.

### 조치
`automation.yml` 에서 자기참조 두 줄 제거. 실제로 **이름이 다른** 별칭만 남김.
```yaml
# db_name, db_password 는 all.yml 에서 동일한 이름으로 자동 상속되므로 별칭 불필요
db_host: "{{ db_primary_ip }}"
db_port: "{{ db_primary_port }}"
db_username: "{{ db_user }}"
```

### 검증
플레이북 재실행 → `app-secret` 생성 task 정상 진행.

### 교훈
Ansible group_vars 에서 "별칭"을 만들 땐 **소스 변수명과 타겟 변수명이 달라야** 한다. 같으면 자동 상속된 값을 덮어쓰는 자기참조가 되어 재귀 에러.

---

## 4. hometax helm nil pointer: `image.repository` 분리 설계 결함

### 증상
```
TASK [hometax Helm 설치] FAILED!
Error: INSTALLATION FAILED: template: hometax/templates/frontend-deployment.yaml:...
  nil pointer evaluating interface {}.repository
```

### 원인
- 커밋 `e9e1624` 가 이미지 정보를 `image-tags.yaml` 로 분리했는데, Ansible 의 `helm install` 명령은 여전히 `-f values.yaml` 만 지정.
- 또한 `image-tags.yaml` 에 리터럴 `HARBOR_IP` 플레이스홀더가 박혀 있었지만, 레포 어디에도 이 문자열을 치환하는 로직 없음 → 설계상 이미 깨진 상태.

### 설계 의도 (바로잡은 분리 규칙)
| 파일 | 책임자 | 내용 |
|------|--------|------|
| `values.yaml.j2` → `values.yaml` | Ansible (인프라) | `harbor_ip` 의존 변수 (`image.repository`, `nfs.server`, `db.host` 등) |
| `image-tags.yaml` | CI (GitHub Actions) | 이미지 **tag** 만 — 커밋마다 자동 업데이트 |

두 파일이 `helm -f a -f b` 로 deep-merge 되어야 완전한 values 가 된다.

### 조치
1. `k8s/charts/hometax/values.yaml.j2` 에 `image.repository` 복원 (`{{ harbor_ip }}/nts-dr/frontend`, `{{ harbor_ip }}/nts-dr/backend`).
2. `k8s/charts/hometax/image-tags.yaml` 에서 리터럴 `HARBOR_IP` 제거 — **tag 만** 남김.
   ```yaml
   frontend:
     image:
       tag: "latest"
   backend:
     image:
       tag: "latest"
   ```
3. `ansible/11_setup-k8s-resources.yml` 의 helm install 에 `-f image-tags.yaml` 추가.
   ```yaml
   command: >
     helm upgrade --install hometax {{ repo_dir }}/k8s/charts/hometax
     -f {{ repo_dir }}/k8s/charts/hometax/values.yaml
     -f {{ repo_dir }}/k8s/charts/hometax/image-tags.yaml
     -n prod
     --wait
     --timeout 5m
   ```

### 검증
nil pointer 해소, 하지만 곧바로 5번 이슈로 넘어감 (이미지가 실제로 깨져 있었음).

---

## 5. hometax helm timeout: `backend:latest` CrashLoopBackOff

### 증상
helm install 이 `--wait --timeout 5m` 에서 `context deadline exceeded` 로 실패.

```
kubectl -n prod get pods
frontend-*-*     Running               (신규 태그)
backend-<old>-*  Running  AGE 5d21h    (5일 전 파드)
backend-<new>-*  CrashLoopBackOff  18 restarts
```

### 원인
- `backend:latest` 이미지가 Harbor 에 존재하지만 **실질적으로 깨져 있음**. 정확히는 **5일 전 마지막 성공 빌드** 그대로 — OLD 파드 AGE `5d21h` 와 일치.
- 즉 BE CI 가 5일간 한 번도 성공 못 해서 Harbor `backend:latest` 가 stale/broken 상태. 새로 pull 해서 띄우면 동일한 크래시가 재현됨.
- 근본 원인은 7번 (BE CI terraform output 실패) 에 있음.

### 조치 (안)
- 당장 배포를 띄우려면 기존 OLD 파드가 사용 중인 **실제 동작하는 SHA 태그**를 찾아 `image-tags.yaml` 에 고정.
  ```bash
  kubectl -n prod get pod backend-<old-hash>-* \
    -o jsonpath='{.spec.containers[0].image}'
  # → 10.0.40.201/nts-dr/backend:<SHA>
  ```
  `image-tags.yaml` 의 `backend.image.tag` 를 `"latest"` → `"<SHA>"` 로 변경.
- 근본 해결은 BE CI 수정 (7번).

### 검증
- SHA 고정 후 helm upgrade → 신규 backend 파드 정상 Running 확인.
- CI 정상화 후 태그를 `latest` 로 되돌릴지 / SHA 핀닝을 유지할지 정책 결정.

---

## 6. monitoring ComparisonError 잔존 + 브랜치 타겟 불일치

### 증상
1번 HAProxy 세팅과 별개로, 플레이북을 돌려도 `monitoring-stack`, `loki-stack`, `blackbox-exporter` 가 여전히 ComparisonError 로 남음.

### 원인 (이중 문제)
1. **플레이북이 git push 직전에 중단됨.**
   - 섹션 5 (hometax helm install) 가 5번 이슈로 timeout → 플레이북 실패 → 섹션 10 (git push) 가 **실행 자체를 안 함**.
   - 따라서 렌더된 monitoring values 파일들이 git 에 올라가지 않음 → ArgoCD 는 여전히 파일 없음.
2. **브랜치 미스매치.**
   - `k8s/argocd/monitoring-apps.yaml` 의 4개 Application `targetRevision` 은 `feat/haproxy-setup`.
   - 플레이북 push 타겟은 `HEAD:develop` 로 하드코딩.
   - 설령 push 가 성공해도 ArgoCD 가 보는 브랜치에는 파일이 없음.

### 조치 (안)
옵션 A — 플레이북 push 타겟을 동적으로:
```yaml
git push https://{{ argocd_username }}:{{ argocd_pat }}@github.com/.../2TEAM-Infra.git HEAD
```
(`HEAD` → 현재 체크아웃된 브랜치 그대로 push)

옵션 B — `monitoring-apps.yaml` 의 `targetRevision` 을 `develop` 로 되돌리기 (테스트용으로 `feat/haproxy-setup` 로 바꿔 둔 상태).

먼저 5번을 해결해서 플레이북이 완주하게 만든 뒤 A 또는 B 로 일관성 정리.

### 플랜: targetRevision 되돌릴 위치
- `k8s/argocd/ingress-apps.yaml:33`
- `k8s/argocd/monitoring-apps.yaml:31`, `:69`, `:106`, `:136`

---

## 7. BE CI terraform output 실패 (5번의 근본 원인)

### 증상
backend repo 의 GitHub Actions `BE CI` job 에서:
```
Error: Backend initialization required, please run "terraform init"
```
이후 step 이 모두 skip → Docker build/push 가 실행되지 않음.

### 원인
- CI 가 S3 에서 `terraform.tfstate` 를 다운로드한 뒤 `terraform output storage_private_ip` 로 Harbor IP 를 조회.
- 하지만 `terraform output` 은 단순히 tfstate 파일을 읽는 게 아니라 **`.terraform/` 디렉터리의 백엔드 설정**도 필요. `terraform init` 이 선행되지 않으면 에러.
- 결과: 5일째 CI 실패 → Harbor `backend:latest` 는 5일 전 마지막 성공 빌드 그대로 (5번 이슈의 OLD 파드 AGE 와 정확히 일치).

### 조치 (안)
`terraform output` 사용을 포기하고 tfstate JSON 을 `jq` 로 직접 파싱:
```yaml
- name: Extract Harbor IP from tfstate
  run: |
    aws s3 cp s3://<bucket>/<key>/terraform.tfstate /tmp/tfstate.json
    HARBOR_IP=$(jq -r '.outputs.storage_private_ip.value' /tmp/tfstate.json)
    echo "HARBOR_IP=$HARBOR_IP" >> $GITHUB_ENV
```
이 방식이면 `terraform init` 불필요 + backend 설정 의존 없음.

### 검증
- BE CI 재실행 → Docker build → `harbor/nts-dr/backend:<SHA>` push 성공 확인.
- `image-tags.yaml` 의 `backend.image.tag` 갱신 (CI 가 자동 커밋하도록 이미 구성되어 있는지 확인 필요).
- 배포 파이프라인 전체 재확인.

---

## 종합 순서 (롤백 없이 복구하려면)

1. **BE CI 수정** (7번): tfstate 를 `jq` 로 파싱.
   - 성공 후 `backend:<SHA>` 가 Harbor 에 올라옴.
2. **image-tags.yaml 의 backend 태그 고정** (5번): 새 `<SHA>` 로 업데이트.
3. **플레이북 재실행**
   - 섹션 5 hometax helm install 이 5m 안에 완주 → 섹션 10 git push 실행 → 4개 렌더 values 가 레포에 올라감.
4. **브랜치 정합성** (6번):
   - `HEAD:develop` → `HEAD` 로 push 타겟 동적화, **또는**
   - `monitoring-apps.yaml` + `ingress-apps.yaml` 의 `targetRevision` 을 `develop` 로 복원.
5. **ArgoCD Refresh** → 6개 Application (ingress-nginx, monitoring-custom, nts-dr, monitoring-stack, loki-stack, blackbox-exporter) Healthy + Synced 확인.

---

## 회고 요점

- **템플릿 vs GitOps 경계**: Ansible 이 렌더링하는 파일을 ArgoCD 가 읽으려면 반드시 git push 까지 이어져야 한다. 단순히 "automation 서버 로컬에 렌더했다" 로 끝내면 GitOps 가 깨진다.
- **책임 분리의 비용**: `values.yaml`(인프라) + `image-tags.yaml`(CI) 분리는 깔끔하지만, `helm -f` 에 양쪽 다 지정하지 않으면 nil pointer. 분리할 때마다 "누가 언제 merge 하는가"를 함께 문서화해야 한다.
- **anti-affinity 는 대칭**: Hard→Soft 전환 시 기존 파드까지 롤아웃돼야 실효 있음. 전환 중 한 번은 수동으로 OLD 파드를 지워 교착 해제가 필요할 수 있다.
- **CI 실패의 하류 영향**: "왜 CrashLoopBackOff 가 나지?"의 진짜 원인이 5일 전 CI 실패인 경우가 있다. 이미지 레지스트리는 CI 성공 여부를 말해주지 않으므로, `kubectl get pod -o wide` 의 AGE 와 마지막 성공 CI 시각을 교차 확인하는 습관이 필요.

---

# HAProxy 실제 개통 트러블슈팅 (feat/haproxy-setup 최종 검증)

`ansible/13_install-haproxy.yml` 플레이북 성공 이후 실제 브라우저 접속 시 발생한 연쇄 장애를 단계별로 기록한다. 증상은 503 → 403 → 504 → ImagePullBackOff → 504 순으로 연쇄 발생했다.

---

## 8. 503 Service Unavailable — proxy-sg NodePort 아웃바운드 누락

### 증상
`https://core-flow.site` 접속 시 HAProxy 레벨에서 503. HAProxy 로그에 `backend ingress_nginx` 연결 타임아웃.

### 원인
`proxy-sg` 아웃바운드 규칙에 TCP 80/443만 열려 있었고, **TCP 31080 (ingress-nginx NodePort)** 로의 아웃바운드가 없었다.

```
트래픽 경로: HAProxy(proxy-sg) → worker NodePort :31080 (app-sg)
차단 지점:   proxy-sg 아웃바운드 TCP 31080 → 10.0.10.0/24, 10.0.11.0/24 미허용
```

Terraform `security_groups.tf`의 `proxy_to_app_nodeport_egress` 규칙이 포트 **30080** 으로 코드화되어 있었으나 실제 ingress-nginx NodePort는 **31080** (`k8s/ingress-nginx/values.yaml: nodePorts.http: 31080`). → 포트 불일치.

### 조치
AWS 콘솔에서 proxy-sg 아웃바운드에 TCP 31080 → `10.0.10.0/24`, `10.0.11.0/24` 수동 추가.

```bash
# 검증
curl -v http://10.0.10.225:31080/healthz  # → 200 OK
```

### 교훈
Terraform SG 코드의 NodePort(30080)와 ingress-nginx values.yaml의 NodePort(31080)가 불일치. **Terraform 코드화 필요** → `docs/terraform-sg-haproxy-request.md` 참조.

---

## 9. 403 Forbidden — ingress-nginx X-Forwarded-For IP 체인 신뢰 범위 누락

### 증상
503 해소 후 `/admin` 경로에서 403. Grafana ingress의 `whitelist-source-range: "211.34.202.232/32"` 가 거부.

### 원인
ingress-nginx의 `proxy-real-ip-cidr` 설정 미비로 인해 원본 클라이언트 IP 복원 실패.

**IPVS SNAT 체인**:
```
실제 클라이언트(211.34.202.x)
  → HAProxy(X-Forwarded-For 헤더 주입)
  → worker NodePort → IPVS SNAT
  → Calico VXLAN 캡슐화 (src: 10.233.105.x pod IP)
  → ingress-nginx pod
```

ingress-nginx는 X-Forwarded-For를 파싱할 때 `proxy-real-ip-cidr`에 등록된 IP만 신뢰한다. 초기 설정(`10.0.1.0/24, 10.0.3.0/24`)에 **Calico pod CIDR(10.233.0.0/16)** 과 **워커 노드 서브넷(10.0.10.0/24, 10.0.11.0/24)** 이 없어서 SNAT된 IP를 클라이언트 IP로 인식.

### 조치
`k8s/ingress-nginx/values.yaml`의 `proxy-real-ip-cidr`에 Calico 대역과 워커 서브넷 추가:

```yaml
config:
  use-forwarded-headers: "true"
  compute-full-forwarded-for: "true"
  proxy-real-ip-cidr: "10.0.1.0/24,10.0.3.0/24,10.233.0.0/16,10.0.10.0/24,10.0.11.0/24"
```

git push → ArgoCD auto-sync로 반영 (kubectl patch 방식은 ArgoCD selfHeal이 즉시 되돌림).

### 교훈
- ArgoCD `selfHeal: true` 환경에서 ConfigMap 임시 수정은 의미 없음. 반드시 git 수정 후 push.
- IPVS 모드 kube-proxy + Calico VXLAN 환경에서는 SNAT 홉이 2단계 이상 발생하므로 신뢰 CIDR을 충분히 넓게 잡아야 한다.

---

## 10. Grafana Init:0/1 — monitoring node Calico CNI K8s API 접근 불가

### 증상
Grafana 파드 재생성 시 `Init:0/1` 상태로 멈춤.

```
failed to setup network for sandbox: plugin type="calico" failed (add):
error getting ClusterInformation: Get "https://10.233.0.1:443/...":
dial tcp 10.233.0.1:443: i/o timeout
```

### 원인
Grafana 파드가 monitoring 노드(10.0.50.x)에 스케줄됨. Calico CNI 플러그인이 파드 네트워크 설정을 위해 K8s API(10.233.0.1:443 → NAT → automation 노드 6443)를 호출해야 하는데, SG 규칙 누락으로 차단:

- `monitoring-sg` 아웃바운드 TCP 6443 → 없음
- `automation-sg` 인바운드 TCP 6443 from monitoring-sg → 없음

### 조치
AWS 콘솔에서 수동 추가 (이후 Terraform에 이미 코드화):
- `monitoring-sg` 아웃바운드 TCP 6443 → `10.0.50.0/24`
- `automation-sg` 인바운드 TCP 6443 ← monitoring-sg

```bash
# 검증 (monitoring 노드에서)
curl -k https://10.0.50.136:6443  # → 403 (K8s API 응답, 네트워크 정상)
```

### 교훈
K8s 관리 영역이 별도 서브넷에 격리된 환경(monitoring ≠ control plane 서브넷)에서는 Calico CNI의 K8s API 접근 경로를 SG에 명시해야 한다.

---

## 11. 504 Gateway Timeout — worker ↔ monitoring Calico VXLAN 차단

### 증상
Grafana 파드 Running 후에도 `https://core-flow.site/admin` 에서 504. ingress-nginx(worker)에서 Grafana 서비스(monitoring)로 curl 시 무한 대기.

### 원인
ingress-nginx 파드(worker 노드)가 Grafana 파드(monitoring 노드)로 트래픽을 전송할 때 Calico VXLAN(UDP 4789)을 사용하는데, 양방향 허용이 없었음:

| SG | 방향 | UDP 4789 | 초기 상태 |
|---|---|---|---|
| monitoring-sg | inbound | from 10.0.0.0/16 | ✗ 없음 |
| app-sg | inbound | from 10.0.50.0/24 | ✗ 없음 |
| app-sg | outbound | to 10.0.50.0/24 | ✗ 없음 |

### 조치
3개 규칙 수동 추가 (이후 Terraform에 이미 코드화):
- `monitoring-sg` inbound UDP 4789 from `10.0.0.0/16`
- `app-sg` inbound UDP 4789 from `10.0.50.0/24`
- `app-sg` outbound UDP 4789 to `10.0.50.0/24`

```bash
# 검증
kubectl exec -n ingress-nginx deploy/ingress-nginx-controller -- \
  curl -s -o /dev/null -w "%{http_code}" \
  http://monitoring-stack-grafana.monitoring.svc.cluster.local:80
# → 301 (Grafana 응답)
```

### 교훈
app-sg와 automation-sg에는 이미 `cidr: 10.0.0.0/16` 대역의 VXLAN 규칙이 있었으나, monitoring-sg에는 없었다. 관리 영역 노드가 K8s 클러스터에 참여할 때마다 해당 SG에 VXLAN 규칙을 추가해야 한다.

---

## 12. ImagePullBackOff — harbor-secret 서버 IP 불일치

### 증상
frontend 파드 신규 생성 시 `ImagePullBackOff`:

```
authorization failed: no basic auth credentials
```

기존 파드(26h 전 기동)는 Running 상태 유지.

### 원인
`prod` 네임스페이스의 `harbor-secret`에 등록된 서버 주소가 `10.0.40.201`인데, `image-tags.yaml`의 이미지 저장소 주소는 `10.0.40.253`으로 불일치.

```bash
kubectl get secret -n prod harbor-secret \
  -o jsonpath='{.data.\.dockerconfigjson}' | base64 -d
# → {"auths":{"10.0.40.201": ...}}   ← 주소 불일치
```

기존 파드들은 노드에 이미지가 캐시되어 있어 pull 없이 기동. 신규 파드는 fresh pull 시도 → 인증 실패.

### 조치
올바른 서버 주소로 Secret 재생성:

```bash
kubectl create secret docker-registry harbor-secret \
  --docker-server=10.0.40.253 \
  --docker-username=admin \
  --docker-password=Harbor12345 \
  --namespace=prod \
  --dry-run=client -o yaml | kubectl apply -f -

kubectl rollout restart deployment/frontend -n prod
```

### 교훈
Harbor 서버 IP가 `10.0.40.201`(CLAUDE.md 문서)과 `10.0.40.253`(실제 사용)으로 혼재. `image-tags.yaml`, `harbor-secret`, CLAUDE.md 를 동일 IP로 통일해야 한다.

---

## 13. 504 Gateway Timeout — NetworkPolicy 허용 포트 불일치

### 증상
파드 Running, Endpoints 정상(200 on localhost)인데 ingress-nginx → frontend-svc curl 무한 대기.

```bash
kubectl exec -n ingress-nginx deploy/ingress-nginx-controller -- \
  curl http://frontend-svc.prod.svc.cluster.local:80
# 중단
```

### 원인
`k8s/charts/hometax/templates/networkpolicy.yaml`의 frontend 인바운드 허용 포트가 **3000**으로 설정되어 있었으나, frontend 컨테이너는 **포트 80**으로 서비스 중. 커널 레벨에서 패킷 drop(TCP 응답 없음, 연결 hang).

```yaml
# 수정 전 (잘못된 포트)
ingress:
- from:
  - namespaceSelector:
      matchLabels:
        kubernetes.io/metadata.name: ingress-nginx
  ports:
  - port: 3000  # ← 실제 컨테이너는 80을 사용
```

### 조치
`networkpolicy.yaml`에서 frontend 인바운드 포트 3000 → 80으로 수정 후 git push, ArgoCD sync.

### 교훈
NetworkPolicy의 drop은 TCP reject가 아닌 무응답(hang)으로 나타난다. curl 타임아웃 시 NetworkPolicy를 의심하고 `kubectl get networkpolicy -n <ns>` 로 먼저 확인.

---

## 14. 화면 무한 로딩 — 백엔드 DB 연결 실패

### 증상
프론트엔드 접속은 되나 데이터 로딩이 안 됨. 백엔드 로그:

```
HikariPool-1 - Connection is not available, request timed out after 30000ms
java.net.SocketTimeoutException: Connect timed out → 10.0.20.233:5432
```

### 진단 과정

```bash
# 1. ConfigMap, Secret, 파드 환경변수 순서대로 확인 → 모두 정상
kubectl get cm app-config -n prod -o yaml          # DB_HOST=10.0.20.233 ✓
kubectl exec -n prod deployment/backend -- env | grep DB  # 주입 확인 ✓

# 2. NetworkPolicy 확인 → 정상 (ArgoCD/Helm 관리, 10.0.20.233/32:5432 허용)
kubectl get networkpolicy backend-netpol -n prod -o yaml  # ✓

# 3. TCP 연결 테스트 → FAIL
kubectl exec -n prod deployment/backend -- \
  bash -c "timeout 5 bash -c 'cat < /dev/null > /dev/tcp/10.0.20.233/5432' && echo OK || echo FAIL"
# → FAIL (SG 레벨 차단)

# 4. app-sg 아웃바운드 확인 → TCP 5432 → db-sg 존재 ✓
# 5. db-sg 인바운드 확인 → TCP 5432 from app-sg 누락 ✗
```

### 원인

**1차 원인 — SG**: `db-sg` 인바운드에 app-sg 레퍼런스 룰 미적용.
- 기존 TCP 5432 룰: `10.0.20.0/24`, `10.0.21.0/24` (DB간 스트리밍 레플리케이션 전용)
- K8s 워커(`10.0.10.x`, `10.0.11.x`)에서 오는 트래픽을 허용하는 `from app-sg` 룰 누락
- Terraform `db_from_app_ingress` 리소스는 코드에 있으나 `terraform apply` 미실행 상태

**2차 원인 — k8s 정적 YAML IP 불일치**: `k8s/prod/` 하위 정적 파일들에 DB IP가 잘못 하드코딩.
- `k8s/prod/networkpolicy.yaml`: `cidr: 10.0.20.34/32` (오기입)
- `k8s/prod/configmap-failover.yaml`, `configmap-onprem.yaml`: `DB_HOST: "10.0.20.34"` (오기입)
- 실제 DB Primary IP: `10.0.20.233`
- ⚠️ 이 파일들은 Terraform output으로 자동 갱신되지 않아 수동 관리 필요.
  현재 운영에는 영향 없음(Helm/ArgoCD가 `values.yaml` 기준으로 덮어씀)

### 조치

1. **AWS 콘솔**: db-sg 인바운드에 TCP 5432 from app-sg 수동 추가
   - 소스: `sg-04dadee48dc7a096d` (Hybrid-Cloud-DR-sg-app)
   - 설명: `k8s worker to db`
   - Terraform `db_from_app_ingress` 리소스가 이미 있으므로 `terraform apply` 시 자동 반영 예정

2. **k8s 정적 YAML 수정** (코드 일관성):
   ```
   k8s/prod/networkpolicy.yaml       : 10.0.20.34/32 → 10.0.20.233/32
   k8s/prod/configmap-failover.yaml  : DB_HOST 10.0.20.34 → 10.0.20.233
   k8s/prod/configmap-onprem.yaml    : DB_HOST 10.0.20.34 → 10.0.20.233
   ```

3. 백엔드 재시작: `kubectl rollout restart deployment/backend -n prod`

### 검증

```bash
# TCP 연결 확인
kubectl exec -n prod deployment/backend -- \
  bash -c "timeout 5 bash -c 'cat < /dev/null > /dev/tcp/10.0.20.233/5432' && echo OK || echo FAIL"
# → OK

# NFS 쓰기 확인
kubectl exec -n prod deployment/backend -- ls /app/uploads/
# → 4-17 날짜 파일 확인 ✓
```

### 교훈
- Terraform 코드에 리소스가 있어도 `terraform apply` 전까지 콘솔에 반영되지 않는다. SG 연결 문제 시 인바운드/아웃바운드 **양방향** 모두 확인할 것.
- `k8s/prod/*.yaml` 정적 파일은 Terraform output으로 자동 갱신되지 않는다. 인프라 IP 변경 시 수동으로 동기화 필요.

---

## 종합 흐름 요약 (feat/haproxy-setup 최종 개통)

```
503 (proxy-sg TCP 31080 누락)
 ↓ proxy-sg 아웃바운드 31080 추가
403 (ingress-nginx real-ip CIDR 부족)
 ↓ proxy-real-ip-cidr에 10.233.0.0/16, 10.0.10.0/24, 10.0.11.0/24 추가
Init:0/1 (Calico CNI → K8s API 차단)
 ↓ monitoring-sg outbound 6443, automation-sg inbound 6443 추가
504 /admin (worker ↔ monitoring VXLAN 차단)
 ↓ monitoring-sg + app-sg UDP 4789 규칙 추가
ImagePullBackOff (harbor-secret IP 불일치)
 ↓ harbor-secret 10.0.40.253으로 재생성
504 / (NetworkPolicy 포트 3000 → 80 수정)
 ↓ networkpolicy.yaml 포트 80으로 수정
무한 로딩 (backend → DB 5432 차단)
 ↓ db-sg 인바운드 TCP 5432 from app-sg 추가
 ↓ k8s/prod 정적 YAML DB IP 10.0.20.34 → 10.0.20.233 수정
✅ https://core-flow.site 정상 서비스
✅ https://core-flow.site/admin (Grafana) 정상 접속
✅ NFS 파일 업로드 정상 동작
```
