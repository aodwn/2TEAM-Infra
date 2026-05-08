# Skill: Issue Generator (/make-issue)
## 목적
`.github/ISSUE_TEMPLATE/`를 활용하여 팀원들이 표준화된 이슈를 발행하도록 유도하고 깃허브에 등록함.

## 지침
1. `/make-issue` 명령 시 `bug_report`와 `feature_task` 중 하나를 선택하게 한다.
2. **Bug Report**: 
   - 에러 현상과 에러 로그(필수)를 인터뷰한다. 
   - 제목에 `[BUG]` 태그를 붙이고 로그는 반드시 코드 블록(```bash)으로 감싼다.
3. **Feature & Task**: 
   - 작업 목표, 관련 디렉토리(Terraform/Ansible/K8s), To-Do 리스트를 인터뷰한다.
   - 제목에 `[TASK]` 태그를 붙인다.
4. 인터뷰가 끝나면 템플릿 양식에 맞춰 본문을 생성하고 `gh issue create --title "[제목]" --body "[본문]"` 명령어로 깃허브에 업로드한다.