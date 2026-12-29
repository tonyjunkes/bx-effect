#!/usr/bin/env bash
# Exercise the workflow's Bash with real Git history and mocked network commands.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
workflows="${1:-$root/.github/workflows}"
workflow="$workflows/release.yml"
verify="$workflows/verify.yml"
pr="$workflows/pr.yml"
windows="$workflows/windows.yml"
test_parent="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
test_root="$(mktemp -d "$test_parent/bx-effect-release.XXXXXXXX")"
cleanup() {
  case "$test_root" in "$test_parent"/bx-effect-release.*) rm -rf -- "$test_root" ;; esac
}
trap cleanup EXIT

# These extract this repository's two-space workflow layout, not arbitrary YAML.
# Missing steps or run blocks fail instead of silently testing empty scripts.
step() {
  awk -v name="$1" '
    /^      - name:/ { if (found) exit; found = ($0 == "      - name: " name) }
    found { print }
  ' "${2:-$workflow}"
}
script() {
  step "$1" | awk '
    /^        run: \|$/ { found = 1; next }
    found && /^          / { print substr($0, 11); count++; next }
    found && NF { exit }
    END { if (!count) exit 1 }
  '
}
script 'Read and validate release version' > "$test_root/decision.sh"
script 'Tag release commit' > "$test_root/tag.sh"
script 'Publish to ForgeBox' > "$test_root/publish.sh"

mkdir "$test_root/bin"
cat > "$test_root/bin/gh" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
[[ "$*" == 'release list --limit 1000 --json tagName,isDraft' ]]
[[ "$GH_FAIL" == 0 ]]
printf '%s\n' "$TEST_RELEASES"
MOCK
cat > "$test_root/bin/box" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$*" == 'forgebox show slug=bx-effect --json' ]]; then
  [[ "$FORGEBOX_FAIL" == 0 ]]
  printf '%s\n' "$TEST_FORGEBOX_ENTRY"
else
  [[ "$*" == 'forgebox publish' ]]
  printf '%s\n' "$*" >> "$TEST_PUBLISH_LOG"
fi
MOCK
chmod +x "$test_root/bin/gh" "$test_root/bin/box"
export PATH="$test_root/bin:$PATH"

fixture() {
  mkdir "$test_root/repo-$count"
  cd "$test_root/repo-$count"
  git init --quiet --initial-branch=main
  git config user.name 'Release test'
  git config user.email 'release-test@example.invalid'
  printf '%s\n' '{"version":"1.2.0","slug":"bx-effect"}' > box.json
  printf '%s\n' 'this.version = "1.2.0";' > ModuleConfig.bx
  printf '%s\n' '# Changelog' '' '## 1.2.0 - 11-28-2026' '' '- Release fixture.' '' '## 1.1.0 - 11-01-2026' > CHANGELOG.md
  git add .
  git -c commit.gpgsign=false commit --quiet -m 'Release fixture'
  export GITHUB_SHA="$(git rev-parse HEAD)" GITHUB_REF=refs/heads/main
  git update-ref refs/remotes/origin/main "$GITHUB_SHA"
  export GITHUB_OUTPUT="$PWD/outputs" TAG=1.2.0 VERSION=1.2.0 RUNNER_TEMP="$PWD"
  export TEST_RELEASES='[]' GH_FAIL=0 FORGEBOX_FAIL=0
  export TEST_FORGEBOX_ENTRY='{"versions":[]}' TEST_PUBLISH_LOG="$PWD/publish.log"
  : > "$GITHUB_OUTPUT"
  : > "$TEST_PUBLISH_LOG"
}
decision() { bash -e -o pipefail "$test_root/decision.sh"; }
publish() { bash -e -o pipefail "$test_root/publish.sh"; }
tag_commit() { bash -e -o pipefail "$test_root/tag.sh"; }
tag_fixture() { git -c tag.gpgsign=false tag --annotate 1.2.0 --message 'Release 1.2.0'; }
expect_output() { grep -Fxq "$1" "$GITHUB_OUTPUT"; }
expect_failure() { if "$@"; then echo 'Expected failure, but command succeeded.' >&2; return 1; fi; }

# Prints the body of a workflow's top-level `on:` block.
triggers() { awk '/^on:$/ { found=1; next } found && /^[^ ]/ { exit } found { print }' "$1"; }

main_trigger() {
  triggers "$workflow" |
    grep -A2 '^  push:$' | grep -Fxq '      - main'
  grep -Fxq '    needs: [tests, windows]' "$workflow"
  grep -Fxq '  cancel-in-progress: false' "$workflow"
  step 'Read and validate release version' | grep -Fxq '        id: release'
}
# Both entry points delegate verification to the one reusable workflow.
job() { awk -v name="  $1:" '$0 == name { found=1; next } found && /^  [^ ]/ { exit } found { print }' "$2"; }
shared_verification() {
  triggers "$verify" | grep -Fxq '  workflow_call:'
  job tests "$workflow" | grep -Fxq '    uses: ./.github/workflows/verify.yml'
  job tests "$workflow" | grep -Fxq "    if: github.ref == 'refs/heads/main'"
  job tests "$pr" | grep -Fxq '    uses: ./.github/workflows/verify.yml'
  # Callers keep no copied verification steps or matrix of their own.
  expect_failure grep -q '^    steps:$' "$pr"
  expect_failure grep -q '^    steps:$' <(job tests "$workflow")
  expect_failure grep -q 'boxlang-version' "$pr" "$workflow"
  # Both entry points also run the reusable Windows consumer lane; release gates publishing on it.
  triggers "$windows" | grep -Fxq '  workflow_call:'
  job windows "$workflow" | grep -Fxq '    uses: ./.github/workflows/windows.yml'
  job windows "$workflow" | grep -Fxq "    if: github.ref == 'refs/heads/main'"
  job windows "$pr" | grep -Fxq '    uses: ./.github/workflows/windows.yml'
}
# Every leg rebuilds framework dependencies after install and before any check that loads them.
framework_preparation() {
  local file line install prepare first
  for file in "$verify" "$windows"; do
    line="$(grep -n 'tests/PrepareFrameworks.bx' "$file")"
    [[ "$(wc -l <<< "$line")" == 1 ]]
    grep -Fq -- '--bx-home .boxlang/compiler --bx-config tests/boxlang.compiler.json tests/PrepareFrameworks.bx' "$file"
    prepare="${line%%:*}"
    install="$(grep -n 'name: Install development dependencies' "$file" | cut -d: -f1)"
    first="$(grep -n 'tests/RunFrameworks.bx\|BoxLangRunner.bx' "$file" | head -1 | cut -d: -f1)"
    [[ "$install" -lt "$prepare" && "$prepare" -lt "$first" ]]
  done
  [[ -z "$(step 'Prepare native framework dependencies' "$verify" | grep '^        if:')" ]]
  expect_failure grep -q 'PrepareFrameworks' "$pr" "$workflow"
}
verification_matrix() {
  local version
  triggers "$pr" | grep -Fxq '      - bx-effect-3.0'
  grep -Fxq "          version: '1.20.1'" "$windows"
  jq -e '.boxlang.minimumVersion == "1.20.1" and .devDependencies.testbox == "7.3.1" and ((.dependencies // {}) | length) == 0' "$root/box.json"
  for version in "          - '1.20.1'" '          - latest' '          - snapshot'; do
    grep -Fxq "$version" "$verify"
  done
  grep -Fxq '      fail-fast: false' "$verify"
}
# Latest-only checks, including packaging, so PRs surface packaging regressions before merge.
latest_leg_checks() {
  local name file
  for name in 'Verify release automation' 'Verify ColdBox HTTP integration' 'Inspect package metadata' 'Verify installed consumer' 'Verify coverage parity' 'Upload coverage reports'; do
    step "$name" "$verify" | grep -Fxq "        if: matrix.boxlang-version == 'latest'"
  done
  step 'Verify release automation' "$verify" | grep -Fq 'bash tests/ci/release-workflow-test.sh'
  step 'Inspect package metadata' "$verify" | grep -Fxq '        run: box package show'
  step 'Verify coverage parity' "$verify" | grep -Fq 'tests/Coverage.bx --baseline="$RUNNER_TEMP/tests/report.json"'
  step 'Verify coverage parity' "$verify" | grep -Fq 'summary.md >> "$GITHUB_STEP_SUMMARY"'
  step 'Upload coverage reports' "$verify" | grep -Fq 'uses: actions/upload-artifact@'
  step 'Upload coverage reports' "$verify" | grep -Fq 'if-no-files-found: error'
  jq -e '.scripts.coverage | contains("tests/Coverage.bx")' "$root/box.json"
  for file in "$verify" "$windows"; do
    grep -Fq 'tests/consumer/check.ps1' "$file"
    [[ "$(grep -n 'tests/consumer/check.ps1' "$file" | cut -d: -f1)" -lt "$(grep -n 'name: Install development dependencies' "$file" | cut -d: -f1)" ]]
  done
  [[ "$(grep -c 'box package show' "$verify")" == 1 ]]
  expect_failure grep -q 'box package show' "$pr" "$workflow"
}
# Every leg gates on TestBox JSON totals because the runner can exit zero on failures.
testbox_gates() {
  local name
  for name in 'Run TestBox' 'Verify module setting override'; do
    [[ -z "$(step "$name" "$verify" | grep '^        if:')" ]]
    step "$name" "$verify" | grep -Fq "jq -e '.totalFail == 0 and .totalError == 0 and .totalPass > 0'"
  done
  step 'Run TestBox' "$verify" | grep -Fq -- '--directory=tests.specs '
  step 'Run TestBox' "$verify" | grep -Fq 'tests.specs.frameworks.coldbox.ColdBoxSpec'
  step 'Verify module setting override' "$verify" | grep -Fq '.totalSkipped == 0'
  step 'Verify module setting override' "$verify" | grep -Fq 'tests/boxlang.executor-override.json'
}
pinned_actions() {
  local line count=0
  # Reusable workflows in this repository (`uses: ./...`) are the only unpinned references.
  while IFS= read -r line; do
    [[ "$line" == *'uses: ./'* ]] && continue
    if [[ ! "$line" =~ uses:\ [^@[:space:]]+@[0-9a-f]{40}\ \#\ [0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      echo "Action must pin a full 40-character commit SHA with a version comment: $line" >&2
      return 1
    fi
    ((count+=1))
  done < <(grep -h '^[[:space:]-]*uses:' "$workflows"/*.yml)
  [[ "$count" -ge 6 ]]
}
publication_guards() {
  local name
  for name in 'Require release credentials' 'Set up CommandBox' 'Tag release commit' 'Publish to ForgeBox' 'Create GitHub release'; do
    step "$name" | grep -Fxq "        if: steps.release.outputs.publish == 'true'"
  done
  awk '/^  publish:$/ { found=1 } found { print }' "$workflow" | grep -Fxq '      contents: write'
  # Tag pushes need checkout credentials; the verification job keeps them disabled.
  if awk '/^  publish:$/ { found=1 } found { print }' "$workflow" | grep -q 'persist-credentials: false'; then
    echo 'Publish checkout must retain credentials for its tag push.' >&2
    return 1
  fi
  [[ "$(grep -n 'name: Tag release commit' "$workflow" | cut -d: -f1)" -lt "$(grep -n 'name: Publish to ForgeBox' "$workflow" | cut -d: -f1)" ]]
  [[ "$(grep -n 'name: Publish to ForgeBox' "$workflow" | cut -d: -f1)" -lt "$(grep -n 'name: Create GitHub release' "$workflow" | cut -d: -f1)" ]]
}
new_version() { decision; expect_output publish=true; expect_output tag=1.2.0; }
unchanged_version() {
  tag_fixture
  git -c commit.gpgsign=false commit --allow-empty --quiet -m 'Workflow fix'
  export GITHUB_SHA="$(git rev-parse HEAD)"
  git update-ref refs/remotes/origin/main "$GITHUB_SHA"
  decision; expect_output publish=false
}
completed_release() { tag_fixture; export TEST_RELEASES='[{"tagName":"1.2.0","isDraft":false}]'; decision; expect_output publish=false; }
incomplete_release() { tag_fixture; decision; expect_output publish=true; }
draft_release() { tag_fixture; export TEST_RELEASES='[{"tagName":"1.2.0","isDraft":true}]'; decision; expect_output publish=true; }
tag_push_and_retry() {
  git init --quiet --bare "$test_root/remote.git"
  git remote add origin "$test_root/remote.git"
  git push --quiet origin main
  tag_commit; tag_commit
  [[ "$(git --git-dir "$test_root/remote.git" rev-parse '1.2.0^{commit}')" == "$GITHUB_SHA" ]]
  [[ "$(git cat-file -t 1.2.0)" == tag ]]
}
immutable_tag() {
  tag_fixture
  local original="$GITHUB_SHA"
  git -c commit.gpgsign=false commit --allow-empty --quiet -m 'Later commit'
  export GITHUB_SHA="$(git rev-parse HEAD)"
  expect_failure tag_commit
  [[ "$(git rev-parse '1.2.0^{commit}')" == "$original" ]]
}
unrelated_tag() {
  git -c commit.gpgsign=false commit --allow-empty --quiet -m 'Other commit'
  tag_fixture
  git checkout --quiet "$GITHUB_SHA"
  expect_failure decision
}
missing_changelog() {
  # A prerelease heading must not satisfy the final version.
  printf '%s\n' '# Changelog' '' '## 1.2.0-rc.1 - 11-01-2026' '' '- See 1.2.0.' '' '## 1.1.0 - 11-01-2026' > CHANGELOG.md
  expect_failure decision
  [[ ! -s "$GITHUB_OUTPUT" ]]
}
metadata_mismatch() { printf '%s\n' 'this.version = "1.3.0";' > ModuleConfig.bx; expect_failure decision; }
non_main() { export GITHUB_REF=refs/heads/feature; expect_failure decision; }
github_failure() { tag_fixture; export GH_FAIL=1; expect_failure decision; ! grep -q '^publish=' "$GITHUB_OUTPUT"; }
new_package() { publish; [[ "$(cat "$TEST_PUBLISH_LOG")" == 'forgebox publish' ]]; }
published_package_retry() { export TEST_FORGEBOX_ENTRY='{"versions":[{"version":"1.2.0"}]}'; publish; [[ ! -s "$TEST_PUBLISH_LOG" ]]; }
forgebox_failure() { export FORGEBOX_FAIL=1; expect_failure publish; [[ ! -s "$TEST_PUBLISH_LOG" ]]; }
malformed_forgebox() { export TEST_FORGEBOX_ENTRY='{"error":"unavailable"}'; expect_failure publish; [[ ! -s "$TEST_PUBLISH_LOG" ]]; }

count=0
failures=0
for test in main_trigger shared_verification framework_preparation verification_matrix latest_leg_checks testbox_gates pinned_actions publication_guards new_version unchanged_version completed_release incomplete_release draft_release tag_push_and_retry immutable_tag unrelated_tag missing_changelog metadata_mismatch non_main github_failure new_package published_package_retry forgebox_failure malformed_forgebox; do
  ((count+=1))
  # Run outside an `if` so errexit remains active inside every test assertion.
  set +e
  (set -e; fixture; "$test") > "$test_root/result.log" 2>&1
  status=$?
  set -e
  if [[ "$status" == 0 ]]; then
    echo "PASS $test"
  else
    echo "FAIL $test"
    cat "$test_root/result.log"
    ((failures+=1))
  fi
done
echo "$count release checks, $failures failures"
[[ "$failures" == 0 ]]
