#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

bash -n \
    "$ROOT/ai-box" \
    "$ROOT/setup.sh" \
    "$ROOT/entrypoint.sh" \
    "$ROOT/ai-box-completion.sh" \
    "$ROOT/network-lockdown.sh" \
    "$ROOT/user-exec.sh" \
    "$ROOT/enter-shell.sh" \
    "$ROOT/dev-profile.sh" \
    "$ROOT/dev-shell.sh" \
    "$ROOT/dev-configure.sh" \
    "$ROOT/dev-proxy-run.sh" \
    "$ROOT/dev-tools.sh" \
    "$ROOT/dev-cache-trim.sh" \
    "$ROOT/dev-idle-stop.sh" \
    "$ROOT/clipboard-bridge/install-host.sh" \
    "$ROOT/clipboard-bridge/xclip-shim.sh" \
    "$ROOT/clipboard-bridge/img.sh" \
    "$ROOT/clipboard-bridge/diagnose.sh" \
    "$ROOT/computer-use/install-host.sh"

# The JXA watcher is JavaScript, not shell. Check it when a JS engine is around.
if command -v node >/dev/null 2>&1; then
    node --check "$ROOT/clipboard-bridge/clipbridge.js" >/dev/null \
        || { echo "clipbridge.js failed a JavaScript syntax check" >&2; exit 1; }
fi

# Mac app control (aibox cu): the gateway runs under the Command Line Tools python3 on macOS (3.9),
# the relay under the image's python3. Check both against 3.9 syntax, then run the unit tests
# for the gateway policy, the bounded manifest, MCP registration and the relay.
if command -v python3 >/dev/null 2>&1; then
    python3 - "$ROOT/computer-use/gateway.py" "$ROOT/computer-use/aibox-mac-mcp" <<'PY' \
        || { echo "computer-use python files failed a Python 3.9 syntax check" >&2; exit 1; }
import ast, sys
for path in sys.argv[1:]:
    with open(path, encoding="utf-8") as f:
        ast.parse(f.read(), path, feature_version=(3, 9))
PY
    if ! cu_test_output="$(PYTHONDONTWRITEBYTECODE=1 python3 "$ROOT/tests/cu_gateway_test.py" 2>&1)"; then
        printf '%s\n' "$cu_test_output" >&2
        echo "computer-use unit tests failed" >&2
        exit 1
    fi
fi

help_output="$($ROOT/ai-box --help)"
case "$help_output" in
    *"aibox"*"setup"*"build"*"aibox tmp"*"status"*) ;;
    *)
        echo "ai-box help output is missing expected commands" >&2
        exit 1
        ;;
esac

case "$help_output" in
    *"aibox cu install"*) ;;
    *) echo "ai-box help output is missing aibox cu" >&2; exit 1 ;;
esac

test -f "$ROOT/README.md"
test -f "$ROOT/README.en.md"
test -f "$ROOT/LICENSE"

# Every release version needs a changelog entry; the release workflow publishes that section.
aibox_version="$(sed -n 's/^AIBOX_VERSION="\(.*\)"$/\1/p' "$ROOT/ai-box")"
[ -n "$aibox_version" ] || { echo "ai-box does not declare AIBOX_VERSION" >&2; exit 1; }
grep -q "^## \[$aibox_version\]" "$ROOT/CHANGELOG.md" \
    || { echo "CHANGELOG.md has no entry for $aibox_version" >&2; exit 1; }
case "$("$ROOT/ai-box" --version)" in
    "aibox $aibox_version"*) ;;
    *) echo "ai-box --version does not report $aibox_version" >&2; exit 1 ;;
esac

# Exercise custom environment forwarding without requiring Apple container. Keep the
# fixture self-contained so config, credentials, caches, and env-files never touch the checkout.
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aibox-smoke.XXXXXX")"
# macOS sets TMPDIR with a trailing slash, which leaves a // in every derived path, while the
# launcher normalizes directories with cd && pwd. Normalize once so the paths compare equal.
TMP_ROOT="$(cd "$TMP_ROOT" && pwd)"
# Keep the machine wrapper away from the profile of whatever machine runs these tests.
export AIBOX_DEV_PROFILE="$TMP_ROOT/no-machine-profile"
cleanup() {
    rm -rf "$TMP_ROOT"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

FIXTURE="$TMP_ROOT/repo"
STUB_BIN="$TMP_ROOT/bin"
TEST_HOME="$TMP_ROOT/home"
RUN_TMP="$TMP_ROOT/runtime-tmp"
PROJECT="$TMP_ROOT/project"
STUB_ARGS="$TMP_ROOT/container.args"
STUB_CALLED="$TMP_ROOT/container.called"
STUB_ENV_COPY="$TMP_ROOT/container.env-copy"
STUB_ENV_PATH="$TMP_ROOT/container.env-path"
STUB_ENV_MODE="$TMP_ROOT/container.env-mode"
STUB_HOST_ENV="$TMP_ROOT/container.host-env"
STUB_CALLS="$TMP_ROOT/container.calls"
STUB_ENV_LOG="$TMP_ROOT/container.env-log"
STUB_BUILD_CONTEXT="$TMP_ROOT/container.build-context"
STUB_LS_RUNNING=""
STUB_LS_ALL=""
STUB_MACHINE_LIST=""
STUB_MACHINE_LIST_FAIL=0
STUB_IMAGE_PRESENT=1
STUB_MACHINE_INSPECT_JSON='[{"cpus":6,"createdDate":"2026-08-16T15:22:49Z","diskSize":2691284992,"homeMount":"rw","id":"aibox-dev","image":{"reference":"ai-sandbox-dev:latest"},"ipAddress":"192.168.65.5","memory":8589934592,"platform":{"architecture":"arm64","os":"linux"},"startedDate":"2026-08-16T15:22:50Z","status":"running","userSetup":{"gid":20,"uid":501,"username":"developer"}}]'
STUB_MACHINE_INSPECT_FAIL=0
STUB_DEV_SYSTEMD_FAIL=0
STUB_MACHINE_HOME=""
STUB_MACHINE_BUSY=""
STUB_CONTAINER_VERSION="1.6.0"
STUB_MAXFILES="491520"
ORIGINAL_PATH="$PATH"
HOST_STUB_PATH="$STUB_BIN:$ORIGINAL_PATH"

mkdir -p "$FIXTURE" "$STUB_BIN" "$TEST_HOME" "$RUN_TMP" "$PROJECT"
cp "$ROOT/ai-box" "$ROOT/aibox-ui.sh" "$ROOT/Dockerfile" "$ROOT/Dockerfile.dev" "$ROOT/Dockerfile.update" \
    "$ROOT/.dockerignore" "$ROOT/entrypoint.sh" "$ROOT/network-lockdown.sh" "$ROOT/user-exec.sh" \
    "$ROOT/enter-shell.sh" "$ROOT/dev-profile.sh" "$ROOT/dev-shell.sh" "$ROOT/dev-configure.sh" \
    "$ROOT/dev-proxy-run.sh" "$ROOT/dev-tools.sh" "$ROOT/dev-cache-trim.sh" "$ROOT/dev-idle-stop.sh" \
    "$ROOT/aibox-dev-proxy.service" "$ROOT/aibox-dev-cache-trim.service" "$ROOT/aibox-dev-idle-stop.service" \
    "$FIXTURE/"
cp -R "$ROOT/clipboard-bridge" "$FIXTURE/clipboard-bridge"
cp -R "$ROOT/computer-use" "$FIXTURE/computer-use"

cat > "$STUB_BIN/container" <<'STUB'
#!/usr/bin/env bash
set -eu

: > "$STUB_CALLED"
: > "$STUB_ARGS"
: > "$STUB_ENV_PATH"

{
    printf 'CALL'
    for arg in "$@"; do printf ' %s' "$arg"; done
    printf '\n'
} >> "$STUB_CALLS"

# Simulate a container that keeps running until a signal arrives (terminal closed).
if [ "${1:-}" = "run" ] && [ -n "${STUB_RUN_HANG:-}" ]; then
    printf '%s\n' "$$" > "$STUB_RUN_HANG"
    exec sleep 30
fi

if [ "${1:-}" = "build" ]; then
    # Record what the staged build context contains; the launcher runs build inside it.
    find . -type f | sort > "$STUB_BUILD_CONTEXT"
fi

if [ "${1:-}" = "--version" ]; then
    echo "container CLI version ${STUB_CONTAINER_VERSION:-1.6.0} (build: release, commit: stub)"
    exit 0
fi

if [ "${1:-}" = "machine" ] && [ "${2:-}" = "list" ]; then
    if [ "${STUB_MACHINE_LIST_FAIL:-0}" -eq 1 ]; then
        echo "machine service unavailable" >&2
        exit 1
    fi
    [ -z "${STUB_MACHINE_LIST:-}" ] || printf '%s\n' "$STUB_MACHINE_LIST"
    exit 0
fi

if [ "${1:-}" = "machine" ] && [ "${2:-}" = "inspect" ]; then
    if [ "${STUB_MACHINE_INSPECT_FAIL:-0}" -eq 1 ]; then
        echo "machine inspect unavailable" >&2
        exit 1
    fi
    printf '%s\n' "$STUB_MACHINE_INSPECT_JSON"
    exit 0
fi

if [ "${1:-}" = "image" ] && [ "${2:-}" = "inspect" ]; then
    [ "${STUB_IMAGE_PRESENT:-1}" -eq 1 ]
    exit $?
fi

# STUB_SYNC_FAIL_ONCE: the root sync step fails once (the machine went down under it).
if [ "${1:-}" = "machine" ] && [ "${2:-}" = "run" ] && [ -n "${STUB_SYNC_FAIL_ONCE:-}" ] \
    && [ -f "$STUB_SYNC_FAIL_ONCE" ]; then
    for arg in "$@"; do
        case "$arg" in
            *'exec /usr/local/sbin/aibox-dev-configure'*)
                rm -f "$STUB_SYNC_FAIL_ONCE"
                echo "machine stopped" >&2
                exit 1
                ;;
        esac
    done
fi

if [ "${1:-}" = "machine" ] && [ "${2:-}" = "run" ]; then
    for arg in "$@"; do
        case "$arg" in
            *'aibox dev systemd readiness timed out'*)
                if [ "${STUB_DEV_SYSTEMD_FAIL:-0}" -eq 1 ]; then
                    echo "aibox dev systemd readiness timed out" >&2
                    exit 1
                fi
                ;;
        esac
    done
fi

# Simulate the few in-machine commands the legacy migration uses. STUB_MACHINE_HOME stands
# for the machine user's own home (/home/dev); empty means the machine has no such data.
stub_machine_cmd() {
    shift 2
    while [ $# -gt 0 ]; do
        case "$1" in
            --name|--env-file|--workdir|-w|-u|--user) shift 2 ;;
            --root|--interactive|--tty|-i|-t) shift ;;
            *) break ;;
        esac
    done
    case "${1:-}" in
        printenv)
            [ -z "${STUB_MACHINE_HOME:-}" ] || echo /home/dev
            return 0
            ;;
        /usr/local/sbin/aibox-dev-tools)
            # STUB_DEV_TOOLS_VERSION:机内 `aibox-dev-tools version` 的输出(含 backup 行)
            if [ "${2:-}" = version ] && [ -n "${STUB_DEV_TOOLS_VERSION:-}" ]; then
                printf '%b\n' "$STUB_DEV_TOOLS_VERSION"
                return 0
            fi
            ;;
        pgrep)
            [ -n "${STUB_MACHINE_BUSY:-}" ]
            return $?
            ;;
        ls|cp|mv|ln|test|tar)
            [ -n "${STUB_MACHINE_HOME:-}" ] || return 2
            stub_cmd="$1"
            shift
            stub_mapped=()
            for arg in "$@"; do
                stub_mapped+=("${arg//\/home\/dev/$STUB_MACHINE_HOME}")
            done
            if [ "$stub_cmd" = tar ] && [ -f "$STUB_MACHINE_HOME/fail-archive" ]; then
                # A readable archive followed by failure must still abort migration.
                "$stub_cmd" "${stub_mapped[@]}"
                return 1
            fi
            "$stub_cmd" "${stub_mapped[@]}"
            return $?
            ;;
    esac
    return 99
}
if [ "${1:-}" = "machine" ] && [ "${2:-}" = "run" ]; then
    stub_rc=0
    stub_machine_cmd "$@" || stub_rc=$?
    [ "$stub_rc" -eq 99 ] || exit "$stub_rc"
fi

if [ "${1:-}" = "ls" ]; then
    list_output="${STUB_LS_RUNNING:-}"
    for arg in "$@"; do
        if [ "$arg" = "-a" ] || [ "$arg" = "--all" ]; then
            list_output="${STUB_LS_ALL:-}"
        fi
    done
    [ -z "$list_output" ] || printf '%s\n' "$list_output"
    exit 0
fi

env_file=""
expect_env_file=0
for arg in "$@"; do
    printf '%s\n' "$arg" >> "$STUB_ARGS"
    if [ "$expect_env_file" -eq 1 ]; then
        env_file="$arg"
        expect_env_file=0
        continue
    fi
    case "$arg" in
        --env-file)
            expect_env_file=1
            ;;
        *:/run/aibox/user-env:ro)
            env_file="${arg%:/run/aibox/user-env:ro}"
            ;;
    esac
done

{
    printf 'PATH=%s\n' "$PATH"
    printf 'HOME=%s\n' "$HOME"
    printf 'AIBOX_CU_TOKEN=%s\n' "${AIBOX_CU_TOKEN-<unset>}"
} > "$STUB_HOST_ENV"

if [ -n "$env_file" ]; then
    printf '%s\n' "$env_file" > "$STUB_ENV_PATH"
    cp "$env_file" "$STUB_ENV_COPY"
    if env_mode="$(stat -f '%Lp' "$env_file" 2>/dev/null)"; then
        :
    else
        env_mode="$(stat -c '%a' "$env_file")"
    fi
    printf '%s\n' "$env_mode" > "$STUB_ENV_MODE"
    {
        printf 'ENV_FOR'
        for arg in "$@"; do printf ' %s' "$arg"; done
        printf '\n'
        cat "$env_file"
        printf 'END_ENV\n'
    } >> "$STUB_ENV_LOG"
fi
STUB
cat > "$STUB_BIN/curl" <<'STUB'
#!/bin/sh
printf '{"name":"stub","version":"9.9.9"}\n'
STUB
# The clipboard bridge status asks launchd whether the watcher is loaded. Answer "not
# loaded" so the real host's watcher (if any) never leaks into the results.
cat > "$STUB_BIN/launchctl" <<'STUB'
#!/bin/sh
[ "${1:-}" != "print" ]
STUB
# aibox only runs on macOS; pretend to be one unless a test asks otherwise.
cat > "$STUB_BIN/uname" <<'STUB'
#!/bin/sh
case "${1:-}" in
    -m) echo arm64 ;;
    *)  echo "${STUB_UNAME:-Darwin}" ;;
esac
STUB
# The persistent machine's cache trim threshold follows the Mac's kern.maxfiles.
cat > "$STUB_BIN/sysctl" <<'STUB'
#!/bin/sh
case "$*" in
    *kern.maxfiles*) echo "${STUB_MAXFILES:-491520}" ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$STUB_BIN/sysctl"
chmod +x "$STUB_BIN/container" "$STUB_BIN/curl" "$STUB_BIN/launchctl" "$STUB_BIN/uname" \
    "$FIXTURE/ai-box" "$FIXTURE/entrypoint.sh"

fail() {
    echo "smoke test failed: $1" >&2
    exit 1
}

file_mode_of() {
    stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}

assert_file_has_line() {
    grep -qxF -- "$2" "$1" || fail "$3"
}

assert_file_contains() {
    grep -qF -- "$2" "$1" || fail "$3"
}

assert_file_omits() {
    if grep -qF -- "$2" "$1"; then
        fail "$3"
    fi
}

assert_arg_pair() {
    expected_flag="$1"
    expected_value="$2"
    expect_value=0
    pair_found=0
    while IFS= read -r arg; do
        if [ "$expect_value" -eq 1 ]; then
            if [ "$arg" = "$expected_value" ]; then
                pair_found=1
                break
            fi
            expect_value=0
        fi
        if [ "$arg" = "$expected_flag" ]; then
            expect_value=1
        fi
    done < "$STUB_ARGS"
    [ "$pair_found" -eq 1 ] || fail "container argv is missing the expected $expected_flag pair"
}

arg_value_after() {
    expected_flag="$1"
    expect_value=0
    while IFS= read -r arg; do
        if [ "$expect_value" -eq 1 ]; then
            printf '%s\n' "$arg"
            return 0
        fi
        if [ "$arg" = "$expected_flag" ]; then
            expect_value=1
        fi
    done < "$STUB_ARGS"
    return 1
}

reset_stub_files() {
    rm -f "$STUB_ARGS" "$STUB_CALLED" "$STUB_ENV_COPY" "$STUB_ENV_PATH" \
        "$STUB_ENV_MODE" "$STUB_HOST_ENV" "$STUB_CALLS"
    rm -f "$STUB_ENV_LOG"
}

run_fixture() (
    export HOME="$TEST_HOME"
    export PATH="$HOST_STUB_PATH"
    export TMPDIR="$RUN_TMP"
    export STUB_ARGS STUB_CALLED STUB_ENV_COPY STUB_ENV_PATH STUB_ENV_MODE STUB_HOST_ENV
    export STUB_CALLS STUB_ENV_LOG STUB_LS_RUNNING STUB_LS_ALL STUB_MACHINE_LIST STUB_MACHINE_LIST_FAIL STUB_IMAGE_PRESENT
    export STUB_MACHINE_INSPECT_JSON STUB_MACHINE_INSPECT_FAIL STUB_DEV_SYSTEMD_FAIL STUB_MACHINE_HOME STUB_MACHINE_BUSY STUB_CONTAINER_VERSION STUB_BUILD_CONTEXT STUB_MAXFILES
    export ANTHROPIC_API_KEY="host-anthropic-key-must-not-be-forwarded"
    unset OPENAI_API_KEY AIBOX_PROXY AIBOX_TZ AIBOX_LANG AIBOX_MEMORY AIBOX_CPUS
    unset AIBOX_CACHE_TRIM_THRESHOLD AIBOX_DEV_IDLE_STOP AIBOX_DEV_USER_SERVICES
    [ -z "${FIXTURE_MEMORY:-}" ] || export AIBOX_MEMORY="$FIXTURE_MEMORY"
    unset FIXED_SOCKS_HOST FIXED_SOCKS_PORT FIXED_SOCKS_USER FIXED_SOCKS_PASS
    "$FIXTURE/ai-box" tmp "$PROJECT"
)

run_fixture_command() (
    export HOME="$TEST_HOME"
    export PATH="$HOST_STUB_PATH"
    export TMPDIR="$RUN_TMP"
    export STUB_ARGS STUB_CALLED STUB_ENV_COPY STUB_ENV_PATH STUB_ENV_MODE STUB_HOST_ENV
    export STUB_CALLS STUB_ENV_LOG STUB_LS_RUNNING STUB_LS_ALL STUB_MACHINE_LIST STUB_MACHINE_LIST_FAIL STUB_IMAGE_PRESENT
    export STUB_MACHINE_INSPECT_JSON STUB_MACHINE_INSPECT_FAIL STUB_DEV_SYSTEMD_FAIL STUB_MACHINE_HOME STUB_MACHINE_BUSY STUB_CONTAINER_VERSION STUB_BUILD_CONTEXT STUB_MAXFILES
    unset AIBOX_PROXY AIBOX_TZ AIBOX_LANG AIBOX_MEMORY AIBOX_CPUS
    unset AIBOX_CACHE_TRIM_THRESHOLD AIBOX_DEV_IDLE_STOP AIBOX_DEV_USER_SERVICES
    unset FIXED_SOCKS_HOST FIXED_SOCKS_PORT FIXED_SOCKS_USER FIXED_SOCKS_PASS
    "$FIXTURE/ai-box" "$@"
)

# A UTF-8 locale for the quoting tests: macOS Bash 3.2 writes part of a multibyte character
# raw in printf %q output under one, which is not valid UTF-8 (container rejects such an
# env-file). Empty when the system has none; the ASCII check below still applies.
UTF8_LOCALE="$(locale -a 2>/dev/null | grep -i -m 1 -E '^en_US\.utf-?8$' || true)"
[ -n "$UTF8_LOCALE" ] || UTF8_LOCALE="$(locale -a 2>/dev/null | grep -i -m 1 -E '^C\.utf-?8$' || true)"
# Fails when the text has a byte outside printable ASCII.
assert_ascii() {
    if printf '%s' "$1" | LC_ALL=C grep -q '[^ -~]'; then
        fail "$2"
    fi
}

# The environment the root sync step got on its most recent run (from STUB_ENV_LOG).
last_root_env() {
    awk '
        /^ENV_FOR machine run --name aibox-dev --root / { block = ""; capture = 1 }
        capture { block = block $0 "\n" }
        capture && /^END_ENV$/ { capture = 0; last = block }
        END { printf "%s", last }
    ' "$STUB_ENV_LOG"
}

# Most cases run as an already-migrated install; the legacy-migration cases below
# remove this marker explicitly.
mkdir -p "$TEST_HOME/.aibox"
printf 'choice=test\n' > "$TEST_HOME/.aibox/.migrated"

# An explicitly empty indexed array must work under macOS Bash 3.2 + set -u and must
# not create or mount an env-file.
cat > "$TEST_HOME/.aibox/aibox.conf" <<'CONF'
AIBOX_PROXY=""
AIBOX_TZ="UTC"
AIBOX_LANG="C.UTF-8"
AIBOX_ENV_VARS=()
CONF
reset_stub_files
run_fixture > "$TMP_ROOT/empty.output" 2>&1 || fail "empty AIBOX_ENV_VARS launch failed"
[ -f "$STUB_CALLED" ] || fail "container stub was not called for an empty array"
assert_file_omits "$STUB_ARGS" '--env-file' \
    "empty AIBOX_ENV_VARS unexpectedly passed an env-file"
assert_file_omits "$STUB_ARGS" '/run/aibox/user-env' \
    "empty AIBOX_ENV_VARS unexpectedly mounted an env-file"
assert_file_omits "$STUB_ARGS" 'ANTHROPIC_API_KEY' \
    "unlisted host ANTHROPIC_API_KEY was forwarded"
assert_arg_pair --label 'com.simpletang.ai-sandbox.managed=true'
assert_arg_pair --label 'com.simpletang.ai-sandbox.project=project'
# The CLIs live in root-owned /usr/local; the in-container updater can only fail.
assert_arg_pair -e 'DISABLE_AUTOUPDATER=1'
grep -q '^export DISABLE_AUTOUPDATER=1$' "$ROOT/dev-profile.sh" \
    || fail "the persistent machine profile no longer disables the CLI auto-updater"
assert_file_omits "$STUB_ARGS" 'CAP_NET_ADMIN' \
    "direct mode unexpectedly requested CAP_NET_ADMIN"
container_name="$(arg_value_after --name)" || fail "container argv is missing --name"
printf '%s\n' "$container_name" | grep -Eq '^aibox-project-[0-9]{6}-[0-9]+$' \
    || fail "container name is outside the dedicated aibox namespace"
if find "$RUN_TMP" -type f -name 'aibox-env.*' | grep -q .; then
    fail "empty AIBOX_ENV_VARS left an env-file"
fi
assert_arg_pair -v "$TEST_HOME/.aibox/claude:/home/node/.claude"
assert_arg_pair -v "$TEST_HOME/.aibox/codex:/home/node/.codex"
assert_file_omits "$STUB_ARGS" "$FIXTURE/creds" \
    "ephemeral container still mounted credentials from the checkout"
assert_arg_pair -w '/workspace/project'

# Mounting the whole home must not make the home itself the working directory:
# Claude Code walks its working directory, and a home's worth of files through
# virtiofs exhausts the host's file handles. The home stays mounted as usual.
reset_stub_files
run_fixture_command tmp "$TEST_HOME" > "$TMP_ROOT/home-cwd.output" 2>&1 \
    || fail "launching with the home directory as the project failed"
home_workdir="$(arg_value_after -w)" || fail "container argv is missing -w"
case "$home_workdir" in
    /workspace/*/.aibox/home-workdir) ;;
    *) fail "home launch used $home_workdir as the working directory" ;;
esac
[ -d "$TEST_HOME/.aibox/home-workdir" ] || fail "home launch did not create ~/.aibox/home-workdir"
assert_file_contains "$STUB_ARGS" "$TEST_HOME:${home_workdir%/.aibox/home-workdir}" \
    "home launch no longer mounted the home directory"
assert_file_omits "$STUB_ARGS" '--add-dir' "a plain shell launch passed --add-dir"
assert_file_contains "$TMP_ROOT/home-cwd.output" "--add-dir ${home_workdir%/.aibox/home-workdir}" \
    "a plain shell home launch did not explain how to run claude on the mount"

# claude itself gets the mount as an additional directory; otherwise every read or edit
# of a home file falls outside its working directory and needs a permission prompt.
reset_stub_files
run_fixture_command tmp cc "$TEST_HOME" > "$TMP_ROOT/home-cc.output" 2>&1 \
    || fail "aibox tmp cc on the home directory failed"
assert_arg_pair -w "$home_workdir"
assert_file_contains "$STUB_ARGS" "claude --add-dir ${home_workdir%/.aibox/home-workdir}; exec bash" \
    "aibox tmp cc on the home directory did not add the mount as a claude directory"

# A parent of the home (/Users, /) contains it as well.
reset_stub_files
run_fixture_command tmp cc "$TMP_ROOT" > "$TMP_ROOT/home-parent.output" 2>&1 \
    || fail "launching with a parent of the home directory failed"
parent_workdir="$(arg_value_after -w)" || fail "container argv is missing -w"
case "$parent_workdir" in
    /workspace/*/home/.aibox/home-workdir) ;;
    *) fail "a parent-of-home launch used $parent_workdir as the working directory" ;;
esac
assert_file_contains "$STUB_ARGS" "claude --add-dir ${parent_workdir%/home/.aibox/home-workdir}; exec bash" \
    "a parent-of-home launch did not add the mount as a claude directory"

# An ordinary project keeps its mount as the working directory and a bare claude.
reset_stub_files
run_fixture_command tmp cc "$PROJECT" > "$TMP_ROOT/project-cc.output" 2>&1 \
    || fail "aibox tmp cc on a project failed"
assert_arg_pair -w '/workspace/project'
assert_file_contains "$STUB_ARGS" 'claude; exec bash' "aibox tmp cc on a project changed the claude command"
assert_file_omits "$STUB_ARGS" '--add-dir' "aibox tmp cc on a project passed --add-dir"

# aibox tmp cc [/path] -- <args>: each argument is shell-quoted into the command line, so
# running that line hands claude exactly the original arguments.
TMP_LAUNCH_BIN="$TMP_ROOT/tmp-launch-bin"
mkdir -p "$TMP_LAUNCH_BIN"
cat > "$TMP_LAUNCH_BIN/claude" <<'STUB'
#!/bin/sh
for arg in "$@"; do printf '%s\n' "$arg"; done > "$TMP_LAUNCH_MARK"
STUB
chmod +x "$TMP_LAUNCH_BIN/claude"
TMP_LAUNCH_MARK="$TMP_ROOT/tmp-launch.mark"
reset_stub_files
LC_ALL="${UTF8_LOCALE:-C}" run_fixture_command tmp cc "$PROJECT" -- --resume 'a b' '你好 "x"' "it's" \
    > "$TMP_ROOT/tmp-cc-args.output" 2>&1 || fail "aibox tmp cc with CLI arguments failed"
assert_arg_pair -w '/workspace/project'
tmp_launch_line="$(arg_value_after -c)" || fail "aibox tmp cc -- did not run a bash -c command line"
assert_ascii "$tmp_launch_line" "aibox tmp cc -- put raw non-ASCII bytes on the command line under ${UTF8_LOCALE:-C}"
case "$tmp_launch_line" in
    claude\ *'; exec bash') ;;
    *) fail "aibox tmp cc -- built an unexpected command line: $tmp_launch_line" ;;
esac
PATH="$TMP_LAUNCH_BIN:$PATH" TMP_LAUNCH_MARK="$TMP_LAUNCH_MARK" \
    bash -c "${tmp_launch_line%; exec bash}" < /dev/null || fail "the aibox tmp cc command line did not run"
printf '%s\n' --resume 'a b' '你好 "x"' "it's" > "$TMP_ROOT/tmp-launch.expected"
cmp -s "$TMP_ROOT/tmp-launch.expected" "$TMP_LAUNCH_MARK" \
    || fail "aibox tmp cc -- arguments did not reach claude verbatim"
# With the home as the mount, --add-dir goes after the user's arguments: it takes several
# directories and would swallow a prompt that followed it.
reset_stub_files
run_fixture_command tmp cc "$TEST_HOME" -- 'fix it' > "$TMP_ROOT/tmp-cc-home-args.output" 2>&1 \
    || fail "aibox tmp cc on the home with a prompt failed"
assert_file_contains "$STUB_ARGS" "claude fix\\ it --add-dir ${home_workdir%/.aibox/home-workdir}; exec bash" \
    "aibox tmp cc put --add-dir before the user's arguments"
reset_stub_files
if run_fixture_command tmp cc "$PROJECT" --resume > "$TMP_ROOT/tmp-cc-bad.output" 2>&1; then
    fail "aibox tmp cc accepted CLI arguments without --"
fi
assert_file_contains "$TMP_ROOT/tmp-cc-bad.output" '写在 -- 之后' \
    "aibox tmp cc without -- did not explain where CLI arguments go"
[ ! -f "$STUB_CALLED" ] || fail "aibox tmp cc with misplaced arguments still started a container"

# Legacy login state lives in two places: the checkout's creds/ (temporary containers) and
# the machine user's own ~/.claude (persistent container). The first launch copies it into
# ~/.aibox; with both present the user picks one or merges. Old data is never deleted: the
# machine's directories are renamed and replaced by links to ~/.aibox, creds/ moves to
# ~/.aibox/legacy/.
MACHINE_HOME_DIR="$TMP_ROOT/machine-home"
LEGACY_DST="$TEST_HOME/.aibox"
reset_legacy() {
    rm -rf "$LEGACY_DST" "$FIXTURE/creds" "$MACHINE_HOME_DIR"
    mkdir -p "$FIXTURE/creds/claude/projects/-workspace-proj" "$FIXTURE/creds/codex"
    printf 'tmp-md\n' > "$FIXTURE/creds/claude/CLAUDE.md"
    printf 'tmp-only\n' > "$FIXTURE/creds/claude/tmp-only"
    printf 'tmp-session\n' > "$FIXTURE/creds/claude/projects/-workspace-proj/s.jsonl"
    printf 'tmp-codex\n' > "$FIXTURE/creds/codex/auth.json"
    mkdir -p "$MACHINE_HOME_DIR/.claude/projects/-Users-dev-proj"
    printf 'machine-md\n' > "$MACHINE_HOME_DIR/.claude/CLAUDE.md"
    printf 'machine-session\n' > "$MACHINE_HOME_DIR/.claude/projects/-Users-dev-proj/s.jsonl"
}

# Only the checkout has legacy data and there is no machine: copied without asking.
reset_legacy
STUB_MACHINE_LIST=""
STUB_MACHINE_HOME=""
reset_stub_files
run_fixture < /dev/null > "$TMP_ROOT/migrate-tmp-only.output" 2>&1 \
    || fail "launch with legacy checkout state failed"
assert_file_has_line "$LEGACY_DST/claude/CLAUDE.md" 'tmp-md' \
    "legacy checkout Claude state was not copied into ~/.aibox"
assert_file_has_line "$LEGACY_DST/codex/auth.json" 'tmp-codex' \
    "legacy checkout Codex state was not copied into ~/.aibox"
[ ! -e "$FIXTURE/creds" ] || fail "migrated checkout state was left in the checkout"
legacy_backup="$(ls -d "$LEGACY_DST"/legacy/creds-*/claude/CLAUDE.md 2>/dev/null | head -n 1)"
[ -n "$legacy_backup" ] || fail "migration did not keep a backup of the checkout state"
[ -f "$LEGACY_DST/.migrated" ] || fail "migration did not record completion"
mkdir -p "$FIXTURE/creds/claude"
printf 'changed\n' > "$FIXTURE/creds/claude/CLAUDE.md"
reset_stub_files
run_fixture < /dev/null > "$TMP_ROOT/migrate-again.output" 2>&1 \
    || fail "launch after a completed migration failed"
assert_file_has_line "$LEGACY_DST/claude/CLAUDE.md" 'tmp-md' \
    "a completed migration ran again"

# Both sources, default answer: merge with the persistent container's state as the base.
reset_legacy
STUB_MACHINE_LIST="aibox-dev"
STUB_MACHINE_HOME="$MACHINE_HOME_DIR"
reset_stub_files
printf '\n' | run_fixture > "$TMP_ROOT/migrate-merge.output" 2>&1 \
    || fail "merging legacy state failed"
assert_file_has_line "$LEGACY_DST/claude/CLAUDE.md" 'machine-md' \
    "merge did not keep the persistent container's file as the base"
assert_file_has_line "$LEGACY_DST/claude/CLAUDE.md.from-tmp" 'tmp-md' \
    "merge did not set the conflicting temporary-container file aside"
assert_file_has_line "$LEGACY_DST/claude/projects/-Users-dev-proj/s.jsonl" 'machine-session' \
    "merge lost the persistent container's sessions"
assert_file_has_line "$LEGACY_DST/claude/projects/-workspace-proj/s.jsonl" 'tmp-session' \
    "merge lost the temporary container's sessions"
assert_file_has_line "$LEGACY_DST/claude/tmp-only" 'tmp-only' \
    "merge dropped a file that only the temporary container had"
assert_file_has_line "$LEGACY_DST/codex/auth.json" 'tmp-codex' \
    "Codex state that only the temporary container had was not copied"
assert_file_contains "$TMP_ROOT/migrate-merge.output" 'CLAUDE.md.from-tmp' \
    "merge did not report the conflicting file"
[ -L "$MACHINE_HOME_DIR/.claude" ] || fail "the machine's old ~/.claude was not replaced by a link"
[ "$(readlink "$MACHINE_HOME_DIR/.claude")" = "$LEGACY_DST/claude" ] \
    || fail "the machine's ~/.claude link does not point at ~/.aibox/claude"
machine_backup="$(ls -d "$MACHINE_HOME_DIR"/.claude.pre-aibox-*/CLAUDE.md 2>/dev/null | head -n 1)"
[ -n "$machine_backup" ] || fail "the machine's old ~/.claude was not kept as a backup"
assert_file_has_line "$machine_backup" 'machine-md' "the machine backup lost its content"
[ ! -e "$MACHINE_HOME_DIR/.codex" ] || fail "migration invented a machine ~/.codex it never had"
[ ! -e "$FIXTURE/creds" ] || fail "merged checkout state was left in the checkout"

# Choosing one source copies only that one (falling back to the other per tool).
reset_legacy
reset_stub_files
printf '1\n' | run_fixture > "$TMP_ROOT/migrate-machine.output" 2>&1 \
    || fail "choosing the persistent container's state failed"
assert_file_has_line "$LEGACY_DST/claude/CLAUDE.md" 'machine-md' \
    "choice 1 did not use the persistent container's state"
[ ! -e "$LEGACY_DST/claude/tmp-only" ] || fail "choice 1 mixed in the temporary container's files"
assert_file_has_line "$LEGACY_DST/codex/auth.json" 'tmp-codex' \
    "choice 1 did not fall back for a tool the machine never used"
reset_legacy
reset_stub_files
printf '2\n' | run_fixture > "$TMP_ROOT/migrate-tmp.output" 2>&1 \
    || fail "choosing the temporary container's state failed"
assert_file_has_line "$LEGACY_DST/claude/CLAUDE.md" 'tmp-md' \
    "choice 2 did not use the temporary container's state"
[ ! -e "$LEGACY_DST/claude/projects/-Users-dev-proj" ] \
    || fail "choice 2 mixed in the persistent container's files"
[ -L "$MACHINE_HOME_DIR/.claude" ] \
    || fail "choice 2 left the unused machine ~/.claude where non-login entry points still use it"

# Codex daemon sockets cannot be copied to the host share. Skip the runtime endpoint,
# retain credentials (including hidden files and links), and keep the original backup.
reset_legacy
mkdir -p "$MACHINE_HOME_DIR/.codex/app-server-daemon"
printf 'machine-codex\n' > "$MACHINE_HOME_DIR/.codex/auth.json"
printf 'hidden\n' > "$MACHINE_HOME_DIR/.codex/.hidden"
ln -s auth.json "$MACHINE_HOME_DIR/.codex/auth-link"
python3 - "$MACHINE_HOME_DIR/.codex/app-server-daemon/daemon-updater.sock" <<'PY'
import os
import socket
import sys
os.chdir(os.path.dirname(sys.argv[1]))
with socket.socket(socket.AF_UNIX) as endpoint:
    endpoint.bind(os.path.basename(sys.argv[1]))
PY
reset_stub_files
printf '1\n' | run_fixture > "$TMP_ROOT/migrate-socket.output" 2>&1 \
    || fail "migration failed on a Codex daemon socket"
assert_file_has_line "$LEGACY_DST/codex/auth.json" 'machine-codex' \
    "socket migration lost Codex credentials"
assert_file_has_line "$LEGACY_DST/codex/.hidden" 'hidden' \
    "socket migration lost a hidden file"
[ "$(readlink "$LEGACY_DST/codex/auth-link")" = auth.json ] \
    || fail "socket migration lost a symbolic link"
[ ! -e "$LEGACY_DST/codex/app-server-daemon/daemon-updater.sock" ] \
    || fail "migration copied a runtime socket"
[ -S "$MACHINE_HOME_DIR"/.codex.pre-aibox-*/app-server-daemon/daemon-updater.sock ] \
    || fail "migration did not retain the original socket in the backup"
[ -f "$LEGACY_DST/.migrated" ] || fail "socket migration did not complete"

# An archive producer failure must not be masked by successful extraction.
reset_legacy
touch "$MACHINE_HOME_DIR/fail-archive"
reset_stub_files
if printf '1\n' | run_fixture > "$TMP_ROOT/migrate-archive-fail.output" 2>&1; then
    fail "migration ignored an archive producer failure"
fi
[ ! -f "$LEGACY_DST/.migrated" ] || fail "failed copying recorded completion"
[ ! -L "$MACHINE_HOME_DIR/.claude" ] || fail "failed copying replaced the source"
[ -d "$FIXTURE/creds" ] || fail "failed copying moved the checkout source"
rm "$MACHINE_HOME_DIR/fail-archive"
reset_stub_files
printf '1\n' | run_fixture > "$TMP_ROOT/migrate-archive-retry.output" 2>&1 \
    || fail "retrying an interrupted migration failed"
[ -f "$LEGACY_DST/.migrated" ] || fail "retried migration did not complete"

# Running Claude/Codex in the machine (or old temporary containers) would keep writing to the
# old locations, so the migration warns and only proceeds on an explicit yes.
reset_legacy
STUB_MACHINE_BUSY=1
reset_stub_files
if printf 'n\n' | run_fixture > "$TMP_ROOT/migrate-busy.output" 2>&1; then
    fail "migration proceeded while Claude was still running in the machine"
fi
assert_file_contains "$TMP_ROOT/migrate-busy.output" 'Claude Code' \
    "the busy warning did not name the running tool"
[ ! -f "$LEGACY_DST/.migrated" ] || fail "a declined busy migration recorded completion"
[ ! -L "$MACHINE_HOME_DIR/.claude" ] || fail "a declined busy migration touched the machine's data"
reset_stub_files
printf 'y\n3\n' | run_fixture > "$TMP_ROOT/migrate-busy-yes.output" 2>&1 \
    || fail "confirming a busy migration failed"
[ -f "$LEGACY_DST/.migrated" ] || fail "a confirmed busy migration did not complete"
STUB_MACHINE_BUSY=""

# "Later" and a closed stdin both stop without starting anything or recording completion.
for later_input in '4' ''; do
    reset_legacy
    reset_stub_files
    if printf '%s' "$later_input" | run_fixture > "$TMP_ROOT/migrate-later.output" 2>&1; then
        fail "postponing the migration still launched a container"
    fi
    [ ! -f "$LEGACY_DST/.migrated" ] || fail "postponing the migration recorded completion"
    assert_file_omits "$STUB_CALLS" 'CALL run' "postponing the migration still ran a container"
done

# Content already in ~/.aibox is moved aside instead of being mixed with legacy data.
reset_legacy
mkdir -p "$LEGACY_DST/claude"
printf 'fresh-login\n' > "$LEGACY_DST/claude/existing"
reset_stub_files
printf '3\n' | run_fixture > "$TMP_ROOT/migrate-aside.output" 2>&1 \
    || fail "migrating over an existing ~/.aibox failed"
aside_file="$(ls -d "$LEGACY_DST"/claude.before-migrate-*/existing 2>/dev/null | head -n 1)"
[ -n "$aside_file" ] || fail "existing ~/.aibox content was not moved aside"
[ ! -e "$LEGACY_DST/claude/existing" ] || fail "existing ~/.aibox content was mixed with legacy data"

# aibox migrate runs the same flow explicitly and reports when it is already done.
reset_legacy
reset_stub_files
printf '3\n' | run_fixture_command migrate > "$TMP_ROOT/migrate-explicit.output" 2>&1 \
    || fail "aibox migrate failed"
[ -f "$LEGACY_DST/.migrated" ] || fail "aibox migrate did not record completion"
assert_file_contains "$STUB_CALLS" 'CALL machine run --name aibox-dev tar -cf - -C /home/dev/.claude .' \
    "aibox migrate did not copy the machine state from inside the machine"
rm -f "$LEGACY_DST/.migrated"
rm -rf "$FIXTURE/creds"
run_fixture_command migrate < /dev/null > "$TMP_ROOT/migrate-relink.output" 2>&1 \
    || fail "a machine whose ~/.claude is already a link was treated as legacy data"
run_fixture_command migrate > "$TMP_ROOT/migrate-done.output" 2>&1 \
    || fail "aibox migrate after completion failed"
assert_file_contains "$TMP_ROOT/migrate-done.output" '已经迁移过' \
    "aibox migrate did not report a completed migration"

# aibox migrate --from: the old install lives in another directory (Homebrew, a fresh clone),
# where the automatic check never looks. Its data is copied, the source stays untouched,
# existing ~/.aibox state is set aside and an existing aibox.conf is kept.
OLD_INSTALL="$TMP_ROOT/old install"
rm -rf "$FIXTURE/creds" "$MACHINE_HOME_DIR" "$LEGACY_DST" "$OLD_INSTALL"
mkdir -p "$OLD_INSTALL/creds/claude/projects/-workspace-p" "$OLD_INSTALL/creds/codex" "$OLD_INSTALL/third_party"
printf 'old-md\n' > "$OLD_INSTALL/creds/claude/CLAUDE.md"
printf 'old-session\n' > "$OLD_INSTALL/creds/claude/projects/-workspace-p/s.jsonl"
printf 'old-codex\n' > "$OLD_INSTALL/creds/codex/auth.json"
printf 'AIBOX_TZ="UTC"\n' > "$OLD_INSTALL/aibox.conf"
printf 'gost-binary\n' > "$OLD_INSTALL/third_party/gost"
old_install_sum() { (cd "$OLD_INSTALL" && find . -type f -exec cksum {} + | sort); }
old_install_sum > "$TMP_ROOT/old-install.before"
mkdir -p "$LEGACY_DST/claude"
printf 'choice=none\n' > "$LEGACY_DST/.migrated"
printf 'new-login\n' > "$LEGACY_DST/claude/existing"
printf 'AIBOX_TZ="Asia/Shanghai"\n' > "$LEGACY_DST/aibox.conf"
STUB_MACHINE_LIST=""
reset_stub_files
run_fixture_command migrate --from "$OLD_INSTALL" < /dev/null > "$TMP_ROOT/migrate-from.output" 2>&1 \
    || fail "aibox migrate --from failed"
old_install_sum > "$TMP_ROOT/old-install.after"
cmp -s "$TMP_ROOT/old-install.before" "$TMP_ROOT/old-install.after" \
    || fail "aibox migrate --from changed the old install"
assert_file_has_line "$LEGACY_DST/claude/CLAUDE.md" 'old-md' "aibox migrate --from did not copy Claude state"
assert_file_has_line "$LEGACY_DST/claude/projects/-workspace-p/s.jsonl" 'old-session' \
    "aibox migrate --from did not copy Claude sessions"
assert_file_has_line "$LEGACY_DST/codex/auth.json" 'old-codex' "aibox migrate --from did not copy Codex state"
assert_file_has_line "$LEGACY_DST/third_party/gost" 'gost-binary' "aibox migrate --from did not copy gost"
[ ! -e "$LEGACY_DST/claude/existing" ] || fail "aibox migrate --from mixed existing state with the old one"
ls -d "$LEGACY_DST"/claude.before-migrate-* >/dev/null 2>&1 \
    || fail "aibox migrate --from did not set existing Claude state aside"
assert_file_has_line "$LEGACY_DST/aibox.conf" 'AIBOX_TZ="Asia/Shanghai"' \
    "aibox migrate --from overwrote the existing aibox.conf"
from_conf="$(ls "$LEGACY_DST"/aibox.conf.from-* 2>/dev/null | head -n 1)"
[ -n "$from_conf" ] && grep -qxF 'AIBOX_TZ="UTC"' "$from_conf" \
    || fail "aibox migrate --from did not keep the old aibox.conf next to the existing one"
assert_file_contains "$LEGACY_DST/.migrated" 'choice=from:' "aibox migrate --from did not record the migration"
if run_fixture_command migrate --from "$TMP_ROOT/no-such-dir" > "$TMP_ROOT/migrate-from-missing.output" 2>&1; then
    fail "aibox migrate --from accepted a missing directory"
fi
mkdir -p "$TMP_ROOT/empty-install"
if run_fixture_command migrate --from "$TMP_ROOT/empty-install" > "$TMP_ROOT/migrate-from-empty.output" 2>&1; then
    fail "aibox migrate --from accepted a directory without old data"
fi
assert_file_contains "$TMP_ROOT/migrate-from-empty.output" '没有旧版数据' \
    "aibox migrate --from did not explain that the directory holds no old data"

rm -rf "$FIXTURE/creds" "$MACHINE_HOME_DIR" "$LEGACY_DST" "$OLD_INSTALL" "$TMP_ROOT/empty-install"
mkdir -p "$LEGACY_DST"
printf 'choice=test\n' > "$LEGACY_DST/.migrated"
STUB_MACHINE_LIST=""
STUB_MACHINE_HOME=""

# Without the ephemeral image the launcher must stop before container run, which would
# otherwise try to pull a same-named image from Docker Hub, and point at the setup wizard.
reset_stub_files
STUB_IMAGE_PRESENT=0
if run_fixture > "$TMP_ROOT/no-image.output" 2>&1; then
    fail "launch without the ephemeral image unexpectedly succeeded"
fi
STUB_IMAGE_PRESENT=1
assert_file_contains "$TMP_ROOT/no-image.output" 'aibox build' \
    "missing-image error does not say how to build the image"
assert_file_contains "$TMP_ROOT/no-image.output" 'aibox setup' \
    "missing-image error does not point to the setup wizard"
assert_file_omits "$STUB_CALLS" 'CALL run' \
    "launcher called container run without the ephemeral image"

# Values live only in the temporary env-file. PATH and HOME are intentionally included
# to prove they do not alter how the host-side launcher finds the container stub or caches.
cat > "$TEST_HOME/.aibox/aibox.conf" <<'CONF'
AIBOX_PROXY=""
AIBOX_TZ="UTC"
AIBOX_LANG="C.UTF-8"
AIBOX_ENV_VARS=(
    'SPACE_VALUE=alpha beta gamma'
    'JSON_VALUE={"kind":"smoke","expression":"left=right"}'
    'EQUALS_VALUE=left=middle=right'
    'EMPTY_VALUE='
    'PATH=/container-only/bin'
    'HOME=/container-only/home'
)
CONF
cat > "$TMP_ROOT/expected.env" <<'ENVFILE'
SPACE_VALUE=alpha beta gamma
JSON_VALUE={"kind":"smoke","expression":"left=right"}
EQUALS_VALUE=left=middle=right
EMPTY_VALUE=
PATH=/container-only/bin
HOME=/container-only/home
ENVFILE

reset_stub_files
run_fixture > "$TMP_ROOT/valid.output" 2>&1 || fail "valid AIBOX_ENV_VARS launch failed"
[ -f "$STUB_CALLED" ] || fail "container stub was not called for valid config"
[ -f "$STUB_ENV_COPY" ] || fail "container stub did not copy the env-file"
cmp -s "$TMP_ROOT/expected.env" "$STUB_ENV_COPY" || fail "env-file content was not preserved"
assert_file_has_line "$STUB_ENV_MODE" '600' "env-file permissions were not 0600"
assert_file_has_line "$STUB_HOST_ENV" "PATH=$HOST_STUB_PATH" \
    "custom PATH affected the host container process"
assert_file_has_line "$STUB_HOST_ENV" "HOME=$TEST_HOME" \
    "custom HOME affected the host container process"

env_file_path="$(sed -n '1p' "$STUB_ENV_PATH")"
[ -n "$env_file_path" ] || fail "container stub did not record the env-file path"
assert_file_omits "$STUB_ARGS" '--env-file' \
    "custom environment was injected into the root entrypoint"
assert_arg_pair -v "$env_file_path:/run/aibox/user-env:ro"
[ ! -e "$env_file_path" ] || fail "launcher did not remove the env-file after container returned"
if find "$RUN_TMP" -type f -name 'aibox-env.*' | grep -q .; then
    fail "launcher left an unrecorded env-file"
fi

for custom_name in SPACE_VALUE JSON_VALUE EQUALS_VALUE EMPTY_VALUE PATH HOME; do
    assert_file_omits "$STUB_ARGS" "$custom_name=" \
        "custom assignment leaked into container argv"
done
assert_file_omits "$STUB_ARGS" 'alpha beta gamma' \
    "space-containing secret appeared as a container argument"
assert_file_omits "$STUB_ARGS" '{"kind":"smoke","expression":"left=right"}' \
    "JSON secret appeared as a container argument"
assert_file_omits "$STUB_ARGS" 'left=middle=right' \
    "equals-containing secret appeared as a container argument"
assert_file_omits "$STUB_ARGS" '/container-only/bin' \
    "custom PATH appeared as a container argument"
assert_file_omits "$STUB_ARGS" '/container-only/home' \
    "custom HOME appeared as a container argument"
assert_file_omits "$STUB_ARGS" 'ANTHROPIC_API_KEY' \
    "unlisted host ANTHROPIC_API_KEY was forwarded"
assert_file_omits "$STUB_ARGS" 'host-anthropic-key-must-not-be-forwarded' \
    "host ANTHROPIC_API_KEY value leaked into container argv"

# Proxy mode must request only the capability needed for the entrypoint firewall.
cat > "$TEST_HOME/.aibox/aibox.conf" <<'CONF'
AIBOX_PROXY="socks5h://proxy.example.invalid:1080"
AIBOX_TZ="UTC"
AIBOX_LANG="C.UTF-8"
AIBOX_ENV_VARS=()
CONF
reset_stub_files
run_fixture > "$TMP_ROOT/proxy.output" 2>&1 || fail "proxy-mode launch failed"
assert_arg_pair --cap-add CAP_NET_ADMIN
assert_arg_pair --label 'com.simpletang.ai-sandbox.managed=true'

# Resources: 8192M and the container's own CPU default unless aibox.conf says otherwise.
# Build caches (Maven / Gradle) are no longer mounted.
assert_arg_pair --memory 8192M
assert_file_omits "$STUB_ARGS" '--cpus' "a launch without AIBOX_CPUS passed --cpus"
assert_file_omits "$STUB_ARGS" '/.m2' "the temporary container still mounts a Maven cache"
assert_file_omits "$STUB_ARGS" '/.gradle' "the temporary container still mounts a Gradle cache"
cat > "$TEST_HOME/.aibox/aibox.conf" <<'CONF'
AIBOX_PROXY=""
AIBOX_TZ="UTC"
AIBOX_LANG="C.UTF-8"
AIBOX_MEMORY="16g"
AIBOX_CPUS="6"
AIBOX_ENV_VARS=()
CONF
reset_stub_files
run_fixture > "$TMP_ROOT/resources.output" 2>&1 || fail "launch with configured resources failed"
assert_arg_pair --memory 16G
assert_arg_pair --cpus 6
reset_stub_files
FIXTURE_MEMORY=4G run_fixture > "$TMP_ROOT/resources-env.output" 2>&1 \
    || fail "launch with AIBOX_MEMORY from the environment failed"
assert_arg_pair --memory 4G
for bad_resource in 'AIBOX_MEMORY="8"' 'AIBOX_MEMORY="8GB"' 'AIBOX_CPUS="0"' 'AIBOX_CPUS="two"'; do
    printf 'AIBOX_TZ="UTC"\n%s\n' "$bad_resource" > "$TEST_HOME/.aibox/aibox.conf"
    reset_stub_files
    if run_fixture > "$TMP_ROOT/resources-bad.output" 2>&1; then
        fail "an invalid resource setting was accepted: $bad_resource"
    fi
    assert_file_contains "$TMP_ROOT/resources-bad.output" '格式不对' \
        "an invalid resource setting was not explained: $bad_resource"
    [ ! -e "$STUB_ARGS" ] || fail "an invalid resource setting still started a container: $bad_resource"
done
cat > "$TEST_HOME/.aibox/aibox.conf" <<'CONF'
AIBOX_PROXY="socks5h://proxy.example.invalid:1080"
AIBOX_TZ="UTC"
AIBOX_LANG="C.UTF-8"
AIBOX_ENV_VARS=()
CONF

# Legacy ai-* and other names must never enter the managed container list.
STUB_LS_RUNNING="aibox-alpha-project-120000-101
ai-legacy-project-120000
unrelated-container"
STUB_LS_ALL="$STUB_LS_RUNNING"
run_fixture_command tmp list > "$TMP_ROOT/list.output" 2>&1 || fail "managed list failed"
assert_file_contains "$TMP_ROOT/list.output" 'aibox-alpha-project-120000-101' \
    "managed aibox container was omitted from list"
assert_file_omits "$TMP_ROOT/list.output" 'ai-legacy-project-120000' \
    "legacy ai-* container leaked into managed list"
assert_file_omits "$TMP_ROOT/list.output" 'unrelated-container' \
    "unrelated container leaked into managed list"

reset_stub_files
STUB_LS_RUNNING="aibox-alpha-project-120000-101"
run_fixture_command tmp enter 1 > "$TMP_ROOT/enter.output" 2>&1 \
    || fail "entering a managed container failed"
assert_arg_pair -u root
assert_arg_pair -w '/workspace/alpha-project'
assert_file_contains "$STUB_ARGS" '/usr/local/sbin/aibox-enter-shell' \
    "enter did not use the trusted privilege-drop helper"

# Without a target, enter offers a menu of the running containers (item numbers outside a
# terminal); end of input cancels instead of picking one.
reset_stub_files
STUB_LS_RUNNING="aibox-alpha-project-120000-101
aibox-beta-project-120500-202"
printf '2\n' | run_fixture_command tmp enter > "$TMP_ROOT/enter-menu.output" 2>&1 \
    || fail "choosing a container from the enter menu failed"
assert_file_contains "$TMP_ROOT/enter-menu.output" 'beta-project' \
    "the enter menu did not list the running containers"
assert_arg_pair -w '/workspace/beta-project'
reset_stub_files
if run_fixture_command tmp enter < /dev/null > "$TMP_ROOT/enter-eof.output" 2>&1; then
    fail "enter without input should cancel"
fi
[ ! -s "$STUB_ARGS" ] || fail "enter without input still entered a container"
STUB_LS_RUNNING=""
STUB_LS_ALL=""

# A container that exits normally is already gone (--rm); the launcher must not stop it again.
reset_stub_files
run_fixture > "$TMP_ROOT/normal-exit.output" 2>&1 || fail "normal temporary launch failed"
assert_file_omits "$STUB_CALLS" 'CALL stop' \
    "a container that exited normally was stopped again"

# Closing the terminal (SIGHUP to the launcher and the attached container run) must
# not leave the container running unattended in the background.
reset_stub_files
STUB_RUN_HANG="$TMP_ROOT/run-hang.pid"
rm -f "$STUB_RUN_HANG"
STUB_RUN_HANG="$STUB_RUN_HANG" run_fixture > "$TMP_ROOT/hup.output" 2>&1 &
hup_job=$!
for _ in $(seq 1 100); do [ -s "$STUB_RUN_HANG" ] && break; sleep 0.1; done
[ -s "$STUB_RUN_HANG" ] || fail "the hanging container stub never started"
launcher_pid="$(pgrep -f "$FIXTURE/ai-box tmp" | head -n 1)" || fail "launcher process not found"
kill -HUP "$launcher_pid" "$(cat "$STUB_RUN_HANG")"
wait "$hup_job" || true
grep -q '^CALL stop aibox-project-' "$STUB_CALLS" \
    || fail "the launcher did not stop its container after SIGHUP"

# The persistent development machine is created once, then machine run handles both
# booting a stopped machine and opening its login shell.
cat > "$TEST_HOME/.aibox/aibox.conf" <<'CONF'
AIBOX_PROXY="socks5h://dev-proxy.example.invalid:1080"
AIBOX_TZ="Asia/Shanghai"
AIBOX_LANG="zh_CN.UTF-8"
AIBOX_ENV_VARS=(
    'DEV_SECRET=dev secret with spaces'
)
CONF
reset_stub_files
STUB_MACHINE_LIST=""
STUB_IMAGE_PRESENT=1
run_fixture_command > "$TMP_ROOT/dev-create.output" 2>&1 \
    || fail "first persistent development-machine launch failed"
assert_file_contains "$STUB_CALLS" \
    'CALL machine create --name aibox-dev --memory 8192M --home-mount rw ai-sandbox-dev:latest' \
    "dev did not create the expected persistent machine"
assert_file_contains "$STUB_CALLS" \
    'CALL machine run --interactive --tty --name aibox-dev' \
    "dev did not enter the persistent machine"
assert_file_contains "$STUB_CALLS" \
    'CALL machine run --name aibox-dev --root --env-file' \
    "dev did not configure machine-wide services through a root-only environment"
assert_file_contains "$STUB_CALLS" 'systemctl show --property=SystemState --value' \
    "dev did not wait for systemd after booting the machine"
assert_file_contains "$STUB_CALLS" '/usr/local/sbin/aibox-dev-configure' \
    "dev did not run the trusted machine configuration helper"
systemd_ready_line="$(grep -n -m 1 'systemctl show --property=SystemState --value' "$STUB_CALLS" | cut -d: -f1)"
system_config_line="$(grep -n -m 1 '/usr/local/sbin/aibox-dev-configure' "$STUB_CALLS" | cut -d: -f1)"
if (( systemd_ready_line >= system_config_line )); then
    fail "dev applied system configuration before systemd was ready"
fi
assert_file_contains "$STUB_CALLS" '--env-file' \
    "dev did not inject its environment through an env-file"
assert_file_omits "$STUB_CALLS" '--rm' \
    "persistent machine creation unexpectedly requested automatic removal"
assert_file_omits "$STUB_CALLS" 'dev-proxy.example.invalid' \
    "dev proxy credentials leaked into container argv"
assert_file_omits "$STUB_CALLS" 'dev secret with spaces' \
    "dev custom environment leaked into container argv"
assert_file_contains "$STUB_ENV_COPY" 'AIBOX_PROXY=socks5h://dev-proxy.example.invalid:1080' \
    "dev proxy was omitted from its env-file"
assert_file_contains "$STUB_ENV_COPY" 'AIBOX_TZ=Asia/Shanghai' \
    "dev timezone was omitted from its env-file"
assert_file_contains "$STUB_ENV_COPY" 'AIBOX_LANG=zh_CN.UTF-8' \
    "dev locale was omitted from its env-file"
assert_file_contains "$STUB_ENV_COPY" 'DEV_SECRET=dev secret with spaces' \
    "dev custom environment was omitted from its env-file"
root_env_block="$(awk '
    /^ENV_FOR machine run --name aibox-dev --root / { capture = 1 }
    capture { print }
    capture && /^END_ENV$/ { exit }
' "$STUB_ENV_LOG")"
case "$root_env_block" in
    *'DEV_SECRET='*) fail "dev custom environment reached the root configuration process" ;;
esac
case "$root_env_block" in
    *'AIBOX_TZ=Asia/Shanghai'*) ;;
    *) fail "dev root configuration did not receive the resolved timezone" ;;
esac
case "$root_env_block" in
    *'AIBOX_LANG='*) fail "dev locale reached the root configuration process" ;;
esac
case "$root_env_block" in
    *'AIBOX_PROXY=socks5h://dev-proxy.example.invalid:1080'*) ;;
    *) fail "dev root configuration did not receive the proxy setting" ;;
esac
case "$root_env_block" in
    *"AIBOX_STATE_DIR=$TEST_HOME/.aibox"*) ;;
    *) fail "dev root configuration did not receive the host-side ~/.aibox path" ;;
esac
case "$root_env_block" in
    *"AIBOX_HOST_UID="*) ;;
    *) fail "dev root configuration did not receive the host UID" ;;
esac
case "$root_env_block" in
    *'ln -s "$AIBOX_STATE_DIR/$name"'*) ;;
    *) fail "dev root configuration does not link the machine user's ~/.claude to ~/.aibox" ;;
esac
assert_file_omits "$STUB_ENV_COPY" 'AIBOX_DEV_LAUNCH=' \
    "a plain aibox shell asked the machine to launch a tool"
# Machine options: the cache trim threshold follows kern.maxfiles (491520 here), idle stop
# is off, and a plain session must not force a proxy restart that cuts other sessions.
case "$root_env_block" in
    *'AIBOX_CACHE_TRIM_THRESHOLD=49152'*) ;;
    *) fail "dev root configuration did not get a threshold of kern.maxfiles / 10" ;;
esac
case "$root_env_block" in
    *'AIBOX_DEV_IDLE_STOP=0'*) ;;
    *) fail "idle stop is not off by default" ;;
esac
case "$root_env_block" in
    *'AIBOX_PROXY_FORCE='*) fail "a plain session forced a proxy restart" ;;
esac
case "$root_env_block" in
    *'flock -w 120 9'*) ;;
    *) fail "concurrent root sync steps are not serialized" ;;
esac
case "$root_env_block" in
    *'date +%s > /run/aibox/last-activity'*) ;;
    *) fail "the root sync step does not record activity for idle stop" ;;
esac
case "$root_env_block" in
    *'AIBOX_PROXY_REFRESH="$proxy_changed"'*) ;;
    *) fail "the root sync step does not tell the configuration whether the proxy changed" ;;
esac
assert_file_has_line "$STUB_ENV_MODE" '600' "dev env-file permissions were not 0600"
dev_env_file_path="$(sed -n '1p' "$STUB_ENV_PATH")"
[ ! -e "$dev_env_file_path" ] || fail "dev launcher did not remove its env-file"
if find "$RUN_TMP" -type f \( -name 'aibox-dev-env.*' -o -name 'aibox-dev-system.*' \) | grep -q .; then
    fail "dev launcher left a temporary environment file"
fi

# Configured resources apply when the machine is first created.
cp "$TEST_HOME/.aibox/aibox.conf" "$TMP_ROOT/dev-conf.saved"
printf 'AIBOX_MEMORY="12G"\nAIBOX_CPUS="3"\n' >> "$TEST_HOME/.aibox/aibox.conf"
reset_stub_files
STUB_MACHINE_LIST=""
run_fixture_command > "$TMP_ROOT/dev-create-resources.output" 2>&1 \
    || fail "creating the persistent machine with configured resources failed"
assert_file_contains "$STUB_CALLS" \
    'CALL machine create --name aibox-dev --memory 12G --cpus 3 --home-mount rw ai-sandbox-dev:latest' \
    "the persistent machine was not created with the configured resources"
mv "$TMP_ROOT/dev-conf.saved" "$TEST_HOME/.aibox/aibox.conf"

reset_stub_files
STUB_MACHINE_LIST="aibox-dev"
run_fixture_command > "$TMP_ROOT/dev-existing.output" 2>&1 \
    || fail "existing persistent development-machine launch failed"
assert_file_omits "$STUB_CALLS" 'CALL machine create' \
    "existing persistent machine was recreated"
assert_file_contains "$STUB_CALLS" \
    'CALL machine run --interactive --tty --name aibox-dev' \
    "existing persistent machine was not entered"

reset_stub_files
run_fixture_command start > "$TMP_ROOT/dev-start.output" 2>&1 \
    || fail "starting the persistent machine without a shell failed"
assert_file_contains "$STUB_CALLS" \
    'CALL machine run --name aibox-dev --root --env-file' \
    "dev start did not apply machine configuration"
assert_file_omits "$STUB_CALLS" 'CALL machine run --interactive' \
    "dev start unexpectedly opened a login shell"

reset_stub_files
STUB_DEV_SYSTEMD_FAIL=1
if run_fixture_command start > "$TMP_ROOT/dev-systemd-timeout.output" 2>&1; then
    fail "dev start ignored a systemd readiness timeout"
fi
assert_file_contains "$TMP_ROOT/dev-systemd-timeout.output" \
    '长期容器启动后 systemd 未能在 30 秒内就绪' \
    "dev start did not explain its systemd readiness failure"
assert_file_omits "$STUB_CALLS" '/usr/local/sbin/aibox-dev-configure' \
    "dev configured the machine after systemd readiness failed"
assert_file_omits "$STUB_CALLS" '/usr/local/bin/aibox-dev-shell' \
    "dev opened a login shell after systemd readiness failed"
STUB_DEV_SYSTEMD_FAIL=0

reset_stub_files
run_fixture_command restart > "$TMP_ROOT/dev-restart.output" 2>&1 \
    || fail "restarting the persistent machine failed"
assert_file_contains "$STUB_CALLS" 'CALL machine stop aibox-dev' \
    "dev restart did not stop the machine first"
assert_file_contains "$STUB_CALLS" '/usr/local/sbin/aibox-dev-configure' \
    "dev restart did not reapply machine configuration"

# container machine run re-splits plain arguments on spaces, so exec passes the command
# shell-quoted through the env-file and the machine wrapper restores it verbatim. Wrapper
# scripts use exec, so it runs in the caller's directory, leaves stdout to the command and
# allocates a tty only when stdin and stdout are terminals (here they are not).
DEV_EXEC_DIR="$TEST_HOME/项目 dir"
mkdir -p "$DEV_EXEC_DIR"
DEV_EXEC_DIR_REAL="$(cd -P "$DEV_EXEC_DIR" && pwd)"
reset_stub_files
(cd "$DEV_EXEC_DIR" && run_fixture_command exec printf '%s|' 'two words' "it's" '你好 "x"') \
    > "$TMP_ROOT/dev-exec.output" 2> "$TMP_ROOT/dev-exec.stderr" \
    || fail "executing a command in the persistent machine failed"
assert_file_contains "$STUB_CALLS" \
    "CALL machine run --interactive --name aibox-dev --env-file" \
    "dev exec did not run an interactive machine process"
assert_file_omits "$STUB_CALLS" 'CALL machine run --interactive --tty' \
    "dev exec allocated a tty although stdin and stdout are not terminals"
assert_file_contains "$STUB_CALLS" "--workdir $DEV_EXEC_DIR_REAL /usr/local/bin/aibox-dev-shell" \
    "dev exec did not run in the caller's directory through the environment wrapper"
assert_file_omits "$STUB_CALLS" 'two words' \
    "dev exec passed its arguments on the machine run command line"
[ ! -s "$TMP_ROOT/dev-exec.output" ] || fail "dev exec wrote launcher messages to stdout"
assert_file_contains "$TMP_ROOT/dev-exec.stderr" '在长期容器内执行命令' \
    "dev exec no longer reports what it runs on stderr"
dev_exec_value="$(sed -n 's/^AIBOX_DEV_EXEC=//p' "$STUB_ENV_COPY")"
[ -n "$dev_exec_value" ] || fail "dev exec did not pass its command through the env-file"
AIBOX_DEV_EXEC="$dev_exec_value" /bin/bash "$ROOT/dev-shell.sh" > "$TMP_ROOT/dev-exec.result" 2>&1 \
    || fail "the machine wrapper could not run the quoted exec command"
[ "$(cat "$TMP_ROOT/dev-exec.result")" = "two words|it's|你好 \"x\"|" ] \
    || fail "dev exec did not preserve arguments with spaces, quotes and non-ASCII text"

# The same under a UTF-8 locale: the env-file must stay pure ASCII and decode to the same bytes.
reset_stub_files
(cd "$DEV_EXEC_DIR" && LC_ALL="${UTF8_LOCALE:-C}" run_fixture_command exec printf '%s|' '中文 a' "it's") \
    > "$TMP_ROOT/dev-exec-utf8.output" 2>&1 || fail "dev exec under a UTF-8 locale failed"
dev_exec_utf8="$(sed -n 's/^AIBOX_DEV_EXEC=//p' "$STUB_ENV_COPY")"
[ -n "$dev_exec_utf8" ] || fail "dev exec under a UTF-8 locale did not pass its command through the env-file"
assert_ascii "$dev_exec_utf8" "dev exec wrote raw non-ASCII bytes to the env-file under ${UTF8_LOCALE:-C}"
AIBOX_DEV_EXEC="$dev_exec_utf8" /bin/bash "$ROOT/dev-shell.sh" > "$TMP_ROOT/dev-exec-utf8.result" 2>&1 \
    || fail "the machine wrapper could not run the exec command quoted under a UTF-8 locale"
[ "$(cat "$TMP_ROOT/dev-exec-utf8.result")" = "中文 a|it's|" ] \
    || fail "dev exec under a UTF-8 locale did not preserve non-ASCII arguments"

# The machine sees only the home. exec refuses a directory outside it instead of running
# the command somewhere else; -C picks the directory explicitly.
reset_stub_files
if (cd "$TMP_ROOT" && run_fixture_command exec pwd) > "$TMP_ROOT/dev-exec-outside.output" 2>&1; then
    fail "dev exec ran a command from a directory outside the home"
fi
assert_file_contains "$TMP_ROOT/dev-exec-outside.output" 'aibox exec -C' \
    "dev exec outside the home did not explain how to pick a directory"
[ ! -f "$STUB_CALLS" ] || assert_file_omits "$STUB_CALLS" '/usr/local/bin/aibox-dev-shell' \
    "dev exec reached the machine from a directory outside the home"
reset_stub_files
(cd "$TMP_ROOT" && run_fixture_command exec -C "$DEV_EXEC_DIR" pwd) > "$TMP_ROOT/dev-exec-dir.output" 2>&1 \
    || fail "dev exec -C failed"
assert_file_contains "$STUB_CALLS" "--workdir $DEV_EXEC_DIR_REAL /usr/local/bin/aibox-dev-shell" \
    "dev exec -C did not run in the given directory"
reset_stub_files
if run_fixture_command exec -C "$TMP_ROOT" pwd > "$TMP_ROOT/dev-exec-dir-outside.output" 2>&1; then
    fail "dev exec -C accepted a directory outside the home"
fi
[ ! -f "$STUB_CALLS" ] || assert_file_omits "$STUB_CALLS" '/usr/local/bin/aibox-dev-shell' \
    "dev exec -C reached the machine with a directory outside the home"

# aibox cc -- <args>: the arguments reach the CLI verbatim (restored by the machine
# wrapper below). Without -- the extra arguments are rejected with a hint.
reset_stub_files
(cd "$DEV_EXEC_DIR" && LC_ALL="${UTF8_LOCALE:-C}" run_fixture_command cc -- --resume 'a b' '你好 "x"' "it's") \
    > "$TMP_ROOT/dev-cc-args.output" 2>&1 || fail "aibox cc with CLI arguments failed"
assert_file_contains "$STUB_CALLS" "--workdir $DEV_EXEC_DIR_REAL /usr/local/bin/aibox-dev-shell" \
    "aibox cc -- did not start in the current directory"
assert_file_has_line "$STUB_ENV_COPY" 'AIBOX_DEV_LAUNCH=claude' "aibox cc -- did not launch claude"
dev_launch_args="$(sed -n 's/^AIBOX_DEV_LAUNCH_ARGS=//p' "$STUB_ENV_COPY")"
[ -n "$dev_launch_args" ] || fail "aibox cc -- did not pass its arguments through the env-file"
assert_ascii "$dev_launch_args" "aibox cc -- wrote raw non-ASCII bytes to the env-file under ${UTF8_LOCALE:-C}"
assert_file_omits "$STUB_CALLS" 'a b' "aibox cc -- passed its arguments on the machine run command line"
for bad_launch in "--resume" "$DEV_EXEC_DIR extra"; do
    # shellcheck disable=SC2086 # the second case is two words on purpose
    if run_fixture_command cc $bad_launch > "$TMP_ROOT/dev-cc-bad.output" 2>&1; then
        fail "aibox cc accepted CLI arguments without --: $bad_launch"
    fi
    assert_file_contains "$TMP_ROOT/dev-cc-bad.output" '写在 -- 之后' \
        "aibox cc without -- did not explain where CLI arguments go"
done

# Machine options from aibox.conf reach the root sync step: the cache trim threshold
# (kern.maxfiles / 10 between 10000 and 50000, or set by hand), idle stop and its ignore
# list, and systemd user services. aibox start forces a proxy refresh.
cp "$TEST_HOME/.aibox/aibox.conf" "$TMP_ROOT/dev-conf.saved"
for maxfiles_case in 184320:18432 50000:10000 4000000:50000; do
    reset_stub_files
    STUB_MAXFILES="${maxfiles_case%%:*}" run_fixture_command start > "$TMP_ROOT/dev-trim.output" 2>&1 \
        || fail "start with kern.maxfiles=${maxfiles_case%%:*} failed"
    case "$(last_root_env)" in
        *"AIBOX_CACHE_TRIM_THRESHOLD=${maxfiles_case#*:}"*) ;;
        *) fail "kern.maxfiles=${maxfiles_case%%:*} did not give a threshold of ${maxfiles_case#*:}" ;;
    esac
    case "$(last_root_env)" in
        *'AIBOX_PROXY_FORCE=1'*) ;;
        *) fail "aibox start did not force a proxy refresh" ;;
    esac
done
cat >> "$TEST_HOME/.aibox/aibox.conf" <<'CONF'
AIBOX_CACHE_TRIM_THRESHOLD="12345"
AIBOX_DEV_IDLE_STOP="on"
AIBOX_DEV_USER_SERVICES="on"
AIBOX_DEV_IDLE_IGNORE=(
    '*/fuliu daemon'
    '*my agent --serve*'
)
CONF
reset_stub_files
run_fixture_command start > "$TMP_ROOT/dev-options.output" 2>&1 || fail "start with machine options failed"
dev_options_env="$(last_root_env)"
# The image has no pam_systemd, so user@.service needs XDG_RUNTIME_DIR from a drop-in.
for expected_option in AIBOX_CACHE_TRIM_THRESHOLD=12345 AIBOX_DEV_IDLE_STOP=30 AIBOX_DEV_USER_SERVICES=on \
                       'loginctl enable-linger' 'Environment=XDG_RUNTIME_DIR=/run/user/%%i' \
                       '/etc/aibox/idle-stop-minutes' '/etc/aibox/cache-trim-threshold'; do
    case "$dev_options_env" in
        *"$expected_option"*) ;;
        *) fail "the root sync step is missing $expected_option" ;;
    esac
done
printf '%s\n' '*/fuliu daemon' '*my agent --serve*' > "$TMP_ROOT/idle-ignore.expected"
cmp -s "$TMP_ROOT/idle-ignore.expected" "$TEST_HOME/.aibox/machine/idle-ignore" \
    || fail "the idle stop ignore list was not staged one pattern per line"
printf 'AIBOX_DEV_IDLE_STOP="45"\nAIBOX_DEV_IDLE_IGNORE=()\n' >> "$TEST_HOME/.aibox/aibox.conf"
reset_stub_files
run_fixture_command start > "$TMP_ROOT/dev-idle-45.output" 2>&1 || fail "start with a 45-minute idle stop failed"
case "$(last_root_env)" in
    *'AIBOX_DEV_IDLE_STOP=45'*) ;;
    *) fail "a numeric AIBOX_DEV_IDLE_STOP did not reach the machine" ;;
esac
[ ! -s "$TEST_HOME/.aibox/machine/idle-ignore" ] || fail "an emptied ignore list left stale patterns staged"
printf 'AIBOX_DEV_IDLE_STOP="soon"\n' >> "$TEST_HOME/.aibox/aibox.conf"
reset_stub_files
run_fixture_command start > "$TMP_ROOT/dev-idle-bad.output" 2>&1 \
    || fail "an unrecognized AIBOX_DEV_IDLE_STOP stopped the launch"
assert_file_contains "$TMP_ROOT/dev-idle-bad.output" 'AIBOX_DEV_IDLE_STOP' \
    "an unrecognized AIBOX_DEV_IDLE_STOP was not reported"
case "$(last_root_env)" in
    *'AIBOX_DEV_IDLE_STOP=0'*) ;;
    *) fail "an unrecognized AIBOX_DEV_IDLE_STOP did not turn idle stop off" ;;
esac
printf 'AIBOX_CACHE_TRIM_THRESHOLD="lots"\n' >> "$TEST_HOME/.aibox/aibox.conf"
reset_stub_files
if run_fixture_command start > "$TMP_ROOT/dev-trim-bad.output" 2>&1; then
    fail "an invalid AIBOX_CACHE_TRIM_THRESHOLD was accepted"
fi
assert_file_contains "$TMP_ROOT/dev-trim-bad.output" 'AIBOX_CACHE_TRIM_THRESHOLD' \
    "an invalid AIBOX_CACHE_TRIM_THRESHOLD was not reported"
mv "$TMP_ROOT/dev-conf.saved" "$TEST_HOME/.aibox/aibox.conf"

# A failed root sync step (the machine may have been stopping for idle stop right then)
# is retried once after waiting for systemd again.
touch "$TMP_ROOT/sync-fail-once"
reset_stub_files
STUB_SYNC_FAIL_ONCE="$TMP_ROOT/sync-fail-once" run_fixture_command start > "$TMP_ROOT/dev-sync-retry.output" 2>&1 \
    || fail "a root sync step that failed once was not retried"
[ ! -e "$TMP_ROOT/sync-fail-once" ] || fail "the failing root sync stub was never reached"
[ "$(grep -c 'exec /usr/local/sbin/aibox-dev-configure' "$STUB_CALLS")" -eq 2 ] \
    || fail "the root sync step was not run exactly twice after one failure"
assert_file_contains "$TMP_ROOT/dev-sync-retry.output" '重试一次' "the sync retry was not reported"

reset_stub_files
printf 'n\n' | run_fixture_command update cc > "$TMP_ROOT/dev-update-cancel.output" 2>&1 \
    || fail "cancelling a persistent machine update failed"
assert_file_contains "$TMP_ROOT/dev-update-cancel.output" '9.9.9' \
    "update did not show the available version before asking"
assert_file_contains "$STUB_CALLS" \
    'CALL machine run --name aibox-dev /usr/local/sbin/aibox-dev-tools version claude' \
    "update did not read the installed version first"
assert_file_omits "$STUB_CALLS" 'aibox-dev-tools update' \
    "update installed packages without confirmation"

reset_stub_files
printf 'y\n' | run_fixture_command update cc > "$TMP_ROOT/dev-update.output" 2>&1 \
    || fail "updating Claude in the persistent machine failed"
assert_file_contains "$STUB_CALLS" \
    'CALL machine run --name aibox-dev --root /usr/local/sbin/aibox-dev-tools update claude@9.9.9' \
    "dev update did not install the exact version it showed before asking"

# 回退:先确认有上一版并展示「当前 -> 上一版」,确认后才执行
reset_stub_files
printf 'y\n' | run_fixture_command rollback cc > "$TMP_ROOT/dev-rollback-none.output" 2>&1 \
    && fail "rollback without a saved previous version reported success"
assert_file_contains "$TMP_ROOT/dev-rollback-none.output" '没有 claude 的上一版' \
    "rollback without a saved previous version did not explain why"
assert_file_omits "$STUB_CALLS" 'aibox-dev-tools rollback' \
    "rollback ran in the machine although no previous version exists"

reset_stub_files
printf 'n\n' | STUB_DEV_TOOLS_VERSION='claude-code: 2.0.0\n  backup: 1.0.0' \
    run_fixture_command rollback cc > "$TMP_ROOT/dev-rollback-cancel.output" 2>&1 \
    || fail "cancelling a rollback failed"
assert_file_contains "$TMP_ROOT/dev-rollback-cancel.output" '从 2.0.0 换回 1.0.0' \
    "rollback did not show the current and previous versions before asking"
assert_file_omits "$STUB_CALLS" 'aibox-dev-tools rollback' \
    "rollback ran without confirmation"

reset_stub_files
printf 'y\n' | STUB_DEV_TOOLS_VERSION='claude-code: 2.0.0\n  backup: 1.0.0' \
    run_fixture_command rollback cc > "$TMP_ROOT/dev-rollback.output" 2>&1 \
    || fail "rolling back Claude in the persistent machine failed"
assert_file_contains "$STUB_CALLS" \
    'CALL machine run --name aibox-dev --root /usr/local/sbin/aibox-dev-tools rollback claude' \
    "dev rollback did not target the machine-local Claude installation"

run_fixture_command rollback > "$TMP_ROOT/dev-rollback-usage.output" 2>&1 \
    && fail "rollback without a target was accepted"
assert_file_contains "$TMP_ROOT/dev-rollback-usage.output" 'aibox rollback cc|codex' \
    "rollback without a target did not print its usage"

reset_stub_files
run_fixture_command version codex > "$TMP_ROOT/dev-version.output" 2>&1 \
    || fail "reading the persistent machine Codex version failed"
assert_file_contains "$STUB_CALLS" \
    'CALL machine run --name aibox-dev /usr/local/sbin/aibox-dev-tools version codex' \
    "dev version did not inspect the machine-local Codex installation"

reset_stub_files
run_fixture_command set memory=12G cpus=6 > "$TMP_ROOT/dev-set.output" 2>&1 \
    || fail "setting persistent machine resources failed"
assert_file_contains "$STUB_CALLS" \
    'CALL machine set --name aibox-dev memory=12G cpus=6' \
    "dev set did not forward validated machine resources"

reset_stub_files
if run_fixture_command set home-mount=none > "$TMP_ROOT/dev-set-invalid.output" 2>&1; then
    fail "dev set accepted a setting outside the aibox resource contract"
fi
assert_file_omits "$STUB_CALLS" 'CALL machine set' \
    "invalid dev set reached the container CLI"

reset_stub_files
STUB_MACHINE_LIST="aibox-dev"
STUB_MACHINE_INSPECT_FAIL=0
run_fixture_command status > "$TMP_ROOT/dev-status.output" 2>&1 \
    || fail "reading the persistent machine status failed"
assert_file_contains "$TMP_ROOT/dev-status.output" '1.6.0(已验证 1.6.0)' \
    "status did not report the Apple container version against the verified one"
assert_file_contains "$TMP_ROOT/dev-status.output" '== 长期容器 ==' \
    "dev status is missing its readable heading"
assert_file_contains "$TMP_ROOT/dev-status.output" '空闲停止   : 关闭' \
    "status did not show that idle stop is off"
assert_file_contains "$TMP_ROOT/dev-status.output" '缓存超过 49152 个文件时释放(自动,kern.maxfiles=491520)' \
    "status did not show the cache trim threshold and where it comes from"
cp "$TEST_HOME/.aibox/aibox.conf" "$TMP_ROOT/status-conf.saved"
printf 'AIBOX_DEV_IDLE_STOP="on"\nAIBOX_DEV_IDLE_IGNORE=("*/x daemon")\n' >> "$TEST_HOME/.aibox/aibox.conf"
mkdir -p "$TEST_HOME/.aibox/machine"
printf '2026-11-30 10:00:00 idle 30m, stopped (limit 30m)\n' > "$TEST_HOME/.aibox/machine/idle-stop.log"
run_fixture_command status > "$TMP_ROOT/dev-status-idle.output" 2>&1 \
    || fail "status with idle stop turned on failed"
assert_file_contains "$TMP_ROOT/dev-status-idle.output" \
    '长期容器空闲 30 分钟后自动停止;豁免 1 个后台程序;上次自动停止 2026-11-30 10:00:00' \
    "status did not show the idle stop setting and the last automatic stop"
mv "$TMP_ROOT/status-conf.saved" "$TEST_HOME/.aibox/aibox.conf"
rm -f "$TEST_HOME/.aibox/machine/idle-stop.log"
# Field extraction uses macOS plutil, which Linux runners do not have; the launcher only
# runs on macOS anyway.
if [ "$(uname -s)" = Darwin ]; then
assert_file_contains "$TMP_ROOT/dev-status.output" '运行状态   : 运行中' \
    "dev status did not translate the machine state"
assert_file_contains "$TMP_ROOT/dev-status.output" '镜像       : ai-sandbox-dev:latest' \
    "dev status did not show the machine image"
assert_file_contains "$TMP_ROOT/dev-status.output" '平台       : linux/arm64' \
    "dev status did not format the machine platform"
assert_file_contains "$TMP_ROOT/dev-status.output" 'CPU        : 6 核' \
    "dev status did not format the CPU allocation"
assert_file_contains "$TMP_ROOT/dev-status.output" '内存       : 8 GiB' \
    "dev status did not format the memory allocation"
assert_file_contains "$TMP_ROOT/dev-status.output" '系统盘     : 2.5 GiB（持久保留）' \
    "dev status did not format the persistent disk size"
assert_file_contains "$TMP_ROOT/dev-status.output" 'IP 地址    : 192.168.65.5' \
    "dev status did not show the machine IP address"
assert_file_contains "$TMP_ROOT/dev-status.output" 'Home 挂载  : 读写（宿主 Home）' \
    "dev status omitted the host home mount mode"
assert_file_contains "$TMP_ROOT/dev-status.output" '开发用户   : developer（UID 501 / GID 20）' \
    "dev status did not format the provisioned user"
assert_file_contains "$TMP_ROOT/dev-status.output" '启动时间   : 2026-08-16T15:22:50Z' \
    "dev status did not show the last start time"
fi
assert_file_omits "$TMP_ROOT/dev-status.output" '[{"cpus"' \
    "dev status leaked raw inspect JSON"
assert_file_contains "$TMP_ROOT/dev-status.output" '资源配置   : 内存 8192M / CPU 默认' \
    "status did not show the configured container resources"

reset_stub_files
STUB_MACHINE_INSPECT_FAIL=1
if run_fixture_command status > "$TMP_ROOT/dev-status-inspect-error.output" 2>&1; then
    fail "dev status treated an inspect failure as success"
fi
assert_file_contains "$TMP_ROOT/dev-status-inspect-error.output" 'machine inspect unavailable' \
    "dev status hid the machine inspect failure"
STUB_MACHINE_INSPECT_FAIL=0

reset_stub_files
STUB_MACHINE_LIST_FAIL=1
if run_fixture_command status > "$TMP_ROOT/dev-status-error.output" 2>&1; then
    fail "dev status treated a machine query failure as success"
fi
assert_file_contains "$TMP_ROOT/dev-status-error.output" 'machine service unavailable' \
    "dev status hid the machine query failure"
assert_file_omits "$TMP_ROOT/dev-status-error.output" '尚未创建' \
    "dev status misreported a query failure as a missing machine"
STUB_MACHINE_LIST_FAIL=0

reset_stub_files
run_fixture_command stop > "$TMP_ROOT/dev-stop.output" 2>&1 \
    || fail "stopping the persistent development machine failed"
assert_file_contains "$STUB_CALLS" 'CALL machine stop aibox-dev' \
    "dev stop did not target the persistent machine"
assert_file_omits "$STUB_CALLS" 'CALL machine delete' \
    "dev stop deleted persistent storage"

reset_stub_files
printf 'n\n' | run_fixture_command delete > "$TMP_ROOT/dev-delete-cancel.output" 2>&1 \
    || fail "cancelling persistent machine deletion failed"
assert_file_omits "$STUB_CALLS" 'CALL machine delete' \
    "dev delete ignored a negative confirmation"

reset_stub_files
printf 'y\n' | run_fixture_command delete > "$TMP_ROOT/dev-delete.output" 2>&1 \
    || fail "deleting the persistent development machine failed"
assert_file_contains "$STUB_CALLS" 'CALL machine delete aibox-dev' \
    "confirmed dev delete did not target the persistent machine"

reset_stub_files
STUB_MACHINE_LIST=""
STUB_IMAGE_PRESENT=0
if run_fixture_command > "$TMP_ROOT/dev-missing-image.output" 2>&1; then
    fail "dev unexpectedly launched without its machine image"
fi
assert_file_contains "$TMP_ROOT/dev-missing-image.output" 'aibox build' \
    "missing development-machine image error did not explain how to build it"
assert_file_omits "$STUB_CALLS" 'CALL machine create' \
    "dev attempted machine creation without its image"

reset_stub_files
STUB_IMAGE_PRESENT=1
run_fixture_command tmp build --no-cache > "$TMP_ROOT/build.output" 2>&1 \
    || fail "ephemeral image build command failed"
assert_file_contains "$STUB_CALLS" 'CALL build --build-arg CLAUDE_CODE_VERSION=' \
    "tmp build did not pass the CLI versions"
assert_file_contains "$STUB_CALLS" ' --no-cache -t ai-sandbox:latest .' \
    "tmp build omitted the ephemeral image or the user's arguments"
assert_file_omits "$STUB_CALLS" 'Dockerfile.dev' \
    "tmp build unexpectedly rebuilt the persistent machine image"

reset_stub_files
run_fixture_command build --no-cache > "$TMP_ROOT/dev-build.output" 2>&1 \
    || fail "image build command failed"
assert_file_contains "$STUB_CALLS" ' -t ai-sandbox:latest .' \
    "build omitted the base image"
assert_file_contains "$STUB_CALLS" \
    'CALL build --no-cache -f Dockerfile.dev --build-arg BASE_IMAGE=ai-sandbox:latest -t ai-sandbox-dev:latest .' \
    "build omitted the persistent machine image"
base_build_line="$(grep -n -m 1 ' -t ai-sandbox:latest' "$STUB_CALLS" | cut -d: -f1)"
dev_build_line="$(grep -n -m 1 'Dockerfile.dev' "$STUB_CALLS" | cut -d: -f1)"
(( base_build_line < dev_build_line )) || fail "build did not build the base image first"
STUB_IMAGE_PRESENT=1
STUB_MACHINE_LIST=""

# The persistent machine is the default now: cc starts Claude in the requested directory,
# a directory outside the mounted home is refused with a pointer to tmp, and the old
# dev/list spellings explain where the commands went.
mkdir -p "$TEST_HOME/work/proj"
STUB_MACHINE_LIST="aibox-dev"
reset_stub_files
run_fixture_command cc "$TEST_HOME/work/proj" > "$TMP_ROOT/dev-cc.output" 2>&1 \
    || fail "aibox cc in the persistent machine failed"
dev_cc_dir="$(cd -P "$TEST_HOME/work/proj" && pwd)"
assert_file_contains "$STUB_CALLS" "--workdir $dev_cc_dir /usr/local/bin/aibox-dev-shell" \
    "aibox cc did not open the requested directory"
assert_file_has_line "$STUB_ENV_COPY" 'AIBOX_DEV_LAUNCH=claude' \
    "aibox cc did not ask the machine shell to start Claude"
reset_stub_files
if run_fixture_command cc "$PROJECT" > "$TMP_ROOT/dev-cc-outside.output" 2>&1; then
    fail "aibox cc accepted a directory outside the mounted home"
fi
assert_file_contains "$TMP_ROOT/dev-cc-outside.output" 'aibox tmp cc' \
    "outside-home error did not suggest the ephemeral container"
[ ! -e "$STUB_CALLED" ] || fail "outside-home launch still reached the machine"
for removed_cmd in dev list; do
    if run_fixture_command "$removed_cmd" > "$TMP_ROOT/removed-$removed_cmd.output" 2>&1; then
        fail "aibox $removed_cmd unexpectedly succeeded"
    fi
    assert_file_contains "$TMP_ROOT/removed-$removed_cmd.output" 'aibox tmp' \
        "aibox $removed_cmd did not point at the tmp commands"
done
STUB_MACHINE_LIST=""

assert_rejected_before_container() {
    case_name="$1"
    secret_fragment="$2"
    reset_stub_files
    if run_fixture > "$TMP_ROOT/$case_name.output" 2>&1; then
        fail "$case_name config unexpectedly succeeded"
    fi
    [ ! -e "$STUB_CALLED" ] || fail "$case_name reached container before validation failed"
    assert_file_contains "$TMP_ROOT/$case_name.output" 'AIBOX_ENV_VARS' \
        "$case_name error did not identify AIBOX_ENV_VARS"
    assert_file_omits "$TMP_ROOT/$case_name.output" "$secret_fragment" \
        "$case_name error leaked the rejected value"
    if find "$RUN_TMP" -type f -name 'aibox-env.*' | grep -q .; then
        fail "$case_name left an env-file"
    fi
}

cat > "$TEST_HOME/.aibox/aibox.conf" <<'CONF'
AIBOX_ENV_VARS=(
    'BAD-NAME=invalid-name-value-must-stay-secret'
)
CONF
assert_rejected_before_container invalid-name 'invalid-name-value-must-stay-secret'

cat > "$TEST_HOME/.aibox/aibox.conf" <<'CONF'
AIBOX_ENV_VARS=(
    'AIBOX_PRIVATE=reserved-name-value-must-stay-secret'
)
CONF
assert_rejected_before_container reserved-name 'reserved-name-value-must-stay-secret'

cat > "$TEST_HOME/.aibox/aibox.conf" <<'CONF'
AIBOX_ENV_VARS=(
    $'CR_VALUE=cr-value-must-stay-secret\rsecond-line'
)
CONF
assert_rejected_before_container carriage-return 'cr-value-must-stay-secret'

cat > "$TEST_HOME/.aibox/aibox.conf" <<'CONF'
AIBOX_ENV_VARS=(
    $'LF_VALUE=lf-value-must-stay-secret\nsecond-line'
)
CONF
assert_rejected_before_container line-feed 'lf-value-must-stay-secret'

grep -qF -- '-m owner --uid-owner "$GOST_UID" -j ACCEPT' "$ROOT/network-lockdown.sh" \
    || fail "network lockdown does not isolate gost by UID"
grep -qF -- '-A AIBOX_OUTPUT -j REJECT' "$ROOT/network-lockdown.sh" \
    || fail "network lockdown is missing its fail-closed rule"
grep -qF -- '--bounding-set=-all --no-new-privs' "$ROOT/enter-shell.sh" \
    || fail "enter helper does not drop proxy-container privileges"
grep -qF -- '/run/aibox/proxy-lockdown' "$ROOT/enter-shell.sh" \
    || fail "enter helper does not distinguish proxy lockdown mode"
tail -n 1 "$ROOT/Dockerfile.update" | grep -qxF 'USER root' \
    || fail "incremental update would bypass root entrypoint initialization"
grep -qF 'ENTRYPOINT ["/sbin/init"]' "$ROOT/Dockerfile.dev" \
    || fail "development-machine image does not boot /sbin/init"
grep -qF 'systemctl restart aibox-dev-proxy.service' "$ROOT/dev-configure.sh" \
    || fail "development-machine configuration does not refresh its proxy service"
# A new session must not restart a running proxy whose upstream did not change: that cuts
# the other sessions' connections.
grep -qF 'systemctl is-active --quiet aibox-dev-proxy.service' "$ROOT/dev-configure.sh" \
    || fail "development-machine configuration restarts a running, unchanged proxy"
grep -qF 'AIBOX_PROXY_FORCE' "$ROOT/dev-configure.sh" \
    || fail "aibox start / restart can no longer force a proxy refresh"
grep -qF 'AIBOX_PROXY_REFRESH' "$ROOT/dev-configure.sh" \
    || fail "a new gost or proxy helper no longer restarts the proxy"
grep -qF 'systemctl show --property=SystemState --value' "$ROOT/dev-configure.sh" \
    || fail "development-machine configuration does not wait for systemd readiness"
grep -qF 'chmod 0711 /run/aibox' "$ROOT/dev-configure.sh" \
    || fail "development-machine proxy user cannot traverse its runtime directory"
grep -qF 'ln -snf "/usr/share/zoneinfo/$system_tz" /etc/localtime' "$ROOT/dev-configure.sh" \
    || fail "development-machine configuration does not set the system timezone"
grep -qF "printf '%s\\n' \"\$system_tz\" > /etc/timezone" "$ROOT/dev-configure.sh" \
    || fail "development-machine configuration does not persist the timezone name"
grep -qF 'http://127.0.0.1:8080' "$ROOT/dev-shell.sh" \
    || fail "development-machine shell does not export the local proxy endpoint"
head -n 1 "$ROOT/dev-shell.sh" | grep -qxF '#!/bin/bash' \
    || fail "development-machine shell still depends on a custom PATH to find bash"
# The machine user's $HOME is on the machine's own disk, so the profile must use the
# host-side ~/.aibox path the launcher records in /etc/aibox/state-dir.
grep -qF '/etc/aibox/state-dir' "$ROOT/dev-profile.sh" \
    || fail "the persistent machine profile ignores the host-side ~/.aibox path"
grep -qxF 'export CLAUDE_CONFIG_DIR="$aibox_state_dir/claude"' "$ROOT/dev-profile.sh" \
    || fail "the persistent machine does not keep Claude state in ~/.aibox"
grep -qxF 'export CODEX_HOME="$aibox_state_dir/codex"' "$ROOT/dev-profile.sh" \
    || fail "the persistent machine does not keep Codex state in ~/.aibox"
grep -qF 'exec /bin/bash -l' "$ROOT/dev-shell.sh" \
    || fail "development-machine login still depends on a custom PATH to find bash"
grep -qF '/usr/local/sbin/aibox-dev-proxy-run' "$ROOT/aibox-dev-proxy.service" \
    || fail "development-machine proxy is not managed by systemd"
grep -qF '@anthropic-ai/claude-code' "$ROOT/dev-tools.sh" \
    || fail "development-machine updater omits Claude Code"
grep -qF '@openai/codex' "$ROOT/dev-tools.sh" \
    || fail "development-machine updater omits Codex"
# 平台包下载超时会被 npm 静默跳过、只留下占位脚本:镜像构建装完必须实际运行一次 CLI
for dockerfile in Dockerfile Dockerfile.update; do
    grep -qF 'claude --version' "$ROOT/$dockerfile" \
        || fail "$dockerfile does not check that the installed Claude Code actually runs"
    grep -qF 'codex --version' "$ROOT/$dockerfile" \
        || fail "$dockerfile does not check that the installed Codex actually runs"
done

# The persistent machine releases cached virtiofs inodes (each pins a host file handle)
# only once they pass the threshold; the drop is global and costs a little speed. The
# check runs every few seconds: a walk over the Home caches thousands of inodes per
# second, and a sparse check lets it exhaust the Mac's file table in between.
grep -qF 'systemctl enable --now aibox-dev-cache-trim.service' "$ROOT/dev-configure.sh" \
    || fail "the machine configuration does not enable the cache trim service"
grep -qF 'ExecStart=/usr/local/sbin/aibox-dev-cache-trim' "$ROOT/aibox-dev-cache-trim.service" \
    || fail "the cache trim service does not run the trim script"
grep -qx 'Restart=always' "$ROOT/aibox-dev-cache-trim.service" \
    || fail "the cache trim service is not restarted when it stops"
grep -qx 'interval=2' "$ROOT/dev-cache-trim.sh" \
    || fail "the cache trim service does not check every 2 seconds"
grep -qF 'systemctl enable aibox-dev-cache-trim.service' "$ROOT/Dockerfile.dev" \
    || fail "the machine image does not enable the cache trim service"
CACHE_TRIM_SLAB="$TMP_ROOT/slabinfo"
CACHE_TRIM_DROP="$TMP_ROOT/drop_caches"
cache_trim() {
    : > "$CACHE_TRIM_DROP"
    AIBOX_SLABINFO="$CACHE_TRIM_SLAB" AIBOX_DROP_CACHES="$CACHE_TRIM_DROP" \
        /bin/bash "$ROOT/dev-cache-trim.sh" --once > "$TMP_ROOT/cache-trim.output" 2>&1
}
cat > "$CACHE_TRIM_SLAB" <<'SLAB'
slabinfo - version: 2.1
fuse_inode         24761  24768    896   18    4 : tunables    0    0    0 : slabdata   1376   1376      0
dentry             29464  29652    192   21    1 : tunables    0    0    0 : slabdata   1412   1412      0
SLAB
cache_trim || fail "cache trim failed below the threshold"
[ ! -s "$CACHE_TRIM_DROP" ] || fail "cache trim dropped caches below the threshold"
sed 's/^fuse_inode         24761/fuse_inode        124761/' "$CACHE_TRIM_SLAB" > "$CACHE_TRIM_SLAB.new"
mv "$CACHE_TRIM_SLAB.new" "$CACHE_TRIM_SLAB"
cache_trim || fail "cache trim failed above the threshold"
assert_file_has_line "$CACHE_TRIM_DROP" '2' "cache trim did not drop dentries and inodes above the threshold"
assert_file_contains "$TMP_ROOT/cache-trim.output" 'virtiofs cached inodes: 124761 ->' \
    "cache trim did not log the inode count it acted on"
grep -v '^fuse_inode' "$CACHE_TRIM_SLAB" > "$CACHE_TRIM_SLAB.new"
mv "$CACHE_TRIM_SLAB.new" "$CACHE_TRIM_SLAB"
cache_trim || fail "cache trim failed without a virtiofs mount"
[ ! -s "$CACHE_TRIM_DROP" ] || fail "cache trim dropped caches without a virtiofs mount"
# The launcher writes the threshold to /etc/aibox; the service re-reads it on every check
# and falls back to 50000 (with one warning) when the file holds something else.
CACHE_TRIM_THRESHOLD_FILE="$TMP_ROOT/cache-trim-threshold"
cache_trim_with() {
    printf '%s\n' "$1" > "$CACHE_TRIM_THRESHOLD_FILE"
    : > "$CACHE_TRIM_DROP"
    AIBOX_SLABINFO="$CACHE_TRIM_SLAB" AIBOX_DROP_CACHES="$CACHE_TRIM_DROP" \
    AIBOX_CACHE_TRIM_THRESHOLD_FILE="$CACHE_TRIM_THRESHOLD_FILE" \
        /bin/bash "$ROOT/dev-cache-trim.sh" --once > "$TMP_ROOT/cache-trim.output" 2>&1
}
cat > "$CACHE_TRIM_SLAB" <<'SLAB'
slabinfo - version: 2.1
fuse_inode         24761  24768    896   18    4 : tunables    0    0    0 : slabdata   1376   1376      0
SLAB
cache_trim_with 20000 || fail "cache trim failed with a lower threshold"
assert_file_has_line "$CACHE_TRIM_DROP" '2' "cache trim ignored a lower threshold from /etc/aibox"
assert_file_contains "$TMP_ROOT/cache-trim.output" '(threshold 20000)' "cache trim did not log the threshold it used"
cache_trim_with 30000 || fail "cache trim failed with a higher threshold"
[ ! -s "$CACHE_TRIM_DROP" ] || fail "cache trim dropped caches below a configured threshold"
cache_trim_with 'lots' || fail "cache trim failed with an invalid threshold"
[ ! -s "$CACHE_TRIM_DROP" ] || fail "cache trim did not fall back to 50000 for an invalid threshold"
assert_file_contains "$TMP_ROOT/cache-trim.output" "invalid threshold 'lots'" \
    "cache trim did not warn about an invalid threshold"

# Idle stop: the service in the machine stops it once nothing has been in use for the
# configured minutes. Sessions (parent PID 0, any user) and the user's own processes count
# as in use, except command lines on the ignore list and the user's systemd manager; other
# accounts (gost) and kernel threads do not. Fixture /proc trees stand in for the machine.
grep -qF 'systemctl enable --now aibox-dev-idle-stop.service' "$ROOT/dev-configure.sh" \
    || fail "the machine configuration does not enable the idle stop service"
grep -qF 'ExecStart=/usr/local/sbin/aibox-dev-idle-stop' "$ROOT/aibox-dev-idle-stop.service" \
    || fail "the idle stop service does not run the idle stop script"
grep -qx 'Restart=always' "$ROOT/aibox-dev-idle-stop.service" \
    || fail "the idle stop service is not restarted when it stops"
grep -qF 'aibox-dev-idle-stop.service' "$ROOT/Dockerfile.dev" \
    || fail "the machine image does not enable the idle stop service"
for dockerignore_entry in '!dev-idle-stop.sh' '!aibox-dev-idle-stop.service'; do
    grep -qxF -- "$dockerignore_entry" "$ROOT/.dockerignore" \
        || fail ".dockerignore keeps $dockerignore_entry out of the build context"
done
IDLE_FX="$TMP_ROOT/idle"
idle_proc() {
    # idle_proc <pid> <ppid> <uid> <argv...>
    local pid="$1" ppid="$2" uid="$3"
    shift 3
    mkdir -p "$IDLE_FX/proc/$pid"
    printf 'Name:\tx\nPPid:\t%s\nUid:\t%s\t%s\t%s\t%s\n' "$ppid" "$uid" "$uid" "$uid" "$uid" \
        > "$IDLE_FX/proc/$pid/status"
    if [ $# -gt 0 ]; then printf '%s\0' "$@"; fi > "$IDLE_FX/proc/$pid/cmdline"
}
idle_check() {
    AIBOX_IDLE_ETC="$IDLE_FX/etc" AIBOX_IDLE_PROC="$IDLE_FX/proc" \
        /bin/bash "$ROOT/dev-idle-stop.sh" --check
}
rm -rf "$IDLE_FX"
mkdir -p "$IDLE_FX/etc" "$IDLE_FX/state/machine"
printf '501\n' > "$IDLE_FX/etc/host-uid"
printf '%s\n' "$IDLE_FX/state" > "$IDLE_FX/etc/state-dir"
idle_proc 1 0 0 /sbin/init
idle_proc 2 0 0
idle_proc 40 1 999 /usr/local/bin/gost -L http://127.0.0.1:8080
idle_proc 41 1 0 /usr/local/sbin/aibox-dev-cache-trim
idle_proc 60 1 501 /lib/systemd/systemd --user
idle_proc 61 60 501 '(sd-pam)'
[ "$(idle_check)" = "idle" ] || fail "idle stop counted system services or the user's systemd manager as use"
idle_proc 70 1 501 /home/dev/.local/bin/fuliu daemon
case "$(idle_check)" in
    *'user process 70'*) ;;
    *) fail "idle stop ignored a background process of the user" ;;
esac
printf '%s\n' '*/fuliu daemon' > "$IDLE_FX/etc/idle-ignore"
[ "$(idle_check)" = "idle" ] || fail "idle stop did not honor its ignore list"
idle_proc 71 70 501 claude -p 'run a task'
case "$(idle_check)" in
    *'user process 71'*) ;;
    *) fail "the ignore list also exempted the children of an ignored process" ;;
esac
rm -rf "$IDLE_FX/proc/71"
idle_proc 80 0 0 /usr/local/sbin/aibox-dev-tools update claude@9.9.9
case "$(idle_check)" in
    *'session 80'*) ;;
    *) fail "idle stop ignored a root session started by container machine run" ;;
esac
rm -rf "$IDLE_FX/proc/80"

# The service loop: off while the minutes file says 0, otherwise it powers off after the
# idle time (one "minute" is one second here) and leaves a line in ~/.aibox/machine.
idle_loop() {
    AIBOX_IDLE_ETC="$IDLE_FX/etc" AIBOX_IDLE_PROC="$IDLE_FX/proc" AIBOX_IDLE_ACTIVITY="$IDLE_FX/activity" \
    AIBOX_IDLE_LOCK="$IDLE_FX/lock" AIBOX_IDLE_UNIT=1 AIBOX_IDLE_INTERVAL=0.2 \
    AIBOX_IDLE_POWEROFF="touch $IDLE_FX/poweroff" \
        /bin/bash "$ROOT/dev-idle-stop.sh" > "$IDLE_FX/loop.output" 2>&1 &
    idle_pid=$!
    sleep "$1"
    kill "$idle_pid" 2>/dev/null || true
    wait "$idle_pid" 2>/dev/null || true
}
printf '0\n' > "$IDLE_FX/etc/idle-stop-minutes"
idle_loop 1.5
[ ! -e "$IDLE_FX/poweroff" ] || fail "idle stop powered off while it was turned off"
idle_proc 90 0 501 bash -l
printf '1\n' > "$IDLE_FX/etc/idle-stop-minutes"
idle_loop 2.5
[ ! -e "$IDLE_FX/poweroff" ] || fail "idle stop powered off while a session was open"
rm -rf "$IDLE_FX/proc/90"
idle_loop 4
[ -e "$IDLE_FX/poweroff" ] || fail "idle stop did not power off an idle machine"
assert_file_contains "$IDLE_FX/state/machine/idle-stop.log" 'stopped' \
    "idle stop did not record the stop in ~/.aibox/machine/idle-stop.log"

# Execute the dev environment wrapper with an absolute command. A custom PATH
# must not prevent the trusted wrapper itself from starting.
DEV_SHELL_RESULT="$TMP_ROOT/dev-shell.result"
PATH="/container-only/bin" \
AIBOX_PROXY="socks5h://proxy.example.invalid:1080" \
AIBOX_TZ="UTC" AIBOX_LANG="C.UTF-8" \
AIBOX_DEV_CUSTOM_NAMES="TZ,HTTP_PROXY,PATH" \
TZ="Custom/Timezone" HTTP_PROXY="http://custom.example.invalid:3128" \
    /bin/bash "$ROOT/dev-shell.sh" /usr/bin/env > "$DEV_SHELL_RESULT" \
    || fail "development-machine login environment setup failed"
assert_file_has_line "$DEV_SHELL_RESULT" 'PATH=/container-only/bin' \
    "dev custom PATH was not preserved"
assert_file_has_line "$DEV_SHELL_RESULT" 'TZ=Custom/Timezone' \
    "dev automatic timezone overrode an explicit custom TZ"
assert_file_has_line "$DEV_SHELL_RESULT" 'HTTP_PROXY=http://custom.example.invalid:3128' \
    "dev automatic proxy overrode an explicit custom HTTP_PROXY"
assert_file_has_line "$DEV_SHELL_RESULT" 'HTTPS_PROXY=http://127.0.0.1:8080' \
    "dev did not fill an unspecified standard proxy variable"
assert_file_omits "$DEV_SHELL_RESULT" 'AIBOX_PROXY=' \
    "dev exposed its upstream proxy setting to the final login shell"
assert_file_omits "$DEV_SHELL_RESULT" 'AIBOX_DEV_CUSTOM_NAMES=' \
    "dev exposed its internal custom-name metadata to the final login shell"

# aibox cc in the machine: the wrapper starts the tool with the prepared environment,
# then falls back to a login shell (which exits here because stdin is empty).
DEV_LAUNCH_BIN="$TMP_ROOT/dev-launch-bin"
mkdir -p "$DEV_LAUNCH_BIN"
cat > "$DEV_LAUNCH_BIN/claude" <<'STUB'
#!/bin/sh
printf 'launched TZ=%s AIBOX_DEV_LAUNCH=%s\n' "$TZ" "${AIBOX_DEV_LAUNCH:-}" > "$DEV_LAUNCH_MARK"
exit 3
STUB
chmod +x "$DEV_LAUNCH_BIN/claude"
DEV_LAUNCH_MARK="$TMP_ROOT/dev-launch.mark"
PATH="$DEV_LAUNCH_BIN:/usr/bin:/bin" DEV_LAUNCH_MARK="$DEV_LAUNCH_MARK" \
AIBOX_TZ="UTC" AIBOX_DEV_LAUNCH="claude" \
    /bin/bash "$ROOT/dev-shell.sh" < /dev/null > "$TMP_ROOT/dev-launch.output" 2>&1 \
    || fail "the machine wrapper did not fall back to a shell after the tool exited"
assert_file_has_line "$DEV_LAUNCH_MARK" 'launched TZ=UTC AIBOX_DEV_LAUNCH=' \
    "the machine wrapper did not start Claude with the prepared environment"
if AIBOX_DEV_LAUNCH="rm" /bin/bash "$ROOT/dev-shell.sh" < /dev/null > /dev/null 2>&1; then
    fail "the machine wrapper launched an arbitrary AIBOX_DEV_LAUNCH command"
fi
# The arguments aibox cc got after -- (captured above) reach claude verbatim.
cat > "$DEV_LAUNCH_BIN/claude" <<'STUB'
#!/bin/sh
for arg in "$@"; do printf '%s\n' "$arg"; done > "$DEV_LAUNCH_MARK"
STUB
PATH="$DEV_LAUNCH_BIN:/usr/bin:/bin" DEV_LAUNCH_MARK="$DEV_LAUNCH_MARK" \
AIBOX_DEV_LAUNCH="claude" AIBOX_DEV_LAUNCH_ARGS="$dev_launch_args" \
    /bin/bash "$ROOT/dev-shell.sh" < /dev/null > "$TMP_ROOT/dev-launch-args.output" 2>&1 \
    || fail "the machine wrapper failed to launch claude with arguments"
printf '%s\n' --resume 'a b' '你好 "x"' "it's" > "$TMP_ROOT/dev-launch-args.expected"
cmp -s "$TMP_ROOT/dev-launch-args.expected" "$DEV_LAUNCH_MARK" \
    || fail "aibox cc -- arguments did not reach claude verbatim"

# The user env file is imported by the unprivileged command wrapper, not by root startup.
ENTRYPOINT_HOME="$TMP_ROOT/entrypoint-home"
ENTRYPOINT_RESULT="$TMP_ROOT/entrypoint-user-env.result"
BASH_ENV_MARKER="$TMP_ROOT/bash-env.marker"
BASH_ENV_HOOK="$TMP_ROOT/bash-env-hook"
DELAYED_ENV_FILE="$TMP_ROOT/delayed-user-env"
mkdir -p "$ENTRYPOINT_HOME"
cat > "$BASH_ENV_HOOK" <<'HOOK'
printf '%s\n' "user-phase" > "$BASH_ENV_MARKER"
HOOK
cat > "$DELAYED_ENV_FILE" <<ENVFILE
DELAYED_VALUE=alpha beta gamma
HOME=/container-only/home
BASH_ENV=$BASH_ENV_HOOK
ENVFILE
export ENTRYPOINT_RESULT BASH_ENV_MARKER
AIBOX_USER_ENV_FILE="$DELAYED_ENV_FILE" \
AIBOX_NETWORK_SHOWN=test \
HOME="$ENTRYPOINT_HOME" \
AIBOX_PROXY="" AIBOX_TZ="" AIBOX_LANG="" AIBOX_PROJECT="" \
    "$ROOT/user-exec.sh" bash -c \
        'printf "%s\n%s\n" "$DELAYED_VALUE" "$HOME" > "$ENTRYPOINT_RESULT"' \
        > "$TMP_ROOT/entrypoint.output" 2>&1 \
    || fail "unprivileged user environment import failed"
cat > "$TMP_ROOT/expected-entrypoint.result" <<'EXPECTED'
alpha beta gamma
/container-only/home
EXPECTED
cmp -s "$TMP_ROOT/expected-entrypoint.result" "$ENTRYPOINT_RESULT" \
    || fail "user environment was not preserved after privilege drop"
[ -f "$BASH_ENV_MARKER" ] || fail "BASH_ENV did not reach the final user command"

# ---------------------------------------------------------------------------
# Clipboard image bridge
# ---------------------------------------------------------------------------
# The guest-side xclip shim is baked into the image; ai-box only has to make the
# host-side bridge directory reachable and tell the shim where it landed. The two
# run modes differ: aibox dev already mounts the whole host home at a matching
# path, while an ephemeral container mounts only the project directory and needs
# an extra read-only mount.

cat > "$TEST_HOME/.aibox/aibox.conf" <<'CONF'
AIBOX_PROXY=""
AIBOX_TZ="UTC"
AIBOX_LANG="C.UTF-8"
AIBOX_ENV_VARS=()
CONF

# ---- v0.2.0: user data lives in ~/.aibox; the program directory stays read-only ----
STATE="$TEST_HOME/.aibox"

# aibox refuses to run outside macOS or as root: there $HOME is not the Mac user's home and
# the state directory would land on a container disk or in root's home.
reset_stub_files
if PATH="$STUB_BIN:$ORIGINAL_PATH" STUB_UNAME=Linux HOME="$TEST_HOME" "$FIXTURE/ai-box" tmp list \
    > "$TMP_ROOT/linux-guard.output" 2>&1; then
    fail "aibox ran on a non-macOS system"
fi
assert_file_contains "$TMP_ROOT/linux-guard.output" 'macOS' "the non-macOS refusal did not explain itself"
[ ! -e "$STUB_CALLED" ] || fail "the non-macOS refusal still reached the container CLI"
PATH="$STUB_BIN:$ORIGINAL_PATH" STUB_UNAME=Linux "$FIXTURE/ai-box" --version > /dev/null \
    || fail "aibox --version must work everywhere"

# The old layout (config and gost in the program directory) moves into ~/.aibox once. The config
# leaves a link behind so habits keep working. The Gradle cache is no longer used and stays put;
# aibox setup offers to delete it.
mv "$STATE/aibox.conf" "$TMP_ROOT/state-conf.saved"
printf 'AIBOX_TZ="UTC"\n' > "$FIXTURE/aibox.conf"
mkdir -p "$FIXTURE/third_party" "$FIXTURE/cache/gradle/caches"
printf 'fake-gost\n' > "$FIXTURE/third_party/gost"
printf 'cached\n' > "$FIXTURE/cache/gradle/caches/entry"
reset_stub_files
run_fixture_command status > "$TMP_ROOT/relocate.output" 2>&1 || fail "relocating the old layout failed"
assert_file_contains "$TMP_ROOT/relocate.output" '已把' "relocation did not report what it moved"
assert_file_has_line "$STATE/aibox.conf" 'AIBOX_TZ="UTC"' "aibox.conf was not moved into ~/.aibox"
[ -L "$FIXTURE/aibox.conf" ] && [ "$(readlink "$FIXTURE/aibox.conf")" = "$STATE/aibox.conf" ] \
    || fail "the old aibox.conf location does not link to the new one"
[ "$(file_mode_of "$STATE/aibox.conf")" = "600" ] || fail "the moved aibox.conf is not mode 600"
assert_file_has_line "$STATE/third_party/gost" 'fake-gost' "third_party/gost was not moved"
[ ! -e "$FIXTURE/third_party/gost" ] || fail "third_party/gost was left in the program directory"
[ ! -e "$STATE/cache" ] || fail "the unused Gradle cache was moved into ~/.aibox"
assert_file_has_line "$FIXTURE/cache/gradle/caches/entry" 'cached' "the old Gradle cache was touched"
rm -rf "$FIXTURE/cache"
run_fixture_command status > "$TMP_ROOT/relocate-again.output" 2>&1 || fail "a second run failed"
assert_file_omits "$TMP_ROOT/relocate-again.output" '已把' "relocation ran twice"
# A stale copy left in the old place is pointed out instead of silently ignored.
printf 'stale-gost\n' > "$FIXTURE/third_party/gost"
run_fixture_command status > "$TMP_ROOT/relocate-stale.output" 2>&1 || fail "status with a stale asset failed"
assert_file_contains "$TMP_ROOT/relocate-stale.output" 'third_party/gost 已不再使用' \
    "a stale third_party file in the program directory was ignored silently"
assert_file_has_line "$STATE/third_party/gost" 'fake-gost' "a stale asset overwrote the active one"
rm -f "$FIXTURE/third_party/gost"
rm -f "$FIXTURE/aibox.conf"
mv "$TMP_ROOT/state-conf.saved" "$STATE/aibox.conf"

# Builds use a staged context: program files from the .dockerignore allowlist plus gost
# from ~/.aibox; nothing else from either directory (the old JDK / Maven archives included).
printf 'local-secret\n' > "$FIXTURE/not-in-allowlist.txt"
printf 'old-jdk\n' > "$STATE/third_party/jdk8.tar.gz"
reset_stub_files
run_fixture_command tmp build > "$TMP_ROOT/stage-build.output" 2>&1 || fail "staged build failed"
for staged in ./Dockerfile ./entrypoint.sh ./.dockerignore ./third_party/gost ./clipboard-bridge/xclip-shim.sh; do
    assert_file_has_line "$STUB_BUILD_CONTEXT" "$staged" "the build context is missing $staged"
done
assert_file_omits "$STUB_BUILD_CONTEXT" 'not-in-allowlist.txt' "the build context leaked a non-allowlisted file"
assert_file_omits "$STUB_BUILD_CONTEXT" 'aibox.conf' "the build context leaked aibox.conf"
assert_file_omits "$STUB_BUILD_CONTEXT" 'jdk8.tar.gz' "the build context still picks up the old JDK archive"
rm -f "$STATE/third_party/jdk8.tar.gz"
if find "$RUN_TMP" -maxdepth 1 -name 'aibox-build.*' | grep -q .; then
    fail "the staged build context was not cleaned up"
fi
rm -f "$FIXTURE/not-in-allowlist.txt"

# aibox tmp update records upgrades in ~/.aibox/versions.env instead of editing the Dockerfile;
# builds pass the newer version, and the Dockerfile default wins once it is newer.
cp "$FIXTURE/Dockerfile" "$TMP_ROOT/Dockerfile.before"
reset_stub_files
printf 'y\n' | run_fixture_command tmp update cc > "$TMP_ROOT/tmp-update.output" 2>&1 \
    || fail "aibox tmp update failed"
cmp -s "$TMP_ROOT/Dockerfile.before" "$FIXTURE/Dockerfile" || fail "aibox tmp update edited the Dockerfile"
assert_file_has_line "$STATE/versions.env" 'CLAUDE_CODE_VERSION=9.9.9' "the upgraded version was not recorded"
assert_file_contains "$STUB_CALLS" 'NPM_SPECS=@anthropic-ai/claude-code@9.9.9' \
    "the incremental update did not install the recorded version"
run_fixture_command tmp version > "$TMP_ROOT/tmp-version.output" 2>&1 || fail "aibox tmp version failed"
assert_file_contains "$TMP_ROOT/tmp-version.output" 'claude-code: 9.9.9' "tmp version ignored versions.env"
reset_stub_files
run_fixture_command tmp build > "$TMP_ROOT/pinned-build.output" 2>&1 || fail "pinned build failed"
assert_file_contains "$STUB_CALLS" '--build-arg CLAUDE_CODE_VERSION=9.9.9' "the build ignored versions.env"
printf 'CLAUDE_CODE_VERSION=0.0.1\n' > "$STATE/versions.env"
reset_stub_files
run_fixture_command tmp build > "$TMP_ROOT/older-pin-build.output" 2>&1 || fail "build with an older pin failed"
default_claude="$(sed -n 's/^ARG CLAUDE_CODE_VERSION=//p' "$FIXTURE/Dockerfile")"
assert_file_contains "$STUB_CALLS" "--build-arg CLAUDE_CODE_VERSION=$default_claude" \
    "an older local version overrode a newer Dockerfile default"
rm -f "$STATE/versions.env"
# The user's own --build-arg comes after the recorded versions, so it wins.
reset_stub_files
run_fixture_command tmp build --build-arg CLAUDE_CODE_VERSION=1.2.3 > "$TMP_ROOT/user-arg-build.output" 2>&1 \
    || fail "build with a user --build-arg failed"
assert_file_contains "$STUB_CALLS" '--build-arg CLAUDE_CODE_VERSION=1.2.3 -t ai-sandbox:latest .' \
    "a user --build-arg was not passed last"

# A git checkout whose only local Dockerfile change is the CLI version lines (left by the old
# aibox tmp update) gets them moved into versions.env and the Dockerfile restored.
if command -v git >/dev/null 2>&1; then
    git -C "$FIXTURE" init -q
    git -C "$FIXTURE" -c user.email=t@example.invalid -c user.name=t add Dockerfile
    git -C "$FIXTURE" -c user.email=t@example.invalid -c user.name=t commit -q -m base
    sed 's/^ARG CODEX_VERSION=.*/ARG CODEX_VERSION=8.8.8/' "$FIXTURE/Dockerfile" > "$TMP_ROOT/Dockerfile.pinned"
    cp "$TMP_ROOT/Dockerfile.pinned" "$FIXTURE/Dockerfile"
    run_fixture_command status > "$TMP_ROOT/pin-relocate.output" 2>&1 || fail "relocating Dockerfile pins failed"
    assert_file_has_line "$STATE/versions.env" 'CODEX_VERSION=8.8.8' "the old Dockerfile pin was not kept"
    git -C "$FIXTURE" diff --quiet -- Dockerfile || fail "the Dockerfile was not restored"
    # Other local Dockerfile edits belong to the user and stay untouched.
    rm -f "$STATE/versions.env"
    printf '# my change\n' >> "$FIXTURE/Dockerfile"
    run_fixture_command status > "$TMP_ROOT/pin-keep.output" 2>&1 || fail "status with a custom Dockerfile failed"
    [ ! -f "$STATE/versions.env" ] || fail "a user's own Dockerfile edits were treated as version pins"
    grep -qxF '# my change' "$FIXTURE/Dockerfile" || fail "a user's own Dockerfile edits were reverted"
    git -C "$FIXTURE" checkout -q -- Dockerfile
    rm -rf "$FIXTURE/.git"
fi

# The persistent container syncs helpers from ~/.aibox/machine, so the program directory may
# live anywhere (outside the home in a Homebrew install).
reset_stub_files
STUB_MACHINE_LIST="aibox-dev"
run_fixture_command start > "$TMP_ROOT/stage-machine.output" 2>&1 || fail "start with staged helpers failed"
for helper in dev-profile.sh dev-shell.sh dev-configure.sh dev-proxy-run.sh dev-tools.sh dev-cache-trim.sh \
              dev-idle-stop.sh aibox-dev-proxy.service aibox-dev-cache-trim.service aibox-dev-idle-stop.service; do
    cmp -s "$FIXTURE/$helper" "$STATE/machine/$helper" || fail "$helper was not staged for the machine"
done
[ -f "$STATE/machine/idle-ignore" ] || fail "the idle stop ignore list was not staged for the machine"
# Unchanged helpers are left alone: replacing them (a new inode) makes the machine's virtiofs
# report the staged file as missing for a while, and rewriting them in place lets a session
# starting at the same moment read a half-written file.
staged_inodes() { ls -i "$STATE/machine/dev-shell.sh" "$STATE/machine/idle-ignore"; }
staged_inodes > "$TMP_ROOT/stage-inodes.before"
touch -t 200001010000 "$STATE/machine/dev-shell.sh"
reset_stub_files
run_fixture_command start > "$TMP_ROOT/stage-machine-again.output" 2>&1 || fail "a second start with staged helpers failed"
staged_inodes > "$TMP_ROOT/stage-inodes.after"
cmp -s "$TMP_ROOT/stage-inodes.before" "$TMP_ROOT/stage-inodes.after" \
    || fail "staging replaced unchanged helper files"
[ -z "$(find "$STATE/machine/dev-shell.sh" -newer "$TMP_ROOT/stage-inodes.before")" ] \
    || fail "staging rewrote an unchanged helper file"
grep -qF 'mv -f "$3.aibox-new" "$3"' "$FIXTURE/ai-box" \
    || fail "the root step can leave a helper missing when its source cannot be read"
assert_file_contains "$STUB_CALLS" '/usr/local/sbin/aibox-dev-idle-stop' \
    "the root step does not install the idle stop script"
assert_file_contains "$STUB_CALLS" 'try-restart aibox-dev-idle-stop.service' \
    "the root step does not restart the running idle stop service after an update"
cmp -s "$FIXTURE/computer-use/aibox-mac-mcp" "$STATE/machine/aibox-mac-mcp" \
    || fail "the aibox cu relay was not staged for the machine"
assert_file_contains "$STUB_CALLS" '/usr/local/bin/aibox-mac-mcp' \
    "the root step does not install the aibox cu relay"
assert_file_contains "$STUB_CALLS" '/usr/local/sbin/aibox-dev-cache-trim' \
    "the root step does not install the cache trim script"
assert_file_contains "$STUB_CALLS" 'try-restart aibox-dev-cache-trim.service' \
    "the root step does not restart the running cache trim service after an update"
assert_file_contains "$STUB_ENV_LOG" "AIBOX_STAGE=$STATE/machine" "the root step did not get the staging directory"
assert_file_contains "$STUB_CALLS" '$stage/dev-shell.sh' "the root step does not sync from the staging directory"
assert_file_contains "$STUB_CALLS" '/third_party/gost' "the root step does not sync gost from ~/.aibox"
STUB_MACHINE_LIST=""

CLIP_BRIDGE="$TEST_HOME/.clipboard-bridge"
rm -rf "$CLIP_BRIDGE"

# Without the host-side watcher installed nothing is mounted and no variable is
# injected, so the shim falls back to reporting an empty clipboard.
reset_stub_files
run_fixture > "$TMP_ROOT/clip-absent.output" 2>&1 || fail "launch without a clipboard bridge failed"
assert_file_omits "$STUB_ARGS" 'clipboard-bridge' \
    "a clipboard bridge mount appeared without the host-side directory"
assert_file_omits "$STUB_ARGS" 'CLIP_BRIDGE_DIR' \
    "CLIP_BRIDGE_DIR was injected without the host-side directory"

# With the directory present the ephemeral container gets a read-only mount at a
# fixed path plus the matching variable.
mkdir -p "$CLIP_BRIDGE"
reset_stub_files
run_fixture > "$TMP_ROOT/clip-present.output" 2>&1 || fail "launch with a clipboard bridge failed"
assert_arg_pair -v "$CLIP_BRIDGE:/run/aibox/clipboard-bridge:ro"
assert_arg_pair -e 'CLIP_BRIDGE_DIR=/run/aibox/clipboard-bridge'

# When the project directory is the home directory itself, the bridge is already
# inside the project mount. Mounting the same host path twice trips the silent
# empty-mount problem, so the launcher must reuse the existing mount instead.
reset_stub_files
run_fixture_command tmp "$TEST_HOME" > "$TMP_ROOT/clip-nested.output" 2>&1 \
    || fail "launch with the home directory as the project failed"
assert_file_omits "$STUB_ARGS" '/run/aibox/clipboard-bridge' \
    "the bridge was mounted twice when the project directory already contained it"
clip_nested_project="$(basename "$TEST_HOME")"
assert_arg_pair -e "CLIP_BRIDGE_DIR=/workspace/$clip_nested_project/.clipboard-bridge"

# The persistent development machine mounts the host home at a matching path, so
# the value travels through its env-file unchanged.
reset_stub_files
STUB_MACHINE_LIST="aibox-dev"
run_fixture_command > "$TMP_ROOT/clip-dev.output" 2>&1 \
    || fail "persistent development-machine launch with a clipboard bridge failed"
assert_file_contains "$STUB_ENV_COPY" "CLIP_BRIDGE_DIR=$CLIP_BRIDGE" \
    "the clipboard bridge path was omitted from the dev env-file"
STUB_MACHINE_LIST=""

# aibox clip only accepts the four documented actions.
if run_fixture_command clip bogus > "$TMP_ROOT/clip-bogus.output" 2>&1; then
    fail "aibox clip accepted an unknown action"
fi
assert_file_contains "$TMP_ROOT/clip-bogus.output" 'install|uninstall|status|restart' \
    "aibox clip did not print its usage line for an unknown action"

# ---- Mac app control (aibox cu) ----
# The relay snapshot is always mounted into temporary containers (old images lack it); without
# the gateway's client files nothing else is injected and the relay answers "unavailable".
CU_STATE="$STATE/cu"
rm -rf "$CU_STATE"
reset_stub_files
run_fixture > "$TMP_ROOT/cu-absent.output" 2>&1 || fail "launch without aibox cu failed"
grep -q ':/usr/local/bin/aibox-mac-mcp:ro$' "$STUB_ARGS" \
    || fail "the aibox cu relay snapshot was not mounted into the temporary container"
assert_file_omits "$STUB_ARGS" 'AIBOX_CU_' "aibox cu variables were injected without the gateway installed"

# With the gateway installed the endpoint travels as a value, the token only by name: its value
# comes from the launcher's environment and never appears in container's argv.
mkdir -p "$CU_STATE/client"
printf 'smoke-cu-token-must-not-leak\n' > "$CU_STATE/client/token"
printf '192.168.64.1:47123\n' > "$CU_STATE/client/endpoint"
reset_stub_files
run_fixture > "$TMP_ROOT/cu-present.output" 2>&1 || fail "launch with aibox cu failed"
assert_arg_pair -e 'AIBOX_CU_TOKEN'
assert_arg_pair -e 'AIBOX_CU_ENDPOINT=192.168.64.1:47123'
assert_file_omits "$STUB_ARGS" 'smoke-cu-token-must-not-leak' "the aibox cu token leaked into container's argv"
assert_file_has_line "$STUB_HOST_ENV" 'AIBOX_CU_TOKEN=smoke-cu-token-must-not-leak' \
    "the aibox cu token was not exported to container run"

# After aibox cu off the launcher stops handing out the endpoint.
: > "$CU_STATE/disabled"
reset_stub_files
run_fixture > "$TMP_ROOT/cu-disabled.output" 2>&1 || fail "launch with aibox cu disabled failed"
assert_file_omits "$STUB_ARGS" 'AIBOX_CU_ENDPOINT' "the endpoint was injected while aibox cu was off"
rm -rf "$CU_STATE"

# In proxy mode the entrypoint opens the firewall for exactly the gateway endpoint.
assert_file_contains "$ROOT/entrypoint.sh" '-I AIBOX_OUTPUT 1 -d "${BASH_REMATCH[1]}" -p tcp --dport "${BASH_REMATCH[2]}" -j ACCEPT' \
    "the entrypoint does not open the firewall for the aibox cu gateway"

# aibox cu rejects unknown actions with its usage line, and refuses a bad port.
if run_fixture_command cu bogus > "$TMP_ROOT/cu-bogus.output" 2>&1; then
    fail "aibox cu accepted an unknown action"
fi
assert_file_contains "$TMP_ROOT/cu-bogus.output" 'aibox cu [install|status' \
    "aibox cu did not print its usage line for an unknown action"
if AIBOX_CU_PORT=99999 run_fixture_command cu status > "$TMP_ROOT/cu-port.output" 2>&1; then
    fail "aibox cu accepted an out-of-range port"
fi
assert_file_contains "$TMP_ROOT/cu-port.output" 'AIBOX_CU_PORT' "aibox cu did not explain the bad port"

# The gateway's launch agent template renders into a valid plist with every placeholder filled.
cu_plist="$TMP_ROOT/cu-gateway.plist"
sed -e 's|__PYTHON__|/usr/bin/python3|g' -e 's|__GATEWAY__|/opt/aibox/computer-use/gateway.py|g' \
    -e 's|__STATE__|/Users/u/.aibox/cu|g' -e 's|__BIND__|192.168.64.1|g' -e 's|__PORT__|47123|g' \
    -e 's|__APP__|/Applications/CuaDriver.app|g' -e 's|__LOGDIR__|/Users/u/Library/Logs/aibox-cu|g' \
    "$ROOT/computer-use/com.aibox.cu-gateway.plist" > "$cu_plist"
assert_file_omits "$cu_plist" '__' "the aibox cu launch agent template left a placeholder"
if command -v plutil >/dev/null 2>&1; then
    plutil -lint "$cu_plist" >/dev/null || fail "the aibox cu launch agent is not a valid plist"
elif command -v python3 >/dev/null 2>&1; then
    python3 -c 'import plistlib,sys; plistlib.load(open(sys.argv[1],"rb"))' "$cu_plist" \
        || fail "the aibox cu launch agent is not a valid plist"
fi

# The launch agent must name the interpreter that matches the watcher it points
# at, otherwise osascript compiles JavaScript as AppleScript and the agent dies.
clip_plist_render() {
    sed -e "s|__SCRIPT__|$1|g" -e "s|__LANG__|$2|g" -e "s|__LOGDIR__|/tmp|g" \
        "$ROOT/clipboard-bridge/com.local.clipbridge.plist"
}
clip_plist_render '/x/clipbridge.js' 'JavaScript' > "$TMP_ROOT/clip-plist-jxa.xml"
assert_file_has_line "$TMP_ROOT/clip-plist-jxa.xml" '		<string>JavaScript</string>' \
    "the launch agent did not select the JavaScript interpreter"
assert_file_has_line "$TMP_ROOT/clip-plist-jxa.xml" '		<string>/x/clipbridge.js</string>' \
    "the launch agent did not point at the watcher script"
assert_file_omits "$TMP_ROOT/clip-plist-jxa.xml" '__' \
    "the launch agent template left an unreplaced placeholder"
if command -v plutil >/dev/null 2>&1; then
    plutil -lint "$TMP_ROOT/clip-plist-jxa.xml" >/dev/null \
        || fail "the rendered launch agent is not a valid property list"
fi

# Restarting has to re-render the launch agent. A bare `launchctl kickstart`
# restarts the job definition that is already loaded, so a changed watcher path
# or interpreter would be ignored and the old implementation would keep running.
# The installer refuses to execute off macOS, so assert on its source instead.
clip_installer_src="$ROOT/clipboard-bridge/install-host.sh"
assert_file_contains "$clip_installer_src" 'restart)   do_restart ;;' \
    "aibox clip restart is no longer routed through do_restart"
awk '/^do_restart\(\) \{/,/^\}$/' "$clip_installer_src" > "$TMP_ROOT/clip-restart.sh"
assert_file_contains "$TMP_ROOT/clip-restart.sh" 'do_install' \
    "aibox clip restart does not re-render the launch agent"
assert_file_omits "$TMP_ROOT/clip-restart.sh" 'kickstart' \
    "aibox clip restart fell back to kickstart, which keeps the stale job definition"

# launchctl bootout returns before launchd has finished unloading. Bootstrapping
# into that window fails with "Bootstrap failed: 5: Input/output error" and leaves
# the watcher unloaded, so the installer has to wait for the old job to disappear.
awk '/^do_install\(\) \{/,/^\}$/' "$clip_installer_src" > "$TMP_ROOT/clip-install.sh"
assert_file_contains "$TMP_ROOT/clip-install.sh" 'while launchctl print' \
    "the installer no longer waits for the old launch agent to unload"
assert_file_contains "$TMP_ROOT/clip-install.sh" 'until launchctl bootstrap' \
    "the installer no longer retries bootstrap"

# The status screen reports derived facts in aligned fields. Dumping raw
# `launchctl print` / `ls -l` output back into it is the regression to avoid.
awk '/^do_status\(\) \{/,/^\}$/' "$clip_installer_src" > "$TMP_ROOT/clip-status.sh"
assert_file_contains "$TMP_ROOT/clip-status.sh" 'clip_field' \
    "aibox clip status stopped using aligned fields"
assert_file_omits "$TMP_ROOT/clip-status.sh" 'ls -l' \
    "aibox clip status went back to dumping a raw directory listing"
for clip_state in '未启用' '已安装但未加载' '没有心跳' '心跳已停'; do
    assert_file_contains "$TMP_ROOT/clip-status.sh" "$clip_state" \
        "aibox clip status no longer reports the '$clip_state' state"
done

# The watcher must collapse a multi-step clipboard write into a single capture.
if command -v node >/dev/null 2>&1; then
    assert_file_contains "$ROOT/clipboard-bridge/clipbridge.js" 'SETTLE_MAX_ROUNDS' \
        "the watcher lost its clipboard-settling debounce"
fi

# Both status commands surface the bridge, so a broken host-side watcher is
# visible without having to remember a separate command.
rm -rf "$CLIP_BRIDGE"
reset_stub_files
run_fixture_command status > "$TMP_ROOT/clip-status-off.output" 2>&1 \
    || fail "aibox status failed without a clipboard bridge"
assert_file_contains "$TMP_ROOT/clip-status-off.output" '剪贴板贴图' \
    "aibox status did not report the clipboard bridge"
assert_file_contains "$TMP_ROOT/clip-status-off.output" '未启用' \
    "aibox status did not report an uninstalled clipboard bridge"

mkdir -p "$CLIP_BRIDGE"
: > "$CLIP_BRIDGE/alive"
reset_stub_files
run_fixture_command status > "$TMP_ROOT/clip-status-on.output" 2>&1 \
    || fail "aibox status failed with a clipboard bridge"
assert_file_contains "$TMP_ROOT/clip-status-on.output" '已启用' \
    "aibox status did not report a running clipboard bridge"

# A watcher that stopped updating its heartbeat must read as broken, not as
# working, otherwise Ctrl+V silently pastes whatever was copied hours ago.
touch -t 197001010000 "$CLIP_BRIDGE/alive" 2>/dev/null \
    || touch -d '1970-01-01 00:00' "$CLIP_BRIDGE/alive"
reset_stub_files
run_fixture_command status > "$TMP_ROOT/clip-status-stale.output" 2>&1 \
    || fail "aibox status failed with a stale clipboard bridge"
assert_file_contains "$TMP_ROOT/clip-status-stale.output" '异常' \
    "aibox status did not flag a stale clipboard-bridge heartbeat"
: > "$CLIP_BRIDGE/alive"

reset_stub_files
STUB_MACHINE_LIST="aibox-dev"
run_fixture_command status > "$TMP_ROOT/clip-dev-status.output" 2>&1 \
    || fail "aibox dev status failed"
assert_file_contains "$TMP_ROOT/clip-dev-status.output" '剪贴板贴图' \
    "aibox dev status did not report the clipboard bridge"
STUB_MACHINE_LIST=""

# The shim must speak exactly the two commands Claude Code issues, and must stop
# serving a stale image once the host-side watcher stops updating its heartbeat.
CLIP_SHIM="$ROOT/clipboard-bridge/xclip-shim.sh"
CLIP_TEST_DIR="$TMP_ROOT/clip-shim"
mkdir -p "$CLIP_TEST_DIR"
printf '\211PNG\r\n\032\n fake png payload' > "$CLIP_TEST_DIR/clipboard.png"
printf 'image/png' > "$CLIP_TEST_DIR/targets"
: > "$CLIP_TEST_DIR/alive"

CLIP_BRIDGE_DIR="$CLIP_TEST_DIR" "$CLIP_SHIM" -selection clipboard -t TARGETS -o \
    | grep -qE 'image/(png|jpeg|jpg|gif|webp|bmp)' \
    || fail "the xclip shim did not advertise an available image"
CLIP_BRIDGE_DIR="$CLIP_TEST_DIR" "$CLIP_SHIM" -selection clipboard -t image/png -o \
    > "$CLIP_TEST_DIR/pasted.png" \
    || fail "the xclip shim did not emit the image"
cmp -s "$CLIP_TEST_DIR/clipboard.png" "$CLIP_TEST_DIR/pasted.png" \
    || fail "the xclip shim emitted altered image bytes"

# One image must be delivered once. Claude Code re-runs the shim on every Ctrl+V,
# and an impatient double-press would otherwise attach the same screenshot twice.
CLIP_STATE_DIR="$TMP_ROOT/clip-shim-state"
rm -rf "$CLIP_STATE_DIR"
clip_shim() {
    CLIP_BRIDGE_DIR="$CLIP_TEST_DIR" CLIP_BRIDGE_STATE="$CLIP_STATE_DIR" "$CLIP_SHIM" "$@"
}
clip_shim -selection clipboard -t image/png -o > /dev/null \
    || fail "the xclip shim did not deliver the image once"
if clip_shim -selection clipboard -t TARGETS -o | grep -qE 'image/'; then
    fail "the xclip shim re-offered an image it had already delivered"
fi
if clip_shim -selection clipboard -t image/png -o > /dev/null 2>&1; then
    fail "the xclip shim delivered the same image twice"
fi

# Copying again rewrites the file, so a fresh capture must become available even
# when the picture is identical.
sleep 1
printf '\211PNG\r\n\032\n fake png payload' > "$CLIP_TEST_DIR/clipboard.png"
clip_shim -selection clipboard -t TARGETS -o | grep -qE 'image/' \
    || fail "the xclip shim did not re-offer a freshly captured image"

# The bridge directory is mounted read-only for ephemeral containers, so the
# consumed marker has to live in container-local state, not next to the image.
chmod 500 "$CLIP_TEST_DIR"
rm -rf "$CLIP_STATE_DIR"
clip_shim -selection clipboard -t image/png -o > /dev/null \
    || fail "the xclip shim failed against a read-only bridge directory"
if clip_shim -selection clipboard -t TARGETS -o | grep -qE 'image/'; then
    fail "one-shot delivery stopped working against a read-only bridge directory"
fi
chmod 700 "$CLIP_TEST_DIR"

# Opting out restores plain clipboard semantics.
CLIP_BRIDGE_ONESHOT=0 clip_shim -selection clipboard -t TARGETS -o | grep -qE 'image/' \
    || fail "CLIP_BRIDGE_ONESHOT=0 did not restore repeatable pastes"
rm -rf "$CLIP_STATE_DIR"

# Clipboard text must never be mirrored, so text requests always fail.
if CLIP_BRIDGE_DIR="$CLIP_TEST_DIR" "$CLIP_SHIM" -selection clipboard -t text/plain -o \
    > /dev/null 2>&1; then
    fail "the xclip shim served clipboard text"
fi

# A missing image marker means the clipboard holds something else.
rm -f "$CLIP_TEST_DIR/targets"
if CLIP_BRIDGE_DIR="$CLIP_TEST_DIR" "$CLIP_SHIM" -selection clipboard -t TARGETS -o \
    | grep -qE 'image/'; then
    fail "the xclip shim advertised an image without its marker"
fi

# A stale heartbeat means the host-side watcher died; serving its last image would
# paste something the user copied long ago.
printf 'image/png' > "$CLIP_TEST_DIR/targets"
CLIP_STALE_REF="$TMP_ROOT/clip-stale-ref"
: > "$CLIP_STALE_REF"
CLIP_BRIDGE_STALE=0 CLIP_BRIDGE_DIR="$CLIP_TEST_DIR" sh -c '
    sleep 1
    if "$1" -selection clipboard -t TARGETS -o | grep -qE "image/"; then
        exit 1
    fi
' sh "$CLIP_SHIM" || fail "the xclip shim served an image after the heartbeat went stale"

# ---- Setup wizard ----
# The wizard runs against its own clean checkout and HOME. uname/sw_vers/id/launchctl are
# stubbed so the macOS-only flow also runs on Linux CI; curl fails so nothing touches the network.
SETUP_FIXTURE="$TMP_ROOT/setup-repo"
SETUP_HOME="$TMP_ROOT/setup-home"
SETUP_BIN="$TMP_ROOT/setup-bin"
mkdir -p "$SETUP_FIXTURE" "$SETUP_HOME" "$SETUP_BIN"
cp "$ROOT/ai-box" "$ROOT/aibox-ui.sh" "$ROOT/setup.sh" "$ROOT/aibox.conf.example" "$ROOT/ai-box-completion.sh" \
    "$ROOT/Dockerfile" "$ROOT/entrypoint.sh" "$SETUP_FIXTURE/"
chmod +x "$SETUP_FIXTURE/ai-box" "$SETUP_FIXTURE/setup.sh"
# The wizard records physical paths; on macOS the temp directory sits behind the /var symlink.
SETUP_FIXTURE_REAL="$(cd -P "$SETUP_FIXTURE" && pwd)"

cat > "$SETUP_BIN/uname" <<'STUB'
#!/bin/sh
case "${1:-}" in
    -m) echo arm64 ;;
    *)  echo Darwin ;;
esac
STUB
cat > "$SETUP_BIN/sw_vers" <<'STUB'
#!/bin/sh
echo 26.0
STUB
cat > "$SETUP_BIN/id" <<'STUB'
#!/bin/sh
echo 501
STUB
cat > "$SETUP_BIN/launchctl" <<'STUB'
#!/bin/sh
exit 1
STUB
# A 16G / 8-core Mac, so the resource limits in the wizard are deterministic.
cat > "$SETUP_BIN/sysctl" <<'STUB'
#!/bin/sh
case "${2:-}" in
    hw.memsize) echo 17179869184 ;;
    hw.ncpu) echo 8 ;;
    hw.optional.arm64) echo 1 ;;
    *) exit 1 ;;
esac
STUB
# The proxy probe gets a canned API response when SETUP_CURL_CODE is set; the proxy config
# curl reads from stdin is saved so the test can check which URL scheme was used.
cat > "$SETUP_BIN/curl" <<'STUB'
#!/bin/sh
out=""
probe=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) out="$2"; shift ;;
        https://api.anthropic.com/*) probe=1 ;;
    esac
    shift
done
if [ "$probe" -eq 1 ] && [ -n "${SETUP_CURL_CODE:-}" ]; then
    cat > "$SETUP_CURL_STDIN"
    printf '%s' "${SETUP_CURL_BODY:-}" > "$out"
    printf '\n%s' "$SETUP_CURL_CODE"
    exit 0
fi
echo "curl: network is disabled in smoke tests" >&2
exit 7
STUB
chmod +x "$SETUP_BIN"/*

run_setup() (
    export HOME="$SETUP_HOME"
    export SHELL=/bin/zsh
    export LANG=en_US.UTF-8
    export NO_COLOR=1
    export TMPDIR="$RUN_TMP"
    export PATH="$SETUP_BIN:$HOST_STUB_PATH"
    export STUB_ARGS STUB_CALLED STUB_ENV_COPY STUB_ENV_PATH STUB_ENV_MODE STUB_HOST_ENV
    export STUB_CALLS STUB_ENV_LOG STUB_LS_RUNNING STUB_LS_ALL STUB_MACHINE_LIST STUB_MACHINE_LIST_FAIL STUB_IMAGE_PRESENT
    export STUB_MACHINE_INSPECT_JSON STUB_MACHINE_INSPECT_FAIL STUB_DEV_SYSTEMD_FAIL STUB_MACHINE_HOME STUB_MACHINE_BUSY STUB_CONTAINER_VERSION STUB_BUILD_CONTEXT STUB_MAXFILES
    export SETUP_CURL_CODE SETUP_CURL_BODY SETUP_CURL_STDIN
    unset AIBOX_PROXY AIBOX_TZ AIBOX_LANG AIBOX_MEMORY AIBOX_CPUS
    unset FIXED_SOCKS_HOST FIXED_SOCKS_PORT FIXED_SOCKS_USER FIXED_SOCKS_PASS
    "$SETUP_FIXTURE/setup.sh" "$@"
)

# Prints the sourced config values one per line, exactly as ai-box would read them.
setup_conf_values() (
    set +u
    AIBOX_ENV_VARS=()
    AIBOX_DEV_IDLE_IGNORE=()
    . "$SETUP_HOME/.aibox/aibox.conf"
    printf 'PROXY=%s\n' "$AIBOX_PROXY"
    printf 'TZ=%s\n' "$AIBOX_TZ"
    printf 'LANG=%s\n' "$AIBOX_LANG"
    printf 'MEMORY=%s\n' "$AIBOX_MEMORY"
    printf 'CPUS=%s\n' "$AIBOX_CPUS"
    printf 'IDLE=%s\n' "$AIBOX_DEV_IDLE_STOP"
    printf 'TRIM=%s\n' "$AIBOX_CACHE_TRIM_THRESHOLD"
    for setup_entry in "${AIBOX_DEV_IDLE_IGNORE[@]}"; do
        printf 'IGNORE=%s\n' "$setup_entry"
    done
    for setup_entry in "${AIBOX_ENV_VARS[@]}"; do
        printf 'ENV=%s\n' "$setup_entry"
    done
)

STUB_LS_RUNNING=""
STUB_IMAGE_PRESENT=1
STUB_MACHINE_LIST=""
STUB_MACHINE_HOME=""
SETUP_CURL_CODE=""
SETUP_CURL_BODY=""
SETUP_CURL_STDIN="$TMP_ROOT/setup-curl.stdin"
reset_stub_files

# --check reports what is missing and changes nothing.
if run_setup --check < /dev/null > "$TMP_ROOT/setup-check.output" 2>&1; then
    fail "setup --check passed before the aibox command was installed"
fi
assert_file_contains "$TMP_ROOT/setup-check.output" '还没有安装 aibox 命令' \
    "setup --check did not report the missing aibox command"
[ ! -e "$SETUP_HOME/.local/bin/aibox" ] || fail "setup --check created the aibox link"
[ ! -e "$SETUP_HOME/.zshrc" ] || fail "setup --check modified the shell profile"
[ ! -e "$SETUP_HOME/.aibox/aibox.conf" ] || fail "setup --check created aibox.conf"

# A full first run. Answers follow the prompt order; outside a terminal the menus take their
# item numbers. Time zone, language, memory and CPU go through the manual-entry item, where
# invalid entries prove re-prompting (including memory / CPU above what the Mac has),
# the localhost proxy is rewritten to the container gateway, and the secret keeps quotes,
# a dollar sign and a backslash verbatim.
SETUP_PROXY_INPUT='socks5h://us%40er:pa'"'"'ss$word"x@127.0.0.1:1080/'
SETUP_PROXY_EXPECTED='socks5h://us%40er:pa'"'"'ss$word"x@192.168.64.1:1080'
SETUP_KEY_INPUT='  sk-ant-'"'"'quote$HOME"x \back  '
SETUP_KEY_EXPECTED='sk-ant-'"'"'quote$HOME"x \back'
printf '%s\n' \
    '' 'y' 'y' \
    'y' \
    '2' "$SETUP_PROXY_INPUT" 'y' 'n' 'y' \
    '11' 'bad zone' 'UTC' \
    '7' 'xx_XX.UTF-8' 'zh_CN.UTF-8' \
    '5' '8GB' '32G' '12g' \
    '6' 'x' '16' '4' \
    'y' \
    '2' "$SETUP_KEY_INPUT" 'ftp://nope' '' '' \
    'y' \
    'n' 'n' \
    | SETUP_CURL_CODE=401 \
      SETUP_CURL_BODY='{"type":"error","error":{"type":"authentication_error","message":"x-api-key header is required"}}' \
      run_setup > "$TMP_ROOT/setup-first.output" 2>&1 && setup_status=0 || setup_status=$?
[ "$setup_status" -eq 1 ] \
    || fail "first setup run should end with gost pending (status $setup_status)"
assert_file_contains "$TMP_ROOT/setup-first.output" 'third_party/gost' \
    "setup did not list the missing gost as pending"
[ -L "$SETUP_HOME/.local/bin/aibox" ] || fail "setup did not create the aibox link"
[ "$(readlink "$SETUP_HOME/.local/bin/aibox")" = "$SETUP_FIXTURE_REAL/ai-box" ] \
    || fail "aibox link does not point at the checkout"
assert_file_has_line "$SETUP_HOME/.zshrc" 'export PATH="$HOME/.local/bin:$PATH"' \
    "setup did not add ~/.local/bin to PATH"
assert_file_has_line "$SETUP_HOME/.zshrc" "source '$SETUP_FIXTURE_REAL/ai-box-completion.sh'" \
    "setup did not enable completion"
[ "$(file_mode_of "$SETUP_HOME/.aibox/aibox.conf")" = "600" ] || fail "aibox.conf is not mode 600"
bash -n "$SETUP_HOME/.aibox/aibox.conf" || fail "generated aibox.conf has a syntax error"
printf '%s\n' \
    "PROXY=$SETUP_PROXY_EXPECTED" 'TZ=UTC' 'LANG=zh_CN.UTF-8' 'MEMORY=12G' 'CPUS=4' 'IDLE=30' 'TRIM=' \
    "ENV=ANTHROPIC_API_KEY=$SETUP_KEY_EXPECTED" > "$TMP_ROOT/setup-first.expected"
setup_conf_values > "$TMP_ROOT/setup-first.actual" || fail "generated aibox.conf cannot be sourced"
cmp -s "$TMP_ROOT/setup-first.expected" "$TMP_ROOT/setup-first.actual" \
    || fail "generated aibox.conf does not round-trip the answers"
if grep -rq 'sk-ant-' "$TMP_ROOT/setup-first.output"; then
    fail "setup echoed the API key"
fi
assert_file_contains "$TMP_ROOT/setup-first.output" '已接通 Claude API' \
    "the proxy probe did not accept the Claude API's own 401"
assert_file_contains "$SETUP_CURL_STDIN" 'proxy = "socks5h://us%40er:' \
    "the proxy probe did not pass the proxy to curl through stdin"
assert_file_contains "$TMP_ROOT/setup-first.output" '超过了本机内存' \
    "setup accepted more memory than the Mac has"
assert_file_contains "$TMP_ROOT/setup-first.output" '超过了本机的 8 核' \
    "setup accepted more CPUs than the Mac has"

# ai-box itself must accept the generated file and forward the key through the env-file.
reset_stub_files
(
    export HOME="$SETUP_HOME" PATH="$HOST_STUB_PATH" TMPDIR="$RUN_TMP"
    export STUB_ARGS STUB_CALLED STUB_ENV_COPY STUB_ENV_PATH STUB_ENV_MODE STUB_HOST_ENV
    export STUB_CALLS STUB_ENV_LOG STUB_LS_RUNNING STUB_LS_ALL STUB_MACHINE_LIST STUB_MACHINE_LIST_FAIL STUB_IMAGE_PRESENT
    export STUB_MACHINE_INSPECT_JSON STUB_MACHINE_INSPECT_FAIL STUB_DEV_SYSTEMD_FAIL STUB_MACHINE_HOME STUB_MACHINE_BUSY STUB_CONTAINER_VERSION STUB_BUILD_CONTEXT STUB_MAXFILES
    unset AIBOX_PROXY AIBOX_TZ AIBOX_LANG AIBOX_MEMORY AIBOX_CPUS
    "$SETUP_FIXTURE/ai-box" tmp "$PROJECT"
) > "$TMP_ROOT/setup-launch.output" 2>&1 || fail "ai-box rejected the generated aibox.conf"
assert_file_has_line "$STUB_ENV_COPY" "ANTHROPIC_API_KEY=$SETUP_KEY_EXPECTED" \
    "generated API key did not reach the env-file verbatim"
assert_arg_pair --cap-add CAP_NET_ADMIN
assert_arg_pair --memory 12G
assert_arg_pair --cpus 4

# A second run skips finished steps and must not duplicate profile lines or touch the config.
cp -p "$SETUP_HOME/.aibox/aibox.conf" "$TMP_ROOT/setup-conf.before"
printf '%s\n' '' 'n' 'n' 'n' \
    | run_setup > "$TMP_ROOT/setup-second.output" 2>&1 && setup_status=0 || setup_status=$?
[ "$setup_status" -eq 1 ] || fail "second setup run should still report gost (status $setup_status)"
[ "$(grep -cxF 'export PATH="$HOME/.local/bin:$PATH"' "$SETUP_HOME/.zshrc")" -eq 1 ] \
    || fail "setup duplicated the PATH line"
[ "$(grep -cxF "source '$SETUP_FIXTURE_REAL/ai-box-completion.sh'" "$SETUP_HOME/.zshrc")" -eq 1 ] \
    || fail "setup duplicated the completion line"
cmp -s "$TMP_ROOT/setup-conf.before" "$SETUP_HOME/.aibox/aibox.conf" \
    || fail "declining to modify the config still changed it"
if ls "$SETUP_HOME/.aibox"/aibox.conf.bak.* >/dev/null 2>&1; then
    fail "declining to modify the config created a backup"
fi

# Reconfiguring keeps current values by default, preserves unrelated AIBOX_ENV_VARS
# entries, tightens loose permissions and backs up the previous file.
# The persistent machine already exists, so the changed memory is offered to it via aibox set.
reset_stub_files
STUB_MACHINE_LIST="aibox-dev"
printf '%s\n' "AIBOX_ENV_VARS+=('CUSTOM_KEEP=kept value')" >> "$SETUP_HOME/.aibox/aibox.conf"
# Settings the wizard does not ask about must survive a rewrite.
printf '%s\n' 'AIBOX_CACHE_TRIM_THRESHOLD="12345"' "AIBOX_DEV_IDLE_IGNORE+=('*/keep me --daemon')" \
    >> "$SETUP_HOME/.aibox/aibox.conf"
chmod 644 "$SETUP_HOME/.aibox/aibox.conf"
# The proxy changes to plain socks5://; the probe must still let the proxy resolve names
# (as gost does in the container) and must not count a 404 from elsewhere as connected.
SETUP_PROXY_SOCKS5='socks5://user2:pw2@proxy.example.invalid:443'
printf '%s\n' \
    'y' 'y' \
    '' '2' "$SETUP_PROXY_SOCKS5" 'n' 'y' \
    '' \
    '' \
    '4' '' \
    '' \
    '' '' 'https://relay.example.invalid/api' '' \
    '' \
    'y' \
    'n' 'n' \
    | SETUP_CURL_CODE=404 SETUP_CURL_BODY='Not Found' \
      run_setup > "$TMP_ROOT/setup-third.output" 2>&1 && setup_status=0 || setup_status=$?
[ "$setup_status" -eq 1 ] || fail "third setup run should still report gost (status $setup_status)"
printf '%s\n' \
    "PROXY=$SETUP_PROXY_SOCKS5" 'TZ=UTC' 'LANG=zh_CN.UTF-8' 'MEMORY=16G' 'CPUS=4' 'IDLE=30' 'TRIM=12345' \
    'IGNORE=*/keep me --daemon' \
    'ENV=CUSTOM_KEEP=kept value' \
    "ENV=ANTHROPIC_API_KEY=$SETUP_KEY_EXPECTED" \
    'ENV=ANTHROPIC_BASE_URL=https://relay.example.invalid/api' > "$TMP_ROOT/setup-third.expected"
setup_conf_values > "$TMP_ROOT/setup-third.actual" || fail "reconfigured aibox.conf cannot be sourced"
cmp -s "$TMP_ROOT/setup-third.expected" "$TMP_ROOT/setup-third.actual" \
    || fail "reconfiguring did not keep existing values and unrelated entries"
[ "$(file_mode_of "$SETUP_HOME/.aibox/aibox.conf")" = "600" ] || fail "reconfigured aibox.conf is not mode 600"
setup_backup="$(ls "$SETUP_HOME/.aibox"/aibox.conf.bak.* 2>/dev/null | head -n 1)"
[ -n "$setup_backup" ] || fail "reconfiguring did not back up the previous config"
[ "$(file_mode_of "$setup_backup")" = "600" ] || fail "config backup is not mode 600"
grep -qF 'CUSTOM_KEEP' "$setup_backup" || fail "config backup does not hold the previous content"
assert_file_contains "$SETUP_CURL_STDIN" 'proxy = "socks5h://user2:pw2@proxy.example.invalid:443"' \
    "the proxy probe resolved names locally for a socks5:// proxy"
assert_file_contains "$TMP_ROOT/setup-third.output" '不是 Claude API 的预期结果(HTTP 404)' \
    "the proxy probe counted a non-Claude 404 as connected"
if grep -q '已接通 Claude API' "$TMP_ROOT/setup-third.output"; then
    fail "the proxy probe reported a 404 as connected"
fi
assert_file_contains "$STUB_CALLS" 'CALL machine set --name aibox-dev memory=16G cpus=4' \
    "changed resources were not synced to the existing persistent machine"
STUB_MACHINE_LIST=""

# Switching to direct mode and account login drops the proxy and the managed keys,
# keeps unrelated entries, and leaves nothing pending.
printf '%s\n' \
    'y' \
    '1' \
    '1' \
    '1' \
    '1' '1' \
    'n' \
    '1' '' \
    'y' \
    'n' 'n' \
    | run_setup > "$TMP_ROOT/setup-fourth.output" 2>&1 \
    || fail "setup should be complete after switching to direct mode"
printf '%s\n' 'PROXY=' 'TZ=' 'LANG=' 'MEMORY=' 'CPUS=' 'IDLE=' 'TRIM=12345' 'IGNORE=*/keep me --daemon' \
    'ENV=CUSTOM_KEEP=kept value' > "$TMP_ROOT/setup-fourth.expected"
setup_conf_values > "$TMP_ROOT/setup-fourth.actual" || fail "direct-mode aibox.conf cannot be sourced"
cmp -s "$TMP_ROOT/setup-fourth.expected" "$TMP_ROOT/setup-fourth.actual" \
    || fail "switching to account login did not drop only the managed keys"

run_setup --check < /dev/null > "$TMP_ROOT/setup-final-check.output" 2>&1 \
    || fail "setup --check still reports pending items after a complete setup"

# The wizard compares Apple container with the minimum and the verified versions.
STUB_CONTAINER_VERSION="0.9.0"
if run_setup --check < /dev/null > "$TMP_ROOT/setup-old-container.output" 2>&1; then
    fail "setup --check accepted an Apple container below the minimum version"
fi
assert_file_contains "$TMP_ROOT/setup-old-container.output" 'update-container.sh -v 1.6.0' \
    "setup did not explain how to upgrade an old Apple container"
STUB_CONTAINER_VERSION="9.9.9"
run_setup --check < /dev/null > "$TMP_ROOT/setup-new-container.output" 2>&1 \
    || fail "a newer, unverified Apple container must only warn"
assert_file_contains "$TMP_ROOT/setup-new-container.output" '尚未经过验证' \
    "setup did not flag an unverified newer Apple container"
STUB_CONTAINER_VERSION="1.6.0"

# ---- Homebrew layout: <prefix>/Cellar/aibox/<version>/libexec, linked via opt/ and bin/ ----
BREW="$TMP_ROOT/brew"
BREW_LIBEXEC="$BREW/Cellar/aibox/9.9.9/libexec"
mkdir -p "$BREW_LIBEXEC" "$BREW/bin" "$BREW/Cellar/aibox/9.9.9/bin"
cp -R "$SETUP_FIXTURE/." "$BREW_LIBEXEC/"
cp "$ROOT/.dockerignore" "$ROOT/Dockerfile.update" "$ROOT/network-lockdown.sh" "$ROOT/user-exec.sh" \
    "$ROOT/enter-shell.sh" "$ROOT/dev-profile.sh" "$ROOT/dev-shell.sh" "$ROOT/dev-configure.sh" \
    "$ROOT/dev-proxy-run.sh" "$ROOT/dev-tools.sh" "$ROOT/dev-cache-trim.sh" "$ROOT/aibox-dev-proxy.service" \
    "$ROOT/aibox-dev-cache-trim.service" "$BREW_LIBEXEC/"
cp -R "$ROOT/clipboard-bridge" "$BREW_LIBEXEC/clipboard-bridge"
rm -rf "$BREW_LIBEXEC/creds" "$BREW_LIBEXEC/cache"
ln -s ../libexec/ai-box "$BREW/Cellar/aibox/9.9.9/bin/aibox"
ln -s ../Cellar/aibox/9.9.9/bin/aibox "$BREW/bin/aibox"
ln -s ../Cellar/aibox/9.9.9 "$BREW/opt/aibox" 2>/dev/null || { mkdir -p "$BREW/opt"; ln -s ../Cellar/aibox/9.9.9 "$BREW/opt/aibox"; }

PATH="$STUB_BIN:$ORIGINAL_PATH" "$BREW/bin/aibox" --version | grep -q '(Homebrew)' \
    || fail "aibox --version did not recognize a Homebrew install"

# The wizard on a Homebrew install: the old ~/.local/bin/aibox link from the git clone shadows
# the brew one, and the completion line still points at the clone. Both get fixed; the old
# completion line is commented out, not deleted.
[ -L "$SETUP_HOME/.local/bin/aibox" ] || fail "test setup: the clone link from earlier cases is missing"
printf '%s\n' 'y' 'y' 'n' 'n' 'n' | (
    export HOME="$SETUP_HOME" SHELL=/bin/zsh LANG=en_US.UTF-8 NO_COLOR=1 TMPDIR="$RUN_TMP"
    export PATH="$SETUP_HOME/.local/bin:$BREW/bin:$SETUP_BIN:$HOST_STUB_PATH"
    export STUB_ARGS STUB_CALLED STUB_ENV_COPY STUB_ENV_PATH STUB_ENV_MODE STUB_HOST_ENV
    export STUB_CALLS STUB_ENV_LOG STUB_LS_RUNNING STUB_LS_ALL STUB_MACHINE_LIST STUB_MACHINE_LIST_FAIL STUB_IMAGE_PRESENT
    export STUB_MACHINE_INSPECT_JSON STUB_MACHINE_INSPECT_FAIL STUB_DEV_SYSTEMD_FAIL STUB_MACHINE_HOME STUB_MACHINE_BUSY STUB_CONTAINER_VERSION STUB_BUILD_CONTEXT STUB_MAXFILES
    unset AIBOX_PROXY AIBOX_TZ AIBOX_LANG AIBOX_MEMORY AIBOX_CPUS
    "$BREW_LIBEXEC/setup.sh"
) > "$TMP_ROOT/setup-brew.output" 2>&1 || { cat "$TMP_ROOT/setup-brew.output" >&2; fail "the wizard on a Homebrew install reported pending steps"; }
assert_file_contains "$TMP_ROOT/setup-brew.output" '通过 Homebrew 安装' "the wizard did not detect Homebrew"
[ ! -e "$SETUP_HOME/.local/bin/aibox" ] || fail "the shadowing clone link was not removed"
BREW_REAL="$(cd -P "$BREW" && pwd)"
assert_file_has_line "$SETUP_HOME/.zshrc" "source '$BREW_REAL/opt/aibox/libexec/ai-box-completion.sh'" \
    "completion was not switched to the stable opt path"
grep -qF "# (aibox setup 已停用) source '$SETUP_FIXTURE_REAL/ai-box-completion.sh'" "$SETUP_HOME/.zshrc" \
    || fail "the old completion line was not kept as a comment"
[ "$(grep -c '^[^#]*ai-box-completion.sh' "$SETUP_HOME/.zshrc")" -eq 1 ] \
    || fail "more than one active completion line remains"

# A read-only program directory still works: config, builds and launches only write to ~/.aibox.
chmod -R a-w "$BREW_LIBEXEC"
reset_stub_files
(
    export HOME="$TEST_HOME" PATH="$HOST_STUB_PATH" TMPDIR="$RUN_TMP"
    export STUB_ARGS STUB_CALLED STUB_ENV_COPY STUB_ENV_PATH STUB_ENV_MODE STUB_HOST_ENV
    export STUB_CALLS STUB_ENV_LOG STUB_LS_RUNNING STUB_LS_ALL STUB_MACHINE_LIST STUB_MACHINE_LIST_FAIL STUB_IMAGE_PRESENT
    export STUB_MACHINE_INSPECT_JSON STUB_MACHINE_INSPECT_FAIL STUB_DEV_SYSTEMD_FAIL STUB_MACHINE_HOME STUB_MACHINE_BUSY STUB_CONTAINER_VERSION STUB_BUILD_CONTEXT STUB_MAXFILES
    unset AIBOX_PROXY AIBOX_TZ AIBOX_LANG AIBOX_MEMORY AIBOX_CPUS
    "$BREW/bin/aibox" tmp build && "$BREW/bin/aibox" tmp version && "$BREW/bin/aibox" tmp "$PROJECT"
) > "$TMP_ROOT/brew-readonly.output" 2>&1 || { chmod -R u+w "$BREW_LIBEXEC"; fail "a read-only Homebrew install failed to build or launch"; }
chmod -R u+w "$BREW_LIBEXEC"
assert_file_contains "$STUB_CALLS" 'CALL run --rm -it' "the read-only install did not launch a temporary container"

# Legacy login state that has not been migrated yet shows up as a pending step.
mv "$SETUP_HOME/.aibox/.migrated" "$TMP_ROOT/setup-migrated.saved"
mkdir -p "$SETUP_FIXTURE/creds/claude"
printf 'legacy\n' > "$SETUP_FIXTURE/creds/claude/CLAUDE.md"
if run_setup --check < /dev/null > "$TMP_ROOT/setup-legacy-check.output" 2>&1; then
    fail "setup --check ignored unmigrated legacy state"
fi
assert_file_contains "$TMP_ROOT/setup-legacy-check.output" 'aibox migrate' \
    "setup --check did not point at aibox migrate"
rm -rf "$SETUP_FIXTURE/creds"
mv "$TMP_ROOT/setup-migrated.saved" "$SETUP_HOME/.aibox/.migrated"

echo "smoke tests passed"
