#!/usr/bin/env bash
# =====================================================================
#  Ledger CI - تكملة المشروع (من بعد ما الـ push الأول ينجح والـ Ruleset يتعمل)
#  التشغيل:   bash continue_ledger.sh
# =====================================================================
set -e

pause() {
  echo
  echo ">>> $1"
  if [[ -z "$AUTO" ]]; then
    read -r -p "    (اضغط Enter لما تخلص) " _
  fi
  echo
}

STUDENT_ID="${STUDENT_ID:-}"
if [[ -z "$STUDENT_ID" ]]; then read -r -p "رقمك الجامعي (STUDENT_ID): " STUDENT_ID; fi
if [[ ! "$STUDENT_ID" =~ ^[0-9]+$ ]]; then
  echo "ERROR: الرقم الجامعي لازم يكون أرقام بس" >&2
  exit 1
fi

LAST_DIGIT="${STUDENT_ID: -1}"
LIMIT=$((500 + LAST_DIGIT * 50))
REPO="ledger-ci-$STUDENT_ID"
echo "high_value_limit : $LIMIT"

cd ~/"$REPO"
GH_USER="$(git remote get-url origin | sed -E 's#https://([^@/]+@)?github.com/([^/]+)/.*#\2#')"

# ---------- الخطوة 5: Branch 1 + الداتا ----------
git checkout -b feature/build-pipeline
mkdir -p batches scripts tests/sample_batches

cat << 'EOF' > batches/batch1.csv
TX1001,electronics,APPROVED,450
TX1002,travel,FLAGGED,1200
TX1003,food,APPROVED,85
TX1004,electronics,DECLINED,920
TX1005,software,APPROVED,680
EOF

cat << 'EOF' > batches/batch2.csv
TX2001,travel,APPROVED,840
TX2002,food,APPROVED,120
TX2003,software,FLAGGED,540
TX2004,electronics,APPROVED,1050
TX2005,food,DECLINED,60
EOF

cat << 'EOF' > tests/sample_batches/sample.csv
TX9001,electronics,APPROVED,420
TX9002,travel,FLAGGED,620
TX9003,food,APPROVED,780
TX9004,electronics,DECLINED,880
TX9005,travel,APPROVED,1100
EOF

HV_COUNT=$(awk -F, -v lim="$LIMIT" '$4 > lim {c++} END {print c+0}' tests/sample_batches/sample.csv)
echo "High-value count in sample.csv = $HV_COUNT"

cat << EOF > tests/expected_output.txt
# Payment Ledger Audit Report
- Maintainer ID: $STUDENT_ID
- Total Transactions: 5
- Approved Volume: \$2300
- Flagged or Declined: 2
- High-Value Transactions (>$LIMIT): $HV_COUNT

## Breakdown by Category
- electronics: 2 transactions (\$420 approved, 1 issues) [REVIEW]
- food: 1 transactions (\$780 approved, 0 issues) [CLEAR]
- travel: 2 transactions (\$1100 approved, 1 issues) [REVIEW]
EOF

# ---------- الخطوة 6: generate_ledger.sh ----------
cat << 'EOF' > scripts/generate_ledger.sh
#!/usr/bin/env bash

target_dir="${1:-batches}"
maintainer_id="__STUDENT_ID__"
high_value_limit=__LIMIT__

if [[ ! -d "$target_dir" ]]; then
  echo "ERROR: directory '$target_dir' does not exist" >&2
  exit 1
fi

csv_files=("$target_dir"/*.csv)
if [[ ! -e "${csv_files[0]}" ]]; then
  echo "ERROR: no .csv files found in '$target_dir'" >&2
  exit 1
fi

declare -A cat_tx
declare -A cat_approved
declare -A cat_issues

total_tx=0
approved_volume=0
total_issues=0
high_value_tx=0

for filepath in "${csv_files[@]}"; do
  while IFS=, read -r tx_id category status amount; do
    [[ -z "$tx_id" ]] && continue

    total_tx=$((total_tx + 1))
    cat_tx["$category"]=$(( ${cat_tx["$category"]:-0} + 1 ))

    if [[ "$status" == "APPROVED" ]]; then
      approved_volume=$((approved_volume + amount))
      cat_approved["$category"]=$(( ${cat_approved["$category"]:-0} + amount ))
    fi

    if [[ "$status" == "FLAGGED" || "$status" == "DECLINED" ]]; then
      total_issues=$((total_issues + 1))
      cat_issues["$category"]=$(( ${cat_issues["$category"]:-0} + 1 ))
    fi

    if (( amount > high_value_limit )); then
      high_value_tx=$((high_value_tx + 1))
    fi
  done < "$filepath"
done

echo "# Payment Ledger Audit Report"
echo "- Maintainer ID: $maintainer_id"
echo "- Total Transactions: $total_tx"
echo "- Approved Volume: \$$approved_volume"
echo "- Flagged or Declined: $total_issues"
echo "- High-Value Transactions (>$high_value_limit): $high_value_tx"
echo ""
echo "## Breakdown by Category"
for category in "${!cat_tx[@]}"; do
  issues="${cat_issues[$category]:-0}"
  approved="${cat_approved[$category]:-0}"
  if (( issues > 0 )); then
    flag="[REVIEW]"
  else
    flag="[CLEAR]"
  fi
  echo "- $category: ${cat_tx[$category]} transactions (\$$approved approved, $issues issues) $flag"
done | sort
EOF

sed -i "s/__STUDENT_ID__/$STUDENT_ID/; s/__LIMIT__/$LIMIT/" scripts/generate_ledger.sh
chmod +x scripts/generate_ledger.sh

echo "--- اختبار generate_ledger.sh ---"
diff -u <(./scripts/generate_ledger.sh tests/sample_batches) tests/expected_output.txt && echo "DIFF PASSED!"
./scripts/generate_ledger.sh batches

# ---------- الخطوة 7: check_ledger.sh ----------
cat << 'EOF' > scripts/check_ledger.sh
#!/usr/bin/env bash

failures=0

pass() { echo "[PASS] $1"; }
fail() { echo "[FAIL] $1" >&2; failures=$((failures + 1)); }

check_structure() {
  echo "=== Phase 1: Structure ==="
  local d
  for d in batches scripts tests/sample_batches; do
    if [[ -d "$d" ]]; then pass "Directory $d exists"; else fail "Directory $d is missing"; fi
  done
  if [[ -f tests/expected_output.txt ]]; then
    pass "File tests/expected_output.txt exists"
  else
    fail "File tests/expected_output.txt is missing"
  fi
}

check_scripts() {
  echo "=== Phase 2: Script Hygiene & Syntax ==="
  local script first_line
  for script in scripts/*.sh; do
    first_line="$(head -n 1 "$script")"
    if [[ "$first_line" == "#!/usr/bin/env bash" || "$first_line" == "#!/bin/bash" ]]; then
      pass "$script has a valid shebang"
    else
      fail "$script has a bad shebang: $first_line"
    fi
    if [[ -x "$script" ]]; then pass "$script is executable"; else fail "$script is not executable"; fi
    if bash -n "$script"; then pass "$script syntax OK"; else fail "$script has syntax errors"; fi
  done
}

check_secrets() {
  echo "=== Phase 3: Secret Scan ==="
  local matches
  matches="$(grep -rnE --exclude="check_ledger.sh" 'CARD_NUMBER=|CVV=|SECRET_KEY=' batches/ scripts/)"
  if [[ -n "$matches" ]]; then
    fail "Possible secret found:"
    echo "$matches" >&2
  else
    pass "No secrets found"
  fi
}

check_batches() {
  echo "=== Phase 4: CSV Schema Validation ==="
  local file tx_id category status amount extra line_no
  for file in batches/*.csv; do
    if [[ ! -s "$file" ]]; then
      fail "$file is empty or missing"
      continue
    fi
    line_no=0
    while IFS=, read -r tx_id category status amount extra; do
      line_no=$((line_no + 1))
      if [[ -z "$tx_id" || -z "$category" || -z "$status" || -z "$amount" || -n "$extra" ]]; then
        fail "$file:$line_no must have exactly 4 columns"
        continue
      fi
      if [[ ! "$status" =~ ^(APPROVED|DECLINED|FLAGGED)$ ]]; then
        fail "$file:$line_no invalid status '$status'"
      fi
      if [[ ! "$amount" =~ ^[0-9]+$ ]]; then
        fail "$file:$line_no invalid amount '$amount'"
      fi
    done < "$file"
    pass "Finished checking $file"
  done
}

check_functional_test() {
  echo "=== Phase 5: Functional Test ==="
  if diff -u <(./scripts/generate_ledger.sh tests/sample_batches) tests/expected_output.txt; then
    pass "Report matches expected output"
  else
    fail "Report differs from tests/expected_output.txt"
  fi
}

check_structure
check_scripts
check_secrets
check_batches
check_functional_test

if (( failures == 0 )); then
  echo "RESULT: ALL CHECKS PASSED!"
  exit 0
else
  echo "RESULT: $failures CHECK(S) FAILED!" >&2
  exit 1
fi
EOF
chmod +x scripts/check_ledger.sh

echo "--- اختبار check_ledger.sh ---"
./scripts/check_ledger.sh
echo "Exit code:$?"

# ---------- الخطوة 8: ci.yml الحقيقي ----------
cat << 'EOF' > .github/workflows/ci.yml
name: Payment Ledger CI

on:
  push:
    branches:
      - main
  pull_request:
    branches:
      - main

jobs:
  ledger-ci-gate:
    runs-on: ubuntu-latest
    steps:
      - name: Checkout repository
        uses: actions/checkout@v7

      - name: Stage 1 - Run CI Quality Gate
        run: |
          chmod +x scripts/*.sh
          ./scripts/check_ledger.sh

      - name: Stage 2 - Generate Payment Ledger Audit Report
        run: |
          ./scripts/generate_ledger.sh batches > REPORT.md
          cat REPORT.md
          cat REPORT.md >> "$GITHUB_STEP_SUMMARY"

      - name: Stage 3 - Upload Report Artifact
        uses: actions/upload-artifact@v7
        with:
          name: payment-ledger-report
          path: REPORT.md
EOF

# ---------- الخطوة 9: Commit + Push + PR #1 ----------
git add .
git commit -m "Implement ledger report generator, CI quality gate, and workflow"
git push -u origin feature/build-pipeline

echo "====== Pull Request #1 ======"
echo "1) على GitHub اضغط Compare & pull request (feature/build-pipeline -> main) ثم Create pull request"
echo "2) استنى ledger-ci-gate يبقى أخضر ✅"
echo "3) Details > Summary: شوف التقرير + الـ Artifact اسمه payment-ledger-report"
echo "4) اضغط Merge pull request > Confirm merge"
pause "خلصت الـ merge بتاع PR #1؟"

# ---------- الخطوة 10: PR #2 (أحمر) ----------
git checkout main
git pull origin main
git checkout -b feature/test-ci-gate

echo 'CARD_NUMBER=4111-2222-3333-4444' >> scripts/generate_ledger.sh
echo 'TX9999,travel,INVALID_STATUS,NOT_A_NUM' >> batches/batch2.csv

git add batches/batch2.csv scripts/generate_ledger.sh
git commit -m "Test CI gate with intentional secret leak and bad CSV row"
git push -u origin feature/test-ci-gate

echo "====== Pull Request #2 (المفروض يفشل) ======"
echo "1) افتح PR من feature/test-ci-gate إلى main"
echo "2) استنى ~15 ثانية: هتشوف ledger-ci-gate أحمر ❌ وزرار Merge مقفول"
echo "3) اضغط Details وشوف رسايل [FAIL]  (خد Screenshot للتسليم)"
pause "شفت الأحمر ❌ وخدت Screenshot؟"

# ---------- الإصلاح (أخضر) ----------
git checkout main -- batches/batch2.csv scripts/generate_ledger.sh
echo "TX2006,software,APPROVED,990" >> batches/batch2.csv

git add batches/batch2.csv scripts/generate_ledger.sh
git commit -m "Fix secret leak, remove bad row, and add valid TX2006"
git push

echo "====== رجّع لـ PR #2 ======"
echo "1) ledger-ci-gate هيتشغل لوحده ويبقى أخضر ✅"
echo "2) اضغط Merge pull request > Confirm merge"
pause "خلصت الـ merge بتاع PR #2؟"

echo "=========================================="
echo "خلاص! سلّم الرابط ده:"
echo "https://github.com/$GH_USER/$REPO"
echo "=========================================="
