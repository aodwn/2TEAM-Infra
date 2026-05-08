# Terraform IAM 계정 관리

2TEAM-Infra 프로젝트의 팀원 IAM 계정을 Terraform으로 생성 및 관리하는 방법.

---

## 개요

### 구성 요소

- **IAM 그룹 2개**
  - `2team-dr-admin` — 팀장 1명, `AdministratorAccess` 권한
  - `2team-dr-engineer` — 팀원 3명, `PowerUserAccess` 권한

- **S3 버킷**
  - 프로젝트용 스토리지 (`2team-dr-storage`)
  - 버전 관리 활성화, AES256 암호화, 퍼블릭 접근 차단

- **계정 비밀번호 정책**
  - 최소 12자, 대소문자+숫자+특수문자 필수
  - 90일 만료, 5개 비밀번호 재사용 금지

---

## 파일 구조

```
terraform/
├── versions.tf                  # Terraform/AWS 프로바이더 설정
├── variables.tf                 # 입력 변수 선언
├── terraform.tfvars.example     # 변수 입력 템플릿 (커밋됨)
├── s3.tf                        # S3 버킷 리소스
├── iam.tf                       # IAM 그룹, 사용자, 정책
└── outputs.tf                   # 콘솔 로그인 URL, 초기 비밀번호
```

### 각 파일 설명

#### versions.tf
Terraform 및 AWS 프로바이더 버전 설정
- Terraform 1.6.0 이상 필요
- AWS 프로바이더 5.0 이상 필요

#### variables.tf
필수 입력 변수:
- `team_lead_username` — 팀장 IAM 사용자 이름 (영문, 특수문자 제외)
- `engineer_usernames` — 팀원 3명 이름 리스트

선택 입력 변수:
- `aws_region` (기본값: `ap-northeast-2`)
- `project_name` (기본값: `2team-dr`)

#### terraform.tfvars.example
변수 입력 템플릿. 이 파일은 **커밋됨**.
```hcl
team_lead_username = "팀장이름"
engineer_usernames = ["팀원1", "팀원2", "팀원3"]
```

실제 값은 `terraform.tfvars` 파일에 입력하며, 이 파일은 `.gitignore`에 포함되어 커밋되지 않음.

#### s3.tf
프로젝트 S3 버킷:
- 버킷 이름: `{project_name}-storage` (예: `2team-dr-storage`)
- 버전 관리 활성화
- AES256 기반 서버 측 암호화
- 퍼블릭 접근 완전 차단

#### iam.tf
IAM 리소스:
1. **aws_iam_account_password_policy** — 계정 전체 비밀번호 정책
2. **aws_iam_group** (2개) — admin, engineer
3. **aws_iam_group_policy_attachment** — 그룹에 AWS 관리형 정책 연결
4. **aws_iam_user** (4명) — 팀장 1명, 팀원 3명
5. **aws_iam_user_login_profile** — 각 사용자의 초기 로그인 프로필
   - `password_reset_required = true` — 첫 로그인 시 비밀번호 변경 강제
6. **aws_iam_user_group_membership** — 사용자를 그룹에 할당

#### outputs.tf
주요 출력:
- `console_login_url` — IAM 콘솔 로그인 URL
- `team_lead_arn` / `engineer_arns` — 사용자 ARN
- `s3_bucket_name` — 프로젝트 S3 버킷 이름
- `initial_passwords` (sensitive) — 초기 비밀번호 (팀장만 접근)

---

## 사용 방법

### Step 1: 사전 준비

AWS 자격증명 환경변수 설정 (팀장):
```bash
export AWS_ACCESS_KEY_ID=your_access_key
export AWS_SECRET_ACCESS_KEY=your_secret_key
export AWS_DEFAULT_REGION=ap-northeast-2
```

또는 AWS CLI 설정:
```bash
aws configure
```

### Step 2: terraform.tfvars 작성

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
```

`terraform.tfvars`를 편집하여 팀원 이름 입력:
```hcl
aws_region   = "ap-northeast-2"
project_name = "2team-dr"

# 팀장 이름 (영문, 예: donghan)
team_lead_username = "donghan"

# 팀원 3명 이름 (영문, 예: member1, member2, member3)
engineer_usernames = ["member1", "member2", "member3"]
```

**주의:** `terraform.tfvars`는 `.gitignore`에 포함되어 있으므로 절대 커밋하지 마세요.

### Step 3: Terraform 초기화 및 검증

```bash
terraform init
terraform validate
terraform plan
```

`terraform plan` 출력을 검토하여 생성될 리소스 확인. 
PR을 통해 팀원과 공유 후 진행.

### Step 4: 리소스 생성

```bash
terraform apply
```

생성 대기 시간: 1-2분

### Step 5: 초기 비밀번호 확인 및 배포

생성 완료 후:
```bash
terraform output -json initial_passwords
```

출력 예시:
```json
{
  "donghan": "GenPw123!@#",
  "member1": "GenPw456!@#",
  "member2": "GenPw789!@#",
  "member3": "GenPw012!@#"
}
```

각 팀원에게 다음 정보를 **개인 메시지**로 전달:
- IAM 콘솔 로그인 URL: `terraform output console_login_url`
- 자신의 username 및 초기 비밀번호

---

## 팀원 첫 로그인 프로세스

### 1단계: 콘솔 로그인
1. `https://{ACCOUNT_ID}.signin.aws.amazon.com/console` 접속
2. Username 입력: `member1` (또는 할당받은 이름)
3. 초기 비밀번호 입력

### 2단계: 비밀번호 변경 (강제)
로그인 후 비밀번호 변경 대화창이 나타남.
새로운 비밀번호로 변경.

### 3단계: IAM 콘솔 접근 확인
**IAM > 사용자** 메뉴에서 자신의 계정 정보 확인 가능.

### 4단계: CLI 접근키 생성 (선택사항)

로컬 터미널에서 AWS CLI 사용을 위해 접근키 생성:
```bash
aws iam create-access-key --user-name member1
```

출력된 `AccessKeyId`와 `SecretAccessKey`를 로컬 `~/.aws/credentials`에 저장:
```
[2team-member1]
aws_access_key_id = AKIAIOSFODNN7EXAMPLE
aws_secret_access_key = wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY
region = ap-northeast-2
```

이후 AWS CLI 사용:
```bash
aws ec2 describe-instances --profile 2team-member1
```

**주의:** 접근키는 절대 git 리포지토리에 커밋하지 마세요. `~/.aws/credentials`는 개인 PC에만 저장됨.

---

## 권한 수준

### admin 그룹 (팀장)
- **정책:** `AdministratorAccess` (AWS의 최고 관리자 권한)
- **권한:** 모든 AWS 서비스, 모든 작업 가능
- **용도:** 프로젝트 리소스 생성/삭제, IAM 관리, 팀 계정 관리

### engineer 그룹 (팀원)
- **정책:** `PowerUserAccess`
- **권한:** 모든 AWS 서비스 접근 (IAM 및 Organizations 제외)
- **제외:** IAM 사용자/그룹/역할 생성, 권한 변경 등 자신의 권한을 초과하는 작업
- **용도:** EC2, EKS, RDS, VPC 등 서비스 리소스 생성/관리

---

## S3 버킷 사용

생성된 S3 버킷 (`2team-dr-storage`)은 프로젝트 전체가 공유:
- 설정 파일 저장
- 백업 데이터 저장
- 재해복구 시뮬레이션 파일 저장

버킷 접근:
```bash
# 버킷 내 파일 목록 확인
aws s3 ls s3://2team-dr-storage/

# 파일 업로드
aws s3 cp myfile.txt s3://2team-dr-storage/

# 파일 다운로드
aws s3 cp s3://2team-dr-storage/myfile.txt .
```

---

## 비밀번호 정책

계정 전체에 적용되는 비밀번호 정책:

| 요소 | 규칙 |
|------|------|
| 최소 길이 | 12자 이상 |
| 대문자 | 필수 |
| 소문자 | 필수 |
| 숫자 | 필수 |
| 특수문자 | 필수 |
| 최대 유효기간 | 90일 |
| 재사용 금지 | 최근 5개 비밀번호 재사용 불가 |
| 하드 만료 | 없음 (만료 후 자동 로그아웃 없음) |

팀원이 비밀번호를 자주 변경하고 싶으면:
```bash
# AWS 콘솔의 IAM > 보안 자격증명 > 비밀번호 변경
# 또는 AWS CLI
aws iam change-password --old-password OLD_PW --new-password NEW_PW
```

---

## 리소스 삭제

프로젝트 종료 후 모든 리소스 삭제:

```bash
cd terraform
terraform destroy
```

삭제되는 리소스:
- 모든 IAM 사용자
- IAM 그룹
- 계정 비밀번호 정책
- S3 버킷

**주의:** `force_destroy = true` 설정으로 인해 사용자가 접근키를 생성했어도 강제 삭제됨. 사전에 접근키 삭제 필수.

---

## 문제 해결

### S3 버킷 이름 충돌
```
Error: Error creating S3 bucket: BucketAlreadyOwnedByYou
```
S3 버킷 이름은 전 세계 고유해야 함.
해결: `terraform.tfvars`에서 `project_name` 변경 (예: `2team-dr-v2`)

### 비밀번호 분실
팀장이 `terraform output initial_passwords` 재실행 불가 (state에 저장된 값 조회만 가능).
팀원이 비밀번호를 분실했으면 팀장이 AWS 콘솔에서 리셋:
```bash
aws iam create-login-profile --user-name member1 --password NewTempPassword123! --password-reset-required
```

### 접근 거부
팀원이 특정 작업 불가 (예: IAM 사용자 생성):
- PowerUserAccess 정책의 제한으로 의도된 동작
- 팀장에게 요청

---

## 참고 자료

- [AWS IAM 공식 문서](https://docs.aws.amazon.com/iam/)
- [Terraform AWS Provider](https://registry.terraform.io/providers/hashicorp/aws/latest/docs)
- 프로젝트 README: `README.md`
