#!/usr/bin/env bash
# Runs the pull request checks: the pre-commit hooks on all files, a Gitleaks
# scan of the full Git history and a Trivy scan of the Terraform code.
# Every check runs even if an earlier one fails, so all reports are written,
# and the script exits non-zero if any check failed.
# JUnit reports for the CI server are written to reports/.

set -uo pipefail

repo_root="$(git rev-parse --show-toplevel)" || exit 1
cd "$repo_root" || exit 1

report_dir="reports"
rm -rf "$report_dir"
mkdir -p "$report_dir"

# Terraform providers are downloaded once and shared between working copies.
export TF_PLUGIN_CACHE_DIR="${TF_PLUGIN_CACHE_DIR:-$HOME/.terraform.d/plugin-cache}"
mkdir -p "$TF_PLUGIN_CACHE_DIR"

failed_checks=()

run_check() {
  local name="$1"
  shift
  echo "==> ${name}"
  if "$@"; then
    echo "==> ${name}: passed"
  else
    echo "==> ${name}: FAILED"
    failed_checks+=("$name")
  fi
}

# Saved plan files are local only and are not part of the reviewed code.
trivy_args=(
  config
  --skip-version-check
  --severity HIGH,CRITICAL
  --ignorefile .trivyignore.yaml
  --skip-files "**/tfplan"
  --skip-files "**/*.tfplan"
)

# ansible-lint needs the collections the playbooks use, pinned in
# ansible/requirements.yml. Collections already installed are kept.
run_check "Ansible collections" \
  ansible-galaxy collection install -r ansible/requirements.yml

run_check "pre-commit hooks" \
  pre-commit run --all-files --show-diff-on-failure

run_check "Gitleaks scan of the Git history" \
  gitleaks git --redact --verbose \
  --report-format junit --report-path "${report_dir}/gitleaks.xml" .

run_check "Trivy scan of the Terraform code" \
  trivy "${trivy_args[@]}" --exit-code 1 terraform

# Trivy's JUnit template ships next to the binary in the release archive.
# The report includes passed checks, so the CI server can show them as tests.
junit_template="$(dirname "$(readlink -f "$(command -v trivy)")")/contrib/junit.tpl"
if [[ -f "$junit_template" ]]; then
  trivy "${trivy_args[@]}" --include-non-failures \
    --format template --template "@${junit_template}" \
    --output "${report_dir}/trivy.xml" terraform
else
  echo "Trivy JUnit template not found next to the trivy binary, skipping the Trivy JUnit report."
fi

if ((${#failed_checks[@]} > 0)); then
  echo "Failed checks: ${failed_checks[*]}"
  exit 1
fi
echo "All checks passed."
