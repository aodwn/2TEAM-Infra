# Ansible DB 구성 코드 — 2Team-Sessac
국세청 DR 프로젝트 | 온프레미스 DB 구축 자동화

---

## 파일 구조

```
ansible_db_final/
├── inventory.ini                 → 서버 IP 목록 (팀 서버 IP로 수정 필요)
├── group_vars/
│   ├── all.yml                   → 전체 공통 변수 (DB 접속 정보, S3 버킷 등)
│   └── app.yml                   → 앱서버 전용 변수
├── templates/
│   ├── pg_hba.conf.j2            → PostgreSQL 접근 제어 템플릿
│   ├── application.properties.j2 → Spring Boot DB 연결 설정 템플릿
│   └── backup.sh.j2              → pg_dump 백업 스크립트 템플릿
├── ping-test.yml                 → 서버 연결 테스트
├── 1_install-postgresql.yml      → PostgreSQL 16 설치 (Primary + Standby)
├── 2_setup-replication.yml       → Streaming Replication 구성
├── 3_setup-backup.yml            → WAL 아카이브 + pg_dump cron
├── 4_deploy-app-config.yml       → 앱서버 DB 연결 설정 배포
├── 5_verify-all.yml              → 전체 상태 확인
└── 6_restore-to-rds.yml          → 재해 발생 시 RDS 복구 스크립트 배포
```

---

## 팀 서버 적용 전 필수 수정 사항

### 1. inventory.ini 수정 (IP 4개)

```ini
[db_primary]
db-primary ansible_host=10.0.20.10  ← 팀 DB Primary 실제 IP로 변경

[db_standby]
db-standby ansible_host=10.0.21.10  ← 팀 DB Standby 실제 IP로 변경

[app]
app-01 ansible_host=10.0.10.10  ← 팀 앱서버 01 실제 IP로 변경
app-02 ansible_host=10.0.11.10  ← 팀 앱서버 02 실제 IP로 변경
```

### 2. group_vars/all.yml 확인 및 수정

```yaml
db_name: "hometax_db"              ← 팀 DB 이름 확인
db_user: "hometax"                 ← 팀 DB 유저 확인
db_password: "hometax"             ← 팀 비밀번호로 변경
db_replication_password: "Repl1234" ← 팀 복제 비밀번호로 변경
db_primary_ip: "10.0.20.10"        ← Primary 실제 IP로 변경
s3_bucket: "nts-db-backup-2team"   ← 팀 S3 버킷 이름 확인
rds_endpoint: "your-rds.ap-northeast-2.rds.amazonaws.com"  ← terraform 3-compute apply 시 자동 주입 (직접 수정 불필요)
```

### 3. 팀 인프라 올라오면 확인할 것

```
1. EC2 콘솔에서 각 서버 프라이빗 IP 확인
2. inventory.ini IP 4개 수정
3. group_vars/all.yml 에서 db_primary_ip 수정
4. S3 버킷 이름 확인 후 수정
5. ping-test.yml 먼저 실행해서 연결 확인
```

Terraform으로 EC2 뜨면 output으로 IP 나올 텐데 그거 보고 바꾸면 돼요!

---

## 실행 순서

### 반드시 하나씩 실행하고 성공 확인 후 다음으로 넘어가세요

```bash
# 0. 연결 테스트 (항상 먼저)
ansible-playbook -i inventory.ini ping-test.yml
# 전부 SUCCESS 확인 후 진행

# 1. PostgreSQL 16 설치 (Primary + Standby 동시)
ansible-playbook -i inventory.ini 1_install-postgresql.yml
# PostgreSQL 버전 로그 확인 후 진행

# 2. Streaming Replication 구성 (Primary → Standby)
ansible-playbook -i inventory.ini 2_setup-replication.yml
# state=streaming 확인 후 진행

# 3. WAL 아카이브 + pg_dump 백업 (Primary만)
ansible-playbook -i inventory.ini 3_setup-backup.yml
# S3 연결 성공 확인 후 진행

# 4. 앱서버 DB 연결 설정 배포
ansible-playbook -i inventory.ini 4_deploy-app-config.yml
# DB 연결 성공 확인 후 진행

# 5. 전체 상태 확인 (언제든 실행 가능)
ansible-playbook -i inventory.ini 5_verify-all.yml

# 6. RDS 복구 스크립트 배포 (서울 RDS 생성 후 실행)
ansible-playbook -i inventory.ini 6_restore-to-rds.yml
```

---

## 각 Playbook 역할 요약

| 파일 | 대상 | 역할 |
|------|------|------|
| ping-test.yml | 전체 | SSH 연결 테스트 |
| 1_install-postgresql.yml | Primary + Standby | PostgreSQL 16 설치, 타임존 KST, 로그 설정 |
| 2_setup-replication.yml | Primary → Standby | 복제 설정, 계정/DB 생성, pg_basebackup |
| 3_setup-backup.yml | Primary만 | WAL 아카이브 S3, pg_dump cron 10분 |
| 4_deploy-app-config.yml | 앱서버만 | application.properties 배포, DB 연결 확인 |
| 5_verify-all.yml | 전체 | 복제 상태, 읽기전용, Spring Boot 헬스체크 |
| 6_restore-to-rds.yml | Primary만 | RDS 복구 스크립트 배포 |

---

## 재해 발생 시 복구 순서

```bash
# Primary 서버에서 실행

# 1. RDS 연결 확인
/home/ubuntu/check-rds.sh

# 2. 최신 백업으로 RDS 복구
/home/ubuntu/restore-to-rds.sh

# 3. 특정 시점으로 복구 (파일명 지정)
/home/ubuntu/restore-to-rds.sh backup_20260403_100000.sql
```

---

## 주의사항

```
3_setup-backup.yml 실행 전
  → EC2 db-primary에 IAM 역할(AmazonS3FullAccess) 연결 필요

6_restore-to-rds.yml 실행 전
  → rds_endpoint · dms_task_arn 은 terraform 3-compute apply 후 자동 주입됨
  → VPN으로 도쿄 ↔ 서울 연결 확인 필요

비밀번호는 반드시 팀 것으로 변경
  → db_password, db_replication_password
```

---

## IP 기준 (Terraform variables.tf)

| 서버 | 서브넷 | IP |
|------|--------|-----|
| DB Primary | subnet-db-a (10.0.20.0/24) | 10.0.20.10 |
| DB Standby | subnet-db-c (10.0.21.0/24) | 10.0.21.10 |
| App 01 | subnet-app-a (10.0.10.0/24) | 10.0.10.10 |
| App 02 | subnet-app-c (10.0.11.0/24) | 10.0.11.10 |
