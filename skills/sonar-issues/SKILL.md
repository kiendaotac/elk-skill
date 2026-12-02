---
name: sonar-issues
description: Đọc issue, rule, security hotspot và quality gate từ SonarQube qua Web API (chỉ đọc) để sửa code, dùng được ở mọi project. Dùng khi user nhắc tới Sonar/SonarQube, gửi link Sonar, issue key, rule key (vd php:S1192), hỏi vì sao quality gate fail, hoặc muốn "fix issue sonar".
---

# SonarQube issues (read-only)

- URL + token đặt trong env (`SONAR_URL`, `SONAR_TOKEN`), auth bằng user token.
- Script: `~/.claude/skills/sonar-issues/sonar-issues.sh` — chỉ gọi GET, không đổi trạng thái/assign/comment được gì.
- Credential ở `~/.claude/skills/sonar-issues/.env` (cạnh script, gitignored, chmod 600), user tự điền. Fallback: `~/.config/sonar-issues/env`. KHÔNG đọc/in file này, KHÔNG hỏi user dán token vào chat.

## Cách dùng

Project key mặc định = `SONAR_PROJECT` trong env, không có thì lấy tên git repo đang đứng.
Key lệch tên repo thì tra `projects <tên>` rồi dùng `--project`.

```bash
S=~/.claude/skills/sonar-issues/sonar-issues.sh
$S version                                        # kiểm tra kết nối + token
$S projects cms                                   # tìm project key
$S gate                                           # quality gate có pass không, điều kiện nào fail
$S summary                                        # đếm theo severity / type / rule / file
$S issues --severity BLOCKER,CRITICAL,MAJOR       # issue mở, nhóm theo file, sort theo dòng
$S issues --type BUG,VULNERABILITY --limit 200
$S issues --file app/Http/Controllers/PaymentController.php
$S issues --new                                   # chỉ issue trong new code (thường là thứ làm gate fail)
$S issues --pr 123                                # issue của 1 PR;  --branch <name> cho branch
$S issues 'https://<sonar>/project/issues?id=<key>&severities=MAJOR&types=BUG'   # dùng nguyên filter của link UI
$S issue  <issue-key>                             # chi tiết + flows + giải thích rule
$S rule   php:S1192                               # cách sửa theo rule
$S hotspots                                       # security hotspot cần review
```

## Quy trình fix

1. `gate` + `summary` để biết phạm vi; ưu tiên BLOCKER/CRITICAL, BUG/VULNERABILITY, và issue `--new` nếu gate fail vì new code.
2. `issues --file <path>` theo từng file, đọc `rule <key>` khi chưa rõ cách sửa.
3. Sửa đúng dòng, không đổi behavior; issue nào là false positive / cố ý thì báo user, không tự thêm `// NOSONAR` khi user chưa đồng ý.
4. Kết quả trên Sonar chỉ cập nhật sau khi CI chạy phân tích lại — script không đánh dấu resolved được.

## Quy tắc

- Đường dẫn file trong output là tương đối từ root project Sonar (thường = root repo).
- API trả tối đa 10.000 issue/truy vấn: lọc theo severity/type/file khi project lớn.
- Code snippet/hotspot có thể chứa secret: chỉ tóm tắt phần liên quan, không ghi ra file trong repo.
