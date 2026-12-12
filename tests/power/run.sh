#!/usr/bin/env bash
# Charge threshold contract. Unprivileged: a fake sysfs tree is used, the real
# /sys is only ever read, and no threshold is applied, no sudo, no systemctl.

set -uo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
helper="$root/bin/padilha-charge-thresholds"
config="$root/share/power.conf"

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/padilha-power-test.XXXXXX")
trap 'rm -rf -- "$tmp"' EXIT

# Fake sysfs with the same shape as this laptop: BAT1 exposes only the end
# threshold, AC is mains.
make_fixture() {
    local base=$1
    mkdir -p "$base/class/power_supply/BAT0" "$base/class/power_supply/AC"
    printf 'Battery\n' >"$base/class/power_supply/BAT0/type"
    printf '1\n' >"$base/class/power_supply/BAT0/present"
    printf '100\n' >"$base/class/power_supply/BAT0/charge_control_end_threshold"
    printf 'Mains\n' >"$base/class/power_supply/AC/type"
}

echo "syntax"
if sh -n "$helper"; then ok "helper parses"; else bad "helper parses"; fi
if sh -n "$root/session/systemd/system-sleep/padilha-power"; then
    ok "sleep hook parses"
else
    bad "sleep hook parses"
fi
if [ -x "$helper" ]; then ok "helper is executable"; else bad "helper is executable"; fi
if [ -s "$config" ]; then ok "policy file is present"; else bad "policy file is present"; fi

echo "dry run writes nothing"
fx="$tmp/sys1"
make_fixture "$fx"
out=$("$helper" --dry-run --sysfs "$fx" --config "$config" 2>&1)
status=$?
if [ $status -eq 0 ]; then ok "dry run exits 0"; else bad "dry run exits 0" "$out"; fi
if [ "$(cat "$fx/class/power_supply/BAT0/charge_control_end_threshold")" = "100" ]; then
    ok "dry run leaves the threshold alone"
else
    bad "dry run leaves the threshold alone"
fi
case "$out" in
    *"would set"*) ok "dry run reports the planned value" ;;
    *) bad "dry run reports the planned value" "$out" ;;
esac
case "$out" in
    *80*) ok "dry run plans the configured 80" ;;
    *) bad "dry run plans the configured 80" "$out" ;;
esac

echo "backdrop is ignored"
if ! out=$("$helper" --dry-run --sysfs "$fx" --config "$config" 2>&1) || [ -n "$(printf '%s' "$out" | grep -i 'AC')" ]; then
    # AC has no threshold attribute, so it must not appear as a write target.
    bad "mains supply is skipped"
else
    ok "mains supply is skipped"
fi

echo "hardware without the attribute is a no-op"
fx2="$tmp/sys2"
mkdir -p "$fx2/class/power_supply/BAT1"
printf 'Battery\n' >"$fx2/class/power_supply/BAT1/type"
printf '1\n' >"$fx2/class/power_supply/BAT1/present"
out=$("$helper" --dry-run --sysfs "$fx2" --config "$config" 2>&1)
status=$?
if [ $status -eq 0 ]; then ok "unsupported hardware exits 0"; else bad "unsupported hardware exits 0" "$out"; fi
case "$out" in
    *"no standard charge threshold"*) ok "unsupported hardware says so" ;;
    *) bad "unsupported hardware says so" "$out" ;;
esac

echo "no battery at all"
fx3="$tmp/sys3"
mkdir -p "$fx3/class/power_supply/AC"
printf 'Mains\n' >"$fx3/class/power_supply/AC/type"
if out=$("$helper" --dry-run --sysfs "$fx3" --config "$config" 2>&1); then
    ok "a desktop with no battery is not an error"
else
    bad "a desktop with no battery is not an error" "$out"
fi

echo "apply without root is refused"
fx4="$tmp/sys4"
make_fixture "$fx4"
if [ "$(id -u)" -ne 0 ]; then
    out=$("$helper" --apply --sysfs "$fx4" --config "$config" 2>&1)
    status=$?
    if [ $status -ne 0 ]; then ok "--apply refuses without root"; else bad "--apply refuses without root"; fi
    case "$out" in
        *root*) ok "refusal names root" ;;
        *) bad "refusal names root" "$out" ;;
    esac
    if [ "$(cat "$fx4/class/power_supply/BAT0/charge_control_end_threshold")" = "100" ]; then
        ok "refused apply writes nothing"
    else
        bad "refused apply writes nothing"
    fi
else
    ok "--apply refuses without root (skipped: running as root)"
fi

echo "invalid policy is rejected"
for bad_end in abc 0 101; do
    cfg="$tmp/policy-$bad_end.conf"
    sed "s/^PADILHA_CHARGE_THRESHOLD_END=.*/PADILHA_CHARGE_THRESHOLD_END=\"$bad_end\"/" "$config" >"$cfg"
    if "$helper" --dry-run --sysfs "$fx" --config "$cfg" >/dev/null 2>&1; then
        bad "rejects end=$bad_end"
    else
        ok "rejects end=$bad_end"
    fi
done

echo "mode off touches nothing"
cfg="$tmp/policy-off.conf"
sed 's/^PADILHA_CHARGE_THRESHOLD_MODE=.*/PADILHA_CHARGE_THRESHOLD_MODE="off"/' "$config" >"$cfg"
if out=$("$helper" --dry-run --sysfs "$fx" --config "$cfg" 2>&1); then
    case "$out" in
        *"mode is off"*) ok "mode off exits cleanly" ;;
        *) bad "mode off exits cleanly" "$out" ;;
    esac
else
    bad "mode off exits cleanly" "$out"
fi

echo "shape of the shipped policy"
if grep -q '^PADILHA_CHARGE_THRESHOLD_END="80"' "$config"; then
    ok "shipped policy stops at 80"
else
    bad "shipped policy stops at 80"
fi
if grep -q 'apply-if-supported' "$config"; then
    ok "shipped policy applies only what the kernel exposes"
else
    bad "shipped policy applies only what the kernel exposes"
fi

echo "unit and hook contract"
unit="$root/session/systemd/system/padilha-charge-thresholds.service"
hook="$root/session/systemd/system-sleep/padilha-power"
if [ -s "$unit" ]; then ok "system unit is present"; else bad "system unit is present"; fi
if grep -q 'Type=oneshot' "$unit"; then ok "unit is oneshot, not a daemon"; else bad "unit is oneshot, not a daemon"; fi
if grep -q 'WantedBy=multi-user.target' "$unit"; then ok "unit installs into multi-user"; else bad "unit installs into multi-user"; fi
if ! grep -qE '^(Restart|ExecReload)=' "$unit"; then ok "unit has no restart loop"; else bad "unit has no restart loop"; fi
if [ -s "$hook" ]; then ok "sleep hook is present"; else bad "sleep hook is present"; fi
if grep -q 'post)' "$hook"; then ok "hook re-applies after resume"; else bad "hook re-applies after resume"; fi
if ! grep -q 'systemctl\|sudo' "$helper"; then ok "helper never shells out to sudo/systemctl"; else bad "helper never shells out to sudo/systemctl"; fi
if grep -q 'refusing to write an unexpected sysfs path\|Only charge_control' "$helper"; then
    ok "helper documents the narrow write surface"
else
    bad "helper documents the narrow write surface"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
