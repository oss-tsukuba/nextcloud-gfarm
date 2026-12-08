#!/bin/bash
#
# Static checks for shell scripts (syntax check and shellcheck).
# PHP syntax is checked by .github/workflows/lint.yml (php -l on
# several PHP versions).
#
# usage: test/lint.sh
#
# environment variables:
#   SHELLCHECK: shellcheck command
#     (default: shellcheck if installed, otherwise the
#      koalaman/shellcheck Docker image)
#   SHELLCHECK_SEVERITY: minimum severity to report (default: warning)

set -eu

cd "$(dirname "$0")/.."

SHELLCHECK_IMAGE=koalaman/shellcheck:v0.12.0
SHELLCHECK_SEVERITY=${SHELLCHECK_SEVERITY:-warning}

# shell scripts: *.sh and files with a sh/bash shebang (no symlinks)
list_shell_scripts()
{
    git ls-files -z | while IFS= read -r -d '' f; do
        [ -f "$f" ] && [ ! -L "$f" ] || continue
        case "$f" in
        *.sh) echo "$f" ;;
        *) head -n 1 "$f" | grep -qE '^#! ?/bin/(ba)?sh' && echo "$f" ;;
        esac
    done || :
}

mapfile -t FILES < <(list_shell_scripts)
echo "shell scripts: ${#FILES[@]}"

status=0

echo "### syntax check (bash -n / sh -n)"
for f in "${FILES[@]}"; do
    if head -n 1 "$f" | grep -qE '^#! ?/bin/sh'; then
        sh -n "$f" || { echo "FAIL: $f"; status=1; }
    else
        bash -n "$f" || { echo "FAIL: $f"; status=1; }
    fi
done

echo "### shellcheck (severity: ${SHELLCHECK_SEVERITY})"
if [ -n "${SHELLCHECK:-}" ]; then
    read -r -a SC <<< "$SHELLCHECK"
elif command -v shellcheck > /dev/null 2>&1; then
    SC=(shellcheck)
else
    SC=(docker run --rm -v "$PWD:/mnt:ro" -w /mnt "$SHELLCHECK_IMAGE")
fi
"${SC[@]}" --version | grep '^version:'
"${SC[@]}" -S "$SHELLCHECK_SEVERITY" -f gcc "${FILES[@]}" || status=1

if [ $status -eq 0 ]; then
    echo "### result: OK"
else
    echo "### result: FAIL"
fi
exit $status
