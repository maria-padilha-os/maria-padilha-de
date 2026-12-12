#!/usr/bin/env bash
# Run every contract test the project has. One entry point for CI and for the
# "did I break the desktop?" question before a commit.

set -uo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
suites=(
    "$root/tests/run.sh"
    "$root/tests/theme/run.sh"
    "$root/tests/weather/run.sh"
    "$root/tests/updates/run.sh"
    "$root/tests/dashboard/run.sh"
    "$root/tests/accessibility/run.sh"
    "$root/tests/clipboard/run.sh"
    "$root/tests/media/run.sh"
    "$root/tests/calculator/run.sh"
    "$root/tests/translator/run.sh"
    "$root/tests/extensions/run.sh"
    "$root/tests/filemanager/run.sh"
    "$root/tests/nexus/run.sh"
    "$root/tests/screens/run.sh"
    "$root/tests/power/run.sh"
    "$root/tests/localization/run.sh"
    "$root/tests/ai/run.sh"
    "$root/tests/chat/run.sh"
    "$root/tests/chat/ui.sh"
    "$root/tests/greeter/run.sh"
    "$root/tests/voice/run.sh"
    "$root/tests/performance/run.sh"
)
for extra in "$root"/tests/cli/*.sh; do
    [ -f "$extra" ] && suites+=("$extra")
done

failed=()
for suite in "${suites[@]}"; do
    name=${suite#"$root"/}
    printf '\n== %s\n' "$name"
    if ! "$suite"; then
        failed+=("$name")
    fi
done

printf '\n'
if [ ${#failed[@]} -eq 0 ]; then
    printf 'all suites passed\n'
    exit 0
fi
printf 'failed: %s\n' "${failed[*]}"
exit 1
