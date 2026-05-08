# 기본 인프라 자동화 점검

> 대상: 팀원 담당 플레이북 (K8s, PostgreSQL, NFS, Harbor)  
> 점검일: 2026-04-17

## 전체 평가: 잘 구현된 편 ✅

역할 분리 명확, 설치 후 검증 단계 일관적, idempotency 대부분 고려, DR 핵심 요소(WAL/DMS/Streaming Replication) 모두 구현됨.

---

## 플레이북별 평가

### `0_install-k8s.yml` ✅

| 항목 | 상태 |
|------|------|
| kubespray 버전 고정 (`v2.24.0`) | ✅ |
| `async: 3600 / poll: 30` 장시간 처리 | ✅ |
| 노드 상태 확인 + `retries: 10` | ✅ |
| kubeconfig 권한 설정 (`0600`) | ✅ |

**참고**: 실행 전 `management_bootstrap=true` terraform 적용 선행 필요 (인터넷 접근). 주석에 "NAT 필요"만 명시되어 있고 terraform 작업 선행조건은 별도 언급 없음.

---

### `1_install-postgresql.yml` ✅

| 항목 | 상태 |
|------|------|
| 공식 PostgreSQL 저장소 추가 (`creates:` idempotent) | ✅ |
| 타임존 KST 강제 설정 | ✅ |
| 포트 고정 (`lineinfile`) | ✅ |
| 로그 설정 (`blockinfile`) | ✅ |
| 설치 후 버전 확인 | ✅ |

---

### `2_setup-replication.yml` ✅

| 항목 | 상태 |
|------|------|
| Primary / Standby / 검증 3-play 분리 | ✅ |
| `pg_basebackup -R` (standby.signal 자동 생성) | ✅ |
| DMS CDC용 `REPLICATION` 속성 부여 | ✅ |
| 최종 `pg_stat_replication` 상태 검증 | ✅ |

**⚠️ 개선 권장**: `pg_basebackup` shell task에 `no_log: true` 없음 → Ansible 로그에 `PGPASSWORD` 평문 출력됨.

```yaml
# 현재
- name: pg_basebackup 실행
  shell: |
    PGPASSWORD="{{ db_replication_password }}" pg_basebackup ...

# 권장
  no_log: true  # 추가
```

---

### `3_setup-backup.yml` ✅

| 항목 | 상태 |
|------|------|
| IAM Role 기반 S3 연결 (configure 불필요) | ✅ |
| 10분 주기 cron pg_dump (RPO 대비) | ✅ |
| 수동 백업 테스트 실행 + 결과 확인 | ✅ |
| WAL 아카이브 S3 업로드 확인 | ✅ |

**⚠️ 즉시 확인 필요**: `s3_bucket` 이름 불일치

```yaml
# ansible/group_vars/all.yml
s3_bucket: "2team-hometax-db"

# CLAUDE.md 명시값
s3_bucket: "nts-db-backup-2team"
```

둘 중 실제 S3 버킷 이름과 일치하는 값으로 통일 필요. 불일치 시 WAL 아카이브 및 pg_dump 백업이 `access denied` 또는 `NoSuchBucket`으로 실패함.

---

### `7_install-nfs.yml` ⚠️ 최소 구현

| 항목 | 상태 |
|------|------|
| NFS 설치 + exports 설정 + 서비스 시작 | ✅ |
| `showmount -e` 동작 확인 | ✅ |
| 헤더/주석 없음 | ℹ️ |
| `no_root_squash` + `mode: "0777"` | ℹ️ |

**참고**: `no_root_squash`와 `0777`은 K8s PV/PVC 환경에서 관행적이나, 프로젝트가 웹쉘 방어 시나리오를 강조하는 만큼 NFS 클라이언트 범위(`10.0.0.0/8`)가 넓어 문서화 필요.

---

### `8_install-harbor.yml` ⚠️

| 항목 | 상태 |
|------|------|
| Docker 설치 + Harbor offline 설치 | ✅ |
| 자체 서명 인증서 생성 (`creates:` idempotent) | ✅ |
| Harbor API ping + retry | ✅ |
| `nts-dr` 프로젝트 자동 생성 | ✅ |

**⚠️ 재설치 idempotency 없음**

```yaml
- name: Harbor 설치 실행
  command: ./install.sh   # creates 조건 없음
  # 재실행 시 Harbor 컨테이너 재생성 → 서비스 순단 가능
```

개선 방법: `harbor` 컨테이너 존재 여부 확인 후 skip

```yaml
- name: Harbor 실행 여부 확인
  command: docker ps --filter "name=harbor-core" -q
  register: harbor_running
  changed_when: false

- name: Harbor 설치 실행
  command: ./install.sh
  args:
    chdir: "{{ harbor_install_path }}"
  when: harbor_running.stdout == ""
```

**⚠️ `library` 프로젝트 자동 생성 없음**

`values.yaml.j2` 전체에서 `{{ harbor_ip }}/library/prometheus`, `/library/grafana` 등 `library` 프로젝트 경로 사용. Harbor 기본 설치 시 `library` public 프로젝트가 자동 생성되지 않으면 이미지 push/pull 실패.

```yaml
# nts-dr 프로젝트는 생성하는데:
- name: Harbor nts-dr 프로젝트 생성
  uri:
    url: ".../projects"
    body:
      project_name: "nts-dr"

# library 프로젝트 생성 태스크 없음 ← 확인 필요
```

Harbor 기본 설치에 `library` 프로젝트가 포함되는지 확인. 없으면 동일 방식으로 태스크 추가 필요.

---

### `10_configure-docker-registry.yml` ✅

| 항목 | 상태 |
|------|------|
| containerd CA 등록 (worker, control_plane) | ✅ |
| Docker CA 등록 (automation) | ✅ |
| 시스템 CA store 갱신 | ✅ |
| Harbor docker login 검증 | ✅ |

---

### `5_verify-all.yml` ✅

| 항목 | 상태 |
|------|------|
| Primary / Standby PostgreSQL 상태 | ✅ |
| K8s 노드 Ready 전체 확인 | ✅ |
| backend actuator health 확인 | ✅ |
| HPA 상태 확인 | ✅ |
| Harbor API ping | ✅ |
| NFS 서비스 상태 | ✅ |

---

## 이슈 요약

| 우선순위 | 항목 | 관련 파일 |
|----------|------|-----------|
| ⚠️ 즉시 확인 | `s3_bucket` 이름 불일치 | `all.yml` |
| ⚠️ 단기 | Harbor 재설치 idempotency 없음 | `8_install-harbor.yml` |
| ⚠️ 단기 | `library` Harbor 프로젝트 생성 누락 | `8_install-harbor.yml` |
| ℹ️ 개선 | `pg_basebackup` `no_log` 누락 | `2_setup-replication.yml` |
| ℹ️ 개선 | 민감 정보 평문 (`all.yml`) | `group_vars/all.yml` — Vault 이관 예정 |
