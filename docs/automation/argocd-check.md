# ArgoCD 자동화 점검

> 대상: `ansible/11_setup-k8s-resources.yml`, `k8s/argocd/`  
> 점검일: 2026-04-17

---

## 구성 개요

```
ansible/11_setup-k8s-resources.yml        # ArgoCD 설치 + Application CR 등록
  └── k8s/argocd/values.yaml.j2           # ArgoCD Helm values (Ansible 렌더링)
  └── k8s/argocd/repo-secret.yaml         # Git PAT Secret 템플릿 (참조용)

k8s/argocd/
  ├── application.yaml                    # nts-dr (hometax 앱)
  ├── ingress-apps.yaml                   # ingress-nginx
  └── monitoring-apps.yaml               # Prometheus, Loki, Blackbox, custom
```

---

## 이슈 목록

### 🔴 P1 — `ingress-apps.yaml` apply 태스크 누락

`11_setup-k8s-resources.yml`에서 ArgoCD Application CR을 생성하는 태스크:

```yaml
# 있음 ✅
kubectl apply -f k8s/argocd/application.yaml
kubectl apply -f k8s/argocd/monitoring-apps.yaml

# 없음 ❌
kubectl apply -f k8s/argocd/ingress-apps.yaml
```

자동화 실행 후 ingress-nginx Application이 ArgoCD에 등록되지 않아 ingress-nginx가 ArgoCD 관리 밖에 놓임.

**수정**: `11_setup-k8s-resources.yml`의 "ArgoCD Application 생성" 태스크 그룹에 추가 필요

```yaml
- name: ArgoCD ingress-nginx Application 생성
  command: kubectl apply -f {{ repo_dir }}/k8s/argocd/ingress-apps.yaml
  register: ingress_app_result
```

---

### 🔴 P1 — git push → ArgoCD Application 생성 순서 역전

현재 `11_setup-k8s-resources.yml`의 실행 순서:

```
Step 7  : ArgoCD Application CR 생성  ← ArgoCD가 즉시 Git sync 시도
Step 7.5: Monitoring Applications 생성
Step 10 : values.yaml git push         ← 아직 Git에 없음 → sync 실패
```

ArgoCD는 Application CR 생성 즉시 `targetRevision: develop` 브랜치를 보는데, values.yaml이 아직 push되지 않아 kube-prometheus-stack / loki-stack 등이 sync 실패 상태로 시작됨.

**수정**: git push(Step 10)를 Application 생성(Step 7) 앞으로 이동

```
올바른 순서:
  Step 1  : namespace, StorageClass, metrics-server
  Step 2  : imagePullSecret
  Step 3  : Helm repo
  Step 4  : Harbor 이미지 업로드
  Step 5  : values.yaml 렌더링
  Step 10 : git push (values.yaml → develop)  ← 앞으로 이동
  Step 5  : hometax Helm 설치
  Step 7  : Monitoring Helm 설치
  Step 8  : ArgoCD Helm 설치
  Step 6.5: ArgoCD Git repo secret 등록
  Step 7  : ArgoCD Application CR 생성        ← 뒤로 이동
  Step 7.5: Monitoring Applications 생성
```

---

### ⚠️ P2 — `harbor-01` 호스트명 오류

```yaml
# 11_setup-k8s-resources.yml
vars:
  harbor_ip: "{{ hostvars['harbor-01']['ansible_host'] }}"
```

CLAUDE.md 기준 Harbor는 `storage-01`(NFS 서버)에 설치됨. 인벤토리에 `harbor-01` 그룹이 없으면 `undefined variable` 오류로 playbook 전체 실패.

**수정**:

```yaml
vars:
  harbor_ip: "{{ hostvars['storage-01']['ansible_host'] }}"
```

또는 `all.yml`의 `harbor_ip` 변수를 직접 참조:

```yaml
vars:
  harbor_ip: "{{ harbor_ip }}"  # all.yml에서 hostvars['storage-01'] 참조
```

---

### ⚠️ P2 — `argocd_pat` 미전달 시 git push silent skip

```yaml
- name: 렌더링된 values 파일 git push
  shell: |
    git push https://{{ argocd_username }}:{{ argocd_pat }}@...
  when: argocd_username is defined and argocd_pat is defined
```

`-e argocd_username=X -e argocd_pat=Y` 없이 실행하면 values.yaml이 로컬에만 렌더링되고 Git push가 skip됨. ArgoCD가 old values를 참조하게 되는데 오류 없이 통과함.

**조치**: 실행 가이드에 필수 명시

```bash
# 반드시 PAT 포함하여 실행
ansible-playbook -i inventory/hosts.ini 11_setup-k8s-resources.yml \
  -e "argocd_username=<github-user>" \
  -e "argocd_pat=<github-pat>"
```

---

## `k8s/argocd/` Application CR 검토

### `application.yaml` (nts-dr)

| 항목 | 설정 | 상태 |
|------|------|------|
| targetRevision | `develop` | ✅ |
| path | `k8s/charts/hometax` | ✅ |
| valueFiles | `values.yaml`, `image-tags.yaml` | ✅ (Ansible + CI 분리) |
| prune + selfHeal | true | ✅ |
| revisionHistoryLimit | 5 | ✅ |

### `ingress-apps.yaml` (ingress-nginx)

| 항목 | 설정 | 상태 |
|------|------|------|
| targetRevision | `develop` | ✅ |
| Helm chart | `ingress-nginx 4.10.1` | ✅ 버전 고정 |
| ServerSideApply | true | ✅ CRD 용량 초과 방지 |

### `monitoring-apps.yaml`

| 항목 | 설정 | 상태 |
|------|------|------|
| monitoring-stack targetRevision | `develop` | ✅ |
| loki-stack targetRevision | `develop` | ✅ |
| blackbox-exporter targetRevision | `develop` | ✅ |
| monitoring-custom targetRevision | `develop` | ✅ |
| kube-prometheus-stack | `51.2.0` 버전 고정 | ✅ |
| loki-stack | `2.9.11` 버전 고정 | ✅ |

### `values.yaml.j2` (ArgoCD Helm values)

| 항목 | 설정 | 상태 |
|------|------|------|
| 이미지 | `harbor_ip/library/argocd:v2.9.0` | ✅ Harbor 미러 사용 |
| ArgoCD 노드 배치 | `control_plane` only (`nodeSelector`) | ✅ |
| Redis / dex 등 전부 control_plane 배치 | ✅ | ✅ |

---

## 이슈 요약

| 우선순위 | 항목 |
|----------|------|
| 🔴 즉시 | `ingress-apps.yaml` apply 태스크 추가 |
| 🔴 즉시 | git push → Application 생성 순서 역전 수정 |
| ⚠️ 단기 | `harbor-01` → `storage-01` 호스트명 통일 |
| ⚠️ 단기 | 실행 가이드에 `-e argocd_pat` 필수 명시 |
