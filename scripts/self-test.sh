#!/usr/bin/env bash
# Runs scripts/run.sh against stub npm and cognium binaries and checks that
# secret inputs never reach the log or the cognium command line, and that the
# inputs map onto the cognium 5 command line.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/bin"

cat > "$work/bin/npm" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" >> "$STUB_NPM_LOG"
exit 0
STUB

cat > "$work/bin/cognium" <<'STUB'
#!/usr/bin/env bash
if [[ "${1:-}" == "version" || "${1:-}" == "doctor" ]]; then
  echo "0.0.0-stub"
  exit 0
fi
printf '%s\n' "$@" >> "$STUB_ARGV_LOG"
printf '%s\n' "${LLM_API_KEY:-}" >> "$STUB_ENV_LOG"
printf 'LLM_BASE_URL=%s\nLLM_ENRICHMENT_MODEL=%s\n' "${LLM_BASE_URL:-}" "${LLM_ENRICHMENT_MODEL:-}" >> "$STUB_ENV_LOG.llm"
# cognium 5 rejects unknown options with a usage error (exit 2).
for arg in "$@"; do
  case "$arg" in
    --llm-enrich | --no-llm | --no-llm-verify | --file-timeout | --max-files | --llm-base-url | --llm-model)
      echo "error: unknown option '$arg'" >&2
      exit 2
      ;;
  esac
done
out=""
while [[ $# -gt 0 ]]; do
  if [[ "$1" == "-o" ]]; then
    out="$2"
    shift
  fi
  shift
done
echo '{"version":"2.1.0","runs":[{"results":[{}]}]}' > "$out"
# One finding: cognium 5 exits 1, which the action treats as a result.
exit 1
STUB

chmod +x "$work/bin/npm" "$work/bin/cognium"

failures=0

fail() {
  echo "FAIL: $*" >&2
  failures=$((failures + 1))
}

# run_case <name> <secret...> -- <env assignments...>
run_case() {
  local name="$1"
  shift
  local -a secrets=()
  while [[ "$1" != "--" ]]; do
    secrets+=("$1")
    shift
  done
  shift

  local before="$failures"
  local case_dir="$work/$name"
  mkdir -p "$case_dir"
  : > "$case_dir/argv"
  : > "$case_dir/env"
  : > "$case_dir/env.llm"
  : > "$case_dir/npm"
  : > "$case_dir/github_output"

  if ! env -i PATH="$work/bin:$PATH" HOME="$HOME" \
    RUNNER_TEMP="$case_dir" \
    GITHUB_OUTPUT="$case_dir/github_output" \
    STUB_ARGV_LOG="$case_dir/argv" \
    STUB_ENV_LOG="$case_dir/env" \
    STUB_NPM_LOG="$case_dir/npm" \
    "$@" \
    bash "$script_dir/run.sh" > "$case_dir/log" 2>&1; then
    fail "$name: run.sh exited non-zero"
    cat "$case_dir/log" >&2
    return
  fi

  # ::add-mask:: lines are consumed by the runner and never shown in the log.
  grep -v '^::add-mask::' "$case_dir/log" > "$case_dir/visible" || true

  local secret
  for secret in "${secrets[@]}"; do
    if grep -qF -- "$secret" "$case_dir/visible"; then
      fail "$name: secret appears in the log"
    fi
    if ! grep -qxF -- "::add-mask::$secret" "$case_dir/log"; then
      fail "$name: secret was not registered with ::add-mask::"
    fi
  done

  if [[ "$failures" -eq "$before" ]]; then
    echo "ok: $name"
  fi
}

input_key="test-input-key-0b7f3c"
run_case input-key "$input_key" -- \
  INPUT_MODE=llm \
  INPUT_JSON_OUTPUT=true \
  INPUT_LLM_API_KEY="$input_key" \
  INPUT_LLM_MODEL=test-model

if grep -qF -- "$input_key" "$work/input-key/argv"; then
  fail "input-key: key was passed on the cognium command line"
fi
if ! grep -qxF -- "LLM_ENRICHMENT_MODEL=test-model" "$work/input-key/env.llm"; then
  fail "input-key: llm-model was not passed to cognium as LLM_ENRICHMENT_MODEL"
fi
if [[ "$(sort -u "$work/input-key/env")" != "$input_key" ]]; then
  fail "input-key: LLM_API_KEY was not passed to cognium"
fi
if ! grep -qxF -- "--llm-verify" "$work/input-key/argv"; then
  fail "input-key: mode llm did not pass --llm --llm-verify"
fi

extra_key="test-extra-key-91d2aa"
extra_eq_key="test-extra-eq-key-5c4e10"
run_case extra-args "$extra_key" "$extra_eq_key" -- \
  INPUT_MODE=llm \
  INPUT_EXTRA_ARGS="--llm-api-key $extra_key --llm-api-key=$extra_eq_key"

url_pass="test-url-pass-77a1e9"
run_case base-url "user:$url_pass" -- \
  INPUT_MODE=llm \
  INPUT_LLM_BASE_URL="https://user:$url_pass@llm.example.com/v1"

if grep -qF -- "$url_pass" "$work/base-url/visible"; then
  fail "base-url: URL password appears in the log"
fi
if grep -qF -- "llm.example.com" "$work/base-url/argv"; then
  fail "base-url: the endpoint was passed on the cognium command line"
fi
if ! grep -qxF -- "LLM_BASE_URL=https://user:$url_pass@llm.example.com/v1" "$work/base-url/env.llm"; then
  fail "base-url: llm-base-url was not passed to cognium as LLM_BASE_URL"
fi

enrich_key="test-enrich-key-e4a8d1"
run_case enrich "$enrich_key" -- \
  INPUT_MODE=enrich \
  INPUT_LLM_API_KEY="$enrich_key" \
  INPUT_LLM_BASE_URL="https://llm.example.com/v1" \
  INPUT_LLM_MODEL=enrich-model

if ! grep -qxF -- "--llm" "$work/enrich/argv" ||
  grep -qxF -- "--llm-verify" "$work/enrich/argv"; then
  fail "enrich: expected --llm without --llm-verify on the cognium command line"
fi
if ! grep -qxF -- "LLM_BASE_URL=https://llm.example.com/v1" "$work/enrich/env.llm" ||
  ! grep -qxF -- "LLM_ENRICHMENT_MODEL=enrich-model" "$work/enrich/env.llm"; then
  fail "enrich: endpoint and model were not passed as LLM_BASE_URL and LLM_ENRICHMENT_MODEL"
fi
if ! grep -qxF -- "circle-ir-ai" "$work/enrich/npm"; then
  fail "enrich: circle-ir-ai was not installed for a model-backed scan"
fi

run_case static -- \
  INPUT_MODE=static \
  INPUT_FILE_TIMEOUT=5 \
  INPUT_CATEGORIES="security, reliability"

if grep -qxF -- "--llm" "$work/static/argv"; then
  fail "static: --llm on the command line"
fi
if ! grep -qxF -- "5000" "$work/static/argv"; then
  fail "static: file-timeout not passed as --file-timeout-ms 5000"
fi
if ! grep -qxF -- "security,reliability" "$work/static/argv"; then
  fail "static: categories not passed as one --category list"
fi
if grep -qF -- "circle-ir-ai" "$work/static/npm"; then
  fail "static: circle-ir-ai was installed for a static scan"
fi
if ! grep -qxF -- "cognium@5.0.0" "$work/static/npm"; then
  fail "static: cognium@5.0.0 was not installed by default"
fi
if ! grep -qxF -- "findings-total=1" "$work/static/github_output"; then
  fail "static: findings-total=1 not written after a scan that exited 1"
fi

# A cognium-ai version passed as package-version is refused with exit 2.
old_rc=0
env -i PATH="$work/bin:$PATH" HOME="$HOME" RUNNER_TEMP="$work" GITHUB_OUTPUT=/dev/null \
  STUB_ARGV_LOG=/dev/null STUB_ENV_LOG=/dev/null STUB_NPM_LOG=/dev/null \
  INPUT_PACKAGE_VERSION=4.28.0 \
  bash "$script_dir/run.sh" > "$work/old-version.log" 2>&1 || old_rc=$?
if [[ "$old_rc" -ne 2 ]]; then
  fail "old-version: package-version 4.28.0 exited $old_rc, expected 2"
else
  echo "ok: old-version"
fi

if [[ "$failures" -gt 0 ]]; then
  echo "$failures check(s) failed" >&2
  exit 1
fi

echo "All self-tests passed."
