> **Archived. Use cognium:** this action is replaced by the `cognium` GitHub Action in [cogniumhq/cognium-dev](https://github.com/cogniumhq/cognium-dev) (`uses: cogniumhq/cognium-dev/packages/cli@<tag>`), which runs [`cognium`](https://www.npmjs.com/package/cognium) 5, the one Cognium CLI. `v2` below is this action's last release; `v1` keeps installing `cognium-ai`.

# Cognium AI Security Scan

Run `cognium scan` in GitHub Actions and publish SARIF results to GitHub code scanning. `cognium` is the open-source checking engine behind [Cognium Autonomous Loop](https://cognium.net).

The action installs the `cognium` npm package (5.0.0 by default), scans the repository with native SARIF output, and optionally uploads the SARIF file through `github/codeql-action/upload-sarif`.

## Usage

```yaml
name: cognium scan

on:
  push:
    branches: [main]
  pull_request:
    branches: [main]

permissions:
  contents: read
  security-events: write

jobs:
  cognium:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - uses: cogniumhq/cognium-ai-action@v2
        with:
          mode: static
          path: .
          upload-sarif: "true"
```

## Moving from v1

`v2` installs `cognium` 5 instead of `cognium-ai`:

- `package-version` now names a `cognium` version. A 4.x value (a `cognium-ai` version) stops the job with exit 2; pin `@v1` to keep `cognium-ai`.
- `mode: static` runs `cognium scan` with no model. `llm` and `verify` run `cognium scan --llm --llm-verify`, and `enrich` runs `cognium scan --llm`. These three install the optional `circle-ir-ai` module next to `cognium` (see [Licensing](#licensing)).
- `file-timeout` is passed as `--file-timeout-ms`. `max-files` is not supported by `cognium` 5 and is ignored with a warning.
- `cognium` exits `1` when it reports findings; the action treats that as a result and applies `fail-on-findings`. Exit `2` (usage or config error) and `3` (analysis incomplete) fail the job.
- SARIF is still uploaded under the `cognium-ai` category, so existing code-scanning alerts carry over.

## Model-backed scan

GitHub Models requires `models: read`.

```yaml
permissions:
  contents: read
  security-events: write
  models: read

jobs:
  cognium:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - uses: cogniumhq/cognium-ai-action@v2
        with:
          mode: llm
          llm-base-url: https://models.github.ai/inference
          llm-api-key: ${{ secrets.GITHUB_TOKEN }}
          llm-model: openai/gpt-4o-mini
```

Pass `llm-api-key` from `secrets.*`. Before a step runs, the runner prints its `env:` block, which includes the key. Only values that come from `secrets.*` are hidden there; a key taken from `vars.*`, a step output, or a literal string is printed in plain text.

## Inputs

| Input | Default | Description |
| --- | --- | --- |
| `path` | `.` | Path to scan, relative to the repository root. |
| `package-version` | `5.0.0` | npm version of `cognium` to install (5.0.0 or later). |
| `module-version` | empty | npm version of the optional `circle-ir-ai` module, installed only for `llm`, `enrich` and `verify`. Empty installs the latest. |
| `mode` | `static` | `static`, `llm`, `enrich` (model without the verification pass), or `verify`. |
| `language` | `auto` | Optional language filter such as `java`, `javascript`, `typescript`, `python`, `go`, `rust`, `bash`, `html` or `csharp`. |
| `upload-sarif` | `true` | Upload SARIF results to GitHub code scanning. |
| `json-output` | `false` | Also generate a native JSON result file. This runs a second scan. |
| `fail-on-findings` | `false` | Fail the job when one or more findings are reported. |
| `llm-base-url` | empty | OpenAI-compatible LLM base URL for the model-backed modes. Passed to `cognium` as `LLM_BASE_URL` (`cognium scan` has no `--llm-base-url` option). |
| `llm-api-key` | empty | LLM API key. Pass it from `secrets.*`; see [Model-backed scan](#model-backed-scan). Passed to `cognium` as `LLM_API_KEY`, never on the command line. |
| `llm-model` | empty | LLM model name for the model-backed modes. Passed to `cognium` as `LLM_ENRICHMENT_MODEL`, which the verification pass also uses unless `LLM_VERIFICATION_MODEL` is set. |
| `file-timeout` | `30` | Per-file scan timeout in seconds. |
| `max-files` | empty | Not supported by `cognium` 5; ignored with a warning. |
| `categories` | empty | Optional comma-separated category filters. |
| `extra-args` | empty | Additional trusted `cognium scan` arguments. |

## Outputs

| Output | Description |
| --- | --- |
| `sarif-file` | Path to the generated SARIF file. |
| `json-file` | Path to the native `cognium` JSON result file when `json-output` is `true`. |
| `findings-total` | Total findings parsed into SARIF. |

## Node.js runtime

The actions this action calls (`actions/setup-node` and `github/codeql-action/upload-sarif`) run on the runner's Node.js 24, so they do not trigger the Node.js 20 deprecation warning. Separately, the action installs Node.js 22 with `actions/setup-node` to run `cognium` itself; that is the scan's runtime, not the runtime of the actions, and it does not need to change for the Node.js 24 move.

## Licensing

This action's code is MIT. What it installs is licensed separately:

- `cognium` (and `circle-ir`, which it depends on) is MIT. `mode: static` installs only these.
- `circle-ir-ai`, installed for `llm`, `enrich` and `verify`, is licensed under the **PolyForm Noncommercial License 1.0.0**. Read its terms before you use a model-backed mode in commercial work.

## License

MIT
