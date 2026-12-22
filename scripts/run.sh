#!/usr/bin/env bash
set -euo pipefail

target="${INPUT_PATH:-.}"
package_version="${INPUT_PACKAGE_VERSION:-5.0.0}"
module_version="${INPUT_MODULE_VERSION:-}"
mode="${INPUT_MODE:-static}"
language="${INPUT_LANGUAGE:-auto}"
file_timeout="${INPUT_FILE_TIMEOUT:-30}"

out_dir="${RUNNER_TEMP:-/tmp}/cognium"
json_file="$out_dir/results.json"
sarif_file="$out_dir/results.sarif"
version_file="$out_dir/version.txt"

mkdir -p "$out_dir"

# Register a value with the runner so it is masked as *** in the job log.
mask_value() {
  local line
  while IFS= read -r line; do
    if [[ -n "$line" ]]; then
      echo "::add-mask::$line"
    fi
  done <<< "$1"
}

# Build a printable copy of a command line in $redacted_cmd, replacing values
# of key/token/secret/password flags and URL credentials with ***.
redact_args() {
  local arg redact_next=false
  local -a out=()
  for arg in "$@"; do
    if [[ "$redact_next" == true ]]; then
      mask_value "$arg"
      out+=("***")
      redact_next=false
      continue
    fi
    case "$arg" in
      --*key=*|--*token=*|--*secret=*|--*password=*)
        mask_value "${arg#*=}"
        out+=("${arg%%=*}=***")
        ;;
      --*key|--*token|--*secret|--*password)
        out+=("$arg")
        redact_next=true
        ;;
      *://*@*)
        mask_value "$(printf '%s' "$arg" | sed -E 's#^.*://([^/@]*)@.*$#\1#')"
        out+=("$(printf '%s' "$arg" | sed -E 's#://[^/@]*@#://***@#')")
        ;;
      *)
        out+=("$arg")
        ;;
    esac
  done
  redacted_cmd="${out[*]}"
}

# Pass the API key to cognium through the environment, never on argv.
if [[ -n "${INPUT_LLM_API_KEY:-}" ]]; then
  mask_value "$INPUT_LLM_API_KEY"
  export LLM_API_KEY="$INPUT_LLM_API_KEY"
fi

# package-version names a cognium version. cognium below 5 is a different,
# deprecated scanner, and a cognium-ai version (4.x) is not a cognium version.
if [[ "$package_version" =~ ^[0-4]\. ]]; then
  echo "package-version $package_version is not a cognium 5 version." >&2
  echo "This action now installs cognium 5, which replaced cognium-ai. Use 5.0.0 or later, or pin cogniumhq/cognium-ai-action@v1 to keep cognium-ai." >&2
  exit 2
fi

case "$mode" in
  static | llm | enrich | verify) ;;
  *)
    echo "Unsupported mode: $mode" >&2
    echo "Use one of: static, llm, enrich, verify" >&2
    exit 2
    ;;
esac

if [[ ! "$file_timeout" =~ ^[0-9]+$ ]]; then
  echo "file-timeout must be a whole number of seconds, got: $file_timeout" >&2
  exit 2
fi

packages=("cognium@$package_version")
if [[ "$mode" != "static" ]]; then
  # Model-backed scans come from the optional circle-ir-ai module
  # (PolyForm Noncommercial 1.0.0). Static scans install only cognium (MIT).
  packages+=("circle-ir-ai${module_version:+@$module_version}")
fi

echo "Installing ${packages[*]}"
npm install -g "${packages[@]}"

cognium version > "$version_file" 2>/dev/null || true
if [[ "$mode" != "static" ]]; then
  # Shows whether the circle-ir-ai module loaded. A module built on another
  # circle-ir minor is refused there, with one line naming the install.
  cognium doctor || true
fi

scan_args=(scan "$target" --quiet --file-timeout-ms "$((file_timeout * 1000))")

case "$mode" in
  llm | verify)
    scan_args+=(--llm --llm-verify)
    ;;
  enrich)
    scan_args+=(--llm)
    ;;
esac

if [[ -n "$language" && "$language" != "auto" && "$language" != "all" ]]; then
  scan_args+=(--language "$language")
fi

# cognium 5 `scan` has no --llm-base-url / --llm-model options (it exits 2
# with "unknown option"). The circle-ir-ai module reads the endpoint from
# LLM_BASE_URL and the model from LLM_ENRICHMENT_MODEL, which also covers the
# verification phase unless LLM_VERIFICATION_MODEL is set.
if [[ -n "${INPUT_LLM_BASE_URL:-}" ]]; then
  if [[ "$INPUT_LLM_BASE_URL" == *://*@* ]]; then
    mask_value "$(printf '%s' "$INPUT_LLM_BASE_URL" | sed -E 's#^.*://([^/@]*)@.*$#\1#')"
  fi
  export LLM_BASE_URL="$INPUT_LLM_BASE_URL"
fi

if [[ -n "${INPUT_LLM_MODEL:-}" ]]; then
  export LLM_ENRICHMENT_MODEL="$INPUT_LLM_MODEL"
fi

if [[ -n "${INPUT_MAX_FILES:-}" ]]; then
  echo "::warning::max-files is not supported by cognium 5 and is ignored."
fi

if [[ -n "${INPUT_CATEGORIES:-}" ]]; then
  categories="$(printf '%s' "$INPUT_CATEGORIES" | tr -d '[:space:]')"
  if [[ -n "$categories" ]]; then
    scan_args+=(--category "$categories")
  fi
fi

if [[ -n "${INPUT_EXTRA_ARGS:-}" ]]; then
  read -r -a extra_args <<< "$INPUT_EXTRA_ARGS"
  scan_args+=("${extra_args[@]}")
fi

redact_args "${scan_args[@]}"

# cognium 5 exits 1 when it reports findings: a result, not a failure.
# 2 (usage or config error) and 3 (analysis incomplete) stop the job.
run_cognium() {
  local rc=0
  cognium "$@" || rc=$?
  if [[ "$rc" -ne 0 && "$rc" -ne 1 ]]; then
    echo "cognium exited with code $rc" >&2
    exit "$rc"
  fi
}

echo "Running SARIF scan: cognium $redacted_cmd -f sarif -o $sarif_file"
run_cognium "${scan_args[@]}" -f sarif -o "$sarif_file"

if [[ "${INPUT_JSON_OUTPUT:-false}" == "true" ]]; then
  echo "Generating JSON output: cognium $redacted_cmd -f json -o $json_file"
  run_cognium "${scan_args[@]}" -f json -o "$json_file"
fi

findings_total="$(node -e "const fs=require('fs'); const s=fs.readFileSync(process.argv[1],'utf8'); const j=JSON.parse(s); const r=j.runs?.[0]?.results || []; console.log(r.length)" "$sarif_file")"

{
  if [[ -f "$json_file" ]]; then
    echo "json-file=$json_file"
  else
    echo "json-file="
  fi
  echo "sarif-file=$sarif_file"
  echo "findings-total=$findings_total"
} >> "$GITHUB_OUTPUT"

echo "Generated $sarif_file with $findings_total finding(s)."
