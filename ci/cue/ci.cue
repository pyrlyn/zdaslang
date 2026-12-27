package ci

import (
	"github.com/pyrlyn/ci/pipeline"
	shared "github.com/pyrlyn/ci/steps"
)

// Order: the Python unit tests on Linux, then the macOS job; a failure stops the rest.
// A pull request starts CI once, when it is opened or marked ready for review; drafts and later
// pushes start nothing. Comment `/ci` or `run ci` on the pull request to run it for the last commit
// (ci-command.yml); `manual-result` then copies the result to that commit.
workflows: ci: {
	name: "Experimental backend CI"
	on: {
		push: branches: ["main"]
		pull_request: {
			branches: ["main", "pickme/bootstrap"]
			types:    pipeline.#PullRequestTypes
		}
		workflow_dispatch: null
	}
	permissions: contents: "read"

	// A pull request and the manual runs on its branch share a group, so a new run replaces the old one.
	concurrency: pipeline.#Concurrency & {#prefix: "zdaslang-ci"}
	jobs: {
		workflows: pipeline.#Generated
		"python-tests": {
			name:              "Benchmark parser and validator unit tests"
			if:                pipeline.#NotDraft
			"runs-on":         "ubuntu-24.04"
			"timeout-minutes": 10
			steps: [{
				uses: shared.#Actions.checkout.ref
				with: "persist-credentials": false
			}, {
				name: "Benchmark parser and validator unit tests (no timing assertions)"
				run:  "python3 -m unittest discover -s benchmarks -p 'test_*.py'"
			}]
		}
		"macos-arm64-release": {
			name:              "Apple ARM64 Release source / native parity"
			needs:             ["workflows", "python-tests"]
			"runs-on":         "macos-26"
			"timeout-minutes": 60
			env: {
				HOMEBREW_NO_AUTO_UPDATE:     "1"
				HOMEBREW_NO_INSTALL_CLEANUP: "1"
				PYTHONDONTWRITEBYTECODE:     "1"
			}
			steps: [{
				uses: shared.#Actions.checkout.ref
				with: "persist-credentials": false
			}, {
				uses: shared.#Actions.mise.ref
				with: version: "2026.11.14"
			}, {
				name:  "Verify host and install LLVM 22.1.8 shared development package"
				shell: "bash"
				run: """
					set -euo pipefail
					test "$(uname -m)" = arm64
					test "$(zig version)" = 0.17.1
					brew list --versions llvm@22 || brew install --force-bottle llvm@22
					llvm_config="$(brew --prefix llvm@22)/bin/llvm-config"
					test "$("$llvm_config" --version)" = 22.1.8
					echo "LLVM_CONFIG=$llvm_config" >> "$GITHUB_ENV"
					sw_vers
					clang --version
					cmake --version
					ninja --version
					python3 --version
					df -h "$RUNNER_TEMP"

					"""
			}, {
				name:  "Fetch exact upstream frontend in disposable checkout"
				shell: "bash"
				run: """
					set -euo pipefail
					pin=354993026c249ba1c13dd4393b54e34681777951
					root="$RUNNER_TEMP/zdas-upstream"
					git init "$root"
					git -C "$root" fetch --depth=1 --no-tags https://github.com/GaijinEntertainment/daScript.git "$pin"
					git -C "$root" switch --detach FETCH_HEAD
					test "$(git -C "$root" rev-parse HEAD)" = "$pin"
					echo "PINNED_ROOT=$root" >> "$GITHUB_ENV"

					"""
			}, {
				name:  "Synthetic and actual Release source / Context / managed / AOT checks"
				shell: "bash"
				run: """
					set -euo pipefail
					scripts/ci_release.sh "$PINNED_ROOT" "$LLVM_CONFIG" "$RUNNER_TEMP/zdas-proof"

					"""
			}]
		}
		"manual-result": pipeline.#ManualResult & {needs: ["workflows", "python-tests", "macos-arm64-release"]}
	}
}
