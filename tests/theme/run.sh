#!/usr/bin/env bash
# Contract tests for bin/padilha-theme: the promises the theme engine makes to
# every file it writes.

set -uo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
theme="$root/bin/padilha-theme"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Templates are written under --prefix + the absolute HOME, and the assertions
# below name /home/machine. Pin it so the suite passes as any user (CI is root).
export HOME=/home/machine
unset XDG_CONFIG_HOME XDG_STATE_HOME XDG_DATA_HOME XDG_PICTURES_DIR

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }
check() { if eval "$2"; then ok "$1"; else bad "$1" "${3:-}"; fi; }

echo "colour maths"

if /usr/bin/python3 "$root/tests/theme/check-colour.py" > "$tmp/colour.log" 2>&1; then
    ok "matches the Material reference"
else
    bad "matches the Material reference" "$(tail -3 "$tmp/colour.log")"
fi

echo "scheme"

"$theme" scheme --seed ff1a1a --mode dark --print > "$tmp/dark.json" 2>/dev/null
"$theme" scheme --seed ff1a1a --mode light --print > "$tmp/light.json" 2>/dev/null

check "dark scheme is valid JSON" "/usr/bin/python3 -m json.tool < '$tmp/dark.json' > /dev/null 2>&1"
check "light scheme is valid JSON" "/usr/bin/python3 -m json.tool < '$tmp/light.json' > /dev/null 2>&1"

count=$(/usr/bin/python3 -c "import json;print(len(json.load(open('$tmp/dark.json'))['colours']))")
check "carries every colour the shell asks for" "[ $count -ge 120 ]" "only $count colours"

# The default is black and red: dark surfaces, a red primary, and no hue drift
# into the neutrals.
read -r surface primary light_primary <<<"$(/usr/bin/python3 - "$tmp/dark.json" "$tmp/light.json" <<'PY'
import json, sys
dark = json.load(open(sys.argv[1]))['colours']
light = json.load(open(sys.argv[2]))['colours']
print(dark['surface'], dark['primary'], light['primary'])
PY
)"

tone() {
    /usr/bin/python3 - "$1" "$root" <<'PY'
import sys, subprocess
# Use the engine itself as the oracle: hex -> tone.
out = subprocess.run(["lua", sys.argv[2] + "/tests/theme/dump-colour.lua", sys.argv[2]],
                     input="hex " + sys.argv[1], text=True, capture_output=True).stdout.split()
print(round(float(out[2])))
PY
}

check "dark surface is near black" "[ $(tone "$surface") -le 12 ]" "tone $(tone "$surface")"
check "dark primary is light enough to read" "[ $(tone "$primary") -ge 70 ]" "tone $(tone "$primary")"

echo "templates"

"$theme" apply --seed ff1a1a --mode dark --prefix "$tmp/tree" --no-signals > /dev/null 2>&1
written=$(find "$tmp/tree" -type f | wc -l)
check "apply writes the whole set" "[ $written -ge 14 ]" "only $written files"
check "no template placeholders survive" "! grep -rq '{{' '$tmp/tree'"
check "no empty files" "! find '$tmp/tree' -type f -empty | grep -q ."
check "firefox is skipped without a profile" "! test -e '$tmp/tree/home/machine/.mozilla'"

gtk="$tmp/tree/home/machine/.config/gtk-3.0/gtk.css"
gtk4="$tmp/tree/home/machine/.config/gtk-4.0/gtk.css"
gtk3_thunar="$tmp/tree/home/machine/.config/gtk-3.0/thunar.css"
gtk4_thunar="$tmp/tree/home/machine/.config/gtk-4.0/thunar.css"
qt_colours="$tmp/tree/home/machine/.config/qtengine/caelestia.colors"
qt_engine="$tmp/tree/home/machine/.config/qtengine/config.json"
hypr="$tmp/tree/home/machine/.config/hypr/scheme/current.lua"
seq="$tmp/tree/home/machine/.local/state/caelestia/sequences.txt"

check "gtk gets hashed colours" "grep -q 'window_bg_color #' '$gtk'"
check "gtk selection foreground is a generated role" \
    "grep -q 'theme_selected_fg_color #' '$gtk'"
check "gtk defines menu, tooltip and disabled roles" \
    "grep -q '@define-color menu_bg_color #' '$gtk' && grep -q '@define-color tooltip_bg_color #' '$gtk' && grep -q '@define-color insensitive_fg_color #' '$gtk'"
check "gtk keeps a generated focus outline" \
    "grep -q 'outline-color: @accent_color' '$gtk'"
check "gtk4 stylesheet is written" "test -s '$gtk4'"
check "both gtk include points share the base stylesheet" "cmp -s '$gtk' '$gtk4'"
check "gtk3 thunar stylesheet is written" "test -s '$gtk3_thunar'"
check "gtk4 thunar stylesheet is written" "test -s '$gtk4_thunar'"
check "both thunar include points share the stylesheet" \
    "cmp -s '$gtk3_thunar' '$gtk4_thunar'"
check "thunar keeps a generated focus outline" \
    "grep -q 'outline-color: #' '$gtk3_thunar'"
check "thunar covers both view toolkits" \
    "grep -q 'treeview.view' '$gtk3_thunar' && grep -q 'listview' '$gtk3_thunar' && grep -q 'gridview' '$gtk3_thunar'"
check "the Qt colour scheme is written" "test -s '$qt_colours'"
check "qtengine.json is valid JSON" \
    "/usr/bin/python3 -m json.tool < '$qt_engine' > /dev/null"
check "the Qt titlebar blends are generated RGB" \
    "grep -Eq '^(active|inactive)Blend=[0-9]+,[0-9]+,[0-9]+\$' '$qt_colours'"

if /usr/bin/python3 "$root/tests/theme/check-thunar-contrast.py" "$root" \
    > "$tmp/thunar-contrast.log" 2>&1; then
    ok "thunar text, selection and focus pairs meet contrast"
else
    bad "thunar text, selection and focus pairs meet contrast" \
        "$(tail -6 "$tmp/thunar-contrast.log")"
fi

if /usr/bin/python3 "$root/tests/theme/check-gtk-qt-contrast.py" "$root" \
    > "$tmp/gtk-qt-contrast.log" 2>&1; then
    ok "GTK/Qt text, disabled, selection, focus and border pairs meet contrast"
else
    bad "GTK/Qt text, disabled, selection, focus and border pairs meet contrast" \
        "$(tail -8 "$tmp/gtk-qt-contrast.log")"
fi

if /usr/bin/python3 "$root/tests/theme/check-app-contrast.py" "$root" \
    > "$tmp/app-contrast.log" 2>&1; then
    ok "btop, cava, fuzzel, micro, mc and spicetify meet the app contract"
else
    bad "btop, cava, fuzzel, micro, mc and spicetify meet the app contract" \
        "$(tail -8 "$tmp/app-contrast.log")"
fi

btop="$tmp/tree/home/machine/.config/btop/themes/caelestia.theme"
cava="$tmp/tree/home/machine/.config/cava/config"
fuzzel="$tmp/tree/home/machine/.config/fuzzel/fuzzel.ini"
micro="$tmp/tree/home/machine/.config/micro/colorschemes/padilha.micro"
check "btop theme is written" "test -s '$btop'"
check "cava config is written" "test -s '$cava'"
check "fuzzel config is written" "test -s '$fuzzel'"
check "micro colourscheme is written" "test -s '$micro'"
check "fuzzel has one colours section" "[ \$(grep -c '^\[colors\]' '$fuzzel') -eq 1 ]"
check "cava paints an explicit background" "grep -qx \"background = '#[0-9a-f]*'\" '$cava'"
check "cava paints an explicit foreground" "grep -qx \"foreground = '#[0-9a-f]*'\" '$cava'"
scheme_json="$tmp/tree/home/machine/.local/state/caelestia/scheme.json"
btop_sel_bg=$(/usr/bin/python3 -c "import json;print(json.load(open('$scheme_json'))['colours']['primaryContainer'])")
btop_sel_fg=$(/usr/bin/python3 -c "import json;print(json.load(open('$scheme_json'))['colours']['onPrimaryContainer'])")
check "btop selection uses the container pair" \
    "grep -qx 'theme\\[selected_bg\\]=#$btop_sel_bg' '$btop' && grep -qx 'theme\\[selected_fg\\]=#$btop_sel_fg' '$btop'"
fuzzel_selection=$(/usr/bin/python3 -c "import json;print(json.load(open('$scheme_json'))['colours']['primaryContainer'])")
fuzzel_selection_fg=$(/usr/bin/python3 -c "import json;print(json.load(open('$scheme_json'))['colours']['onPrimaryContainer'])")
check "fuzzel selection uses the container pair" \
    "grep -qx 'selection=${fuzzel_selection}ff' '$fuzzel' && grep -qx 'selection-text=${fuzzel_selection_fg}ff' '$fuzzel'"
cava_bg=$(/usr/bin/python3 -c "import json;print(json.load(open('$scheme_json'))['colours']['surface'])")
cava_fg=$(/usr/bin/python3 -c "import json;print(json.load(open('$scheme_json'))['colours']['onSurface'])")
check "cava uses the scheme surface and text" \
    "grep -qx \"background = '#$cava_bg'\" '$cava' && grep -qx \"foreground = '#$cava_fg'\" '$cava'"

check "hypr gets bare colours" "grep -q 'surface = \"' '$hypr'"
check "terminals get OSC 11" "grep -q ']11;rgb:' '$seq'"
check "htop is left alone" "! test -e '$tmp/tree/home/machine/.config/htop/htoprc'"
check "nvtop is left alone" "! test -e '$tmp/tree/home/machine/.config/nvtop/nvtop.colors'"
mc="$tmp/tree/home/machine/.local/share/mc/skins/caelestia.ini"
mc_fg=$(/usr/bin/python3 -c "import json;print(json.load(open('$tmp/tree/home/machine/.local/state/caelestia/scheme.json'))['colours']['onSurface'])")
check "mc gets a skin" "test -s '$mc'"
mc_surface=$(/usr/bin/python3 -c "import json;print(json.load(open('$tmp/tree/home/machine/.local/state/caelestia/scheme.json'))['colours']['surface'])")
check "mc main surface inherits terminal transparency" "grep -qx '    Main = default' '$mc'"
check "mc surfaces leave only the background transparent" \
    "for a in Dialog Input Top Menu Bottom Help ShadowBg EditorVoid; do grep -qx \"    \$a = default\" '$mc' || exit 1; done"
check "mc error surface stays opaque" "grep -Eq '^    Error = #[0-9a-fA-F]{6}\$' '$mc'"
check "mc foregrounds keep the scheme" "grep -qx \"    MainFg = #$mc_fg\" '$mc'"
check "mc selection stays an opaque accent" "grep -Eq '^    Selected = #[0-9a-fA-F]{6}\$' '$mc'"
check "mc sections use the generated aliases" "grep -q '^    _default_ = MainFg;Main$' '$mc'"
check "mc sections carry no frozen colours" "! sed -n '/^\\[core\\]/,\$p' '$mc' | grep -Eq '#[0-9a-fA-F]{6}'"

# The path unit re-runs this outside padilha-theme, so it has to stand alone.
cp "$mc" "$tmp/mc-before"
if XDG_STATE_HOME="$tmp/tree/home/machine/.local/state" \
    XDG_DATA_HOME="$tmp/tree/home/machine/.local/share" \
    "$root/bin/padilha-mc-theme" > "$tmp/mc-theme.log" 2>&1; then
    ok "the standalone mc theme command runs"
else
    bad "the standalone mc theme command runs" "$(tail -3 "$tmp/mc-theme.log")"
fi
check "the standalone command reproduces the skin" "cmp -s '$tmp/mc-before' '$mc'"

# Only the fork advertises the marker. An upstream mc must never receive
# SIGUSR1: its default action terminates the process.
fakebin="$tmp/fakebin"
mkdir -p "$fakebin"
cat > "$fakebin/mc" <<'SH'
#!/bin/sh
[ "$1" = "-V" ] && printf '%s\n' 'Live skin reload: SIGUSR1 (live-skin-reload)'
SH
cat > "$fakebin/pkill" <<'SH'
#!/bin/sh
printf '%s\n' "$*" > "${PADILHA_MC_SIGNAL_LOG:?}"
SH
chmod +x "$fakebin/mc" "$fakebin/pkill"
rm -f "$tmp/mc-signal.log"
env PATH="$fakebin:$PATH" PADILHA_MC_SIGNAL_LOG="$tmp/mc-signal.log" \
    PADILHA_MC_RELOAD=1 XDG_STATE_HOME="$tmp/tree/home/machine/.local/state" \
    XDG_DATA_HOME="$tmp/tree/home/machine/.local/share" \
    "$root/bin/padilha-mc-theme" > "$tmp/mc-signal-run.log" 2>&1
check "mc reload is signalled only when the fork advertises support" \
    "[ \"\$(cat '$tmp/mc-signal.log' 2>/dev/null)\" = '-USR1 -x mc' ]" \
    "$(cat "$tmp/mc-signal-run.log" 2>/dev/null)"

cat > "$fakebin/mc" <<'SH'
#!/bin/sh
[ "$1" = "-V" ] && printf '%s\n' 'GNU Midnight Commander 4.8.33'
SH
chmod +x "$fakebin/mc"
rm -f "$tmp/mc-no-signal.log"
env PATH="$fakebin:$PATH" PADILHA_MC_SIGNAL_LOG="$tmp/mc-no-signal.log" \
    PADILHA_MC_RELOAD=1 XDG_STATE_HOME="$tmp/tree/home/machine/.local/state" \
    XDG_DATA_HOME="$tmp/tree/home/machine/.local/share" \
    "$root/bin/padilha-mc-theme" > "$tmp/mc-no-signal-run.log" 2>&1
check "upstream mc is never sent SIGUSR1" "! test -e '$tmp/mc-no-signal.log'"

# The path unit can fire while scheme.json is still being written. A truncated
# palette must fail loudly instead of replacing a good skin with half of one.
mkdir -p "$tmp/bad-state/caelestia"
head -c 120 "$tmp/tree/home/machine/.local/state/caelestia/scheme.json" > "$tmp/bad-state/caelestia/scheme.json"
if XDG_STATE_HOME="$tmp/bad-state" \
    XDG_DATA_HOME="$tmp/tree/home/machine/.local/share" \
    "$root/bin/padilha-mc-theme" > "$tmp/mc-bad.log" 2>&1; then
    bad "a truncated scheme is refused"
else
    ok "a truncated scheme is refused"
fi
check "a refused scheme leaves the skin untouched" "cmp -s '$tmp/mc-before' '$mc'"

bar="$tmp/tree/home/machine/.local/state/caelestia/scheme-bar.json"
check "the pinned bar palette is written" "test -s '$bar'"
bar_bg=$(/usr/bin/python3 -c "import json;print(json.load(open('$bar'))['colours']['background'])")
check "the pinned bar palette is black" "[ \"$bar_bg\" = 000000 ]" "background $bar_bg"

check "spicetify gets a colour.ini" "test -s '$tmp/tree/home/machine/.config/spicetify/Themes/caelestia/color.ini'"

codewhale_theme="$tmp/tree/home/machine/.codewhale/themes/padilha.json"
check "codewhale gets a user theme" "test -s '$codewhale_theme'"
check "codewhale theme is valid JSON" "/usr/bin/python3 -m json.tool < '$codewhale_theme' > /dev/null"
codewhale_base=$(/usr/bin/python3 -c "import json;print(json.load(open('$codewhale_theme'))['base'])")
check "codewhale theme selects the schema base mode" "[ \"$codewhale_base\" = dark ]" "base $codewhale_base"
codewhale_bg=$(/usr/bin/python3 -c "import json;print(json.load(open('$codewhale_theme'))['colors']['surface_bg'])")
codewhale_fg=$(/usr/bin/python3 -c "import json;print(json.load(open('$codewhale_theme'))['colors']['text_body'])")
codewhale_surf=$(/usr/bin/python3 -c "import json;print(json.load(open('$scheme_json'))['colours']['surface'])")
codewhale_on=$(/usr/bin/python3 -c "import json;print(json.load(open('$scheme_json'))['colours']['onSurface'])")
check "codewhale theme carries the scheme surface and text" \
    "[ \"$codewhale_bg\" = \"#$codewhale_surf\" ] && [ \"$codewhale_fg\" = \"#$codewhale_on\" ]" \
    "$codewhale_bg/$codewhale_fg vs #$codewhale_surf/#$codewhale_on"

# A user settings.toml that already picked another theme is switched to the
# generated one without losing the other keys. Without the file, nothing is
# invented.
cw_tree="$tmp/codewhale-tree"
mkdir -p "$cw_tree/home/machine/.codewhale"
printf 'calm_mode = true\ntheme = "system"\nlocale = "auto"\n' \
    > "$cw_tree/home/machine/.codewhale/settings.toml"
"$theme" apply --seed ff1a1a --mode light --prefix "$cw_tree" --no-signals > /dev/null 2>&1
check "codewhale settings switch to the generated theme" \
    "grep -qx 'theme = \"custom:padilha\"' '$cw_tree/home/machine/.codewhale/settings.toml'"
check "codewhale settings keep the other keys" \
    "grep -qx 'calm_mode = true' '$cw_tree/home/machine/.codewhale/settings.toml' && grep -qx 'locale = \"auto\"' '$cw_tree/home/machine/.codewhale/settings.toml'"
check "codewhale light apply writes the light base" \
    "[ \"$(/usr/bin/python3 -c "import json;print(json.load(open('$cw_tree/home/machine/.codewhale/themes/padilha.json'))['base'])")\" = light ]"
check "codewhale keeps one theme line after repeated applies" \
    "[ \$(grep -c '^theme[[:space:]]*=' '$cw_tree/home/machine/.codewhale/settings.toml') -eq 1 ]"
check "a missing codewhale settings is left missing" \
    "! test -e '$tmp/tree/home/machine/.codewhale/settings.toml'"

mkdir -p "$tmp/cw-off/home/padilha"
printf 'return { theme = { enableCodewhale = false } }\n' > "$tmp/cw-off/home/padilha/theme.lua"
XDG_CONFIG_HOME="$tmp/cw-off/home" "$theme" apply --seed ff1a1a --mode dark \
    --prefix "$tmp/cw-off-tree" --no-signals > /dev/null 2>&1
check "theme.lua can disable the codewhale theme" \
    "! test -e '$tmp/cw-off-tree/home/machine/.codewhale/themes/padilha.json'"

# Discord is opt-in: a client directory alone must not receive a theme. Once
# enableDiscord is set, apply writes the standalone stylesheet for the active
# palette. The contract check below covers both modes in one pass.
discord_cfg="$tmp/discord-config"
discord_tree="$tmp/discord-tree"
discord_state="$tmp/discord-state"
mkdir -p "$discord_tree$discord_cfg/Equicord" "$discord_cfg"
XDG_CONFIG_HOME="$discord_cfg" XDG_STATE_HOME="$discord_state" XDG_DATA_HOME="$tmp/discord-data" \
    "$theme" apply --seed ff1a1a --mode dark --prefix "$discord_tree" --no-signals > /dev/null 2>&1
discord="$discord_tree$discord_cfg/Equicord/themes/caelestia.theme.css"
check "discord theme is opt-in and stays off by default" "! test -e '$discord'"

mkdir -p "$discord_cfg/padilha"
printf 'return { theme = { enableDiscord = true } }\n' > "$discord_cfg/padilha/theme.lua"
XDG_CONFIG_HOME="$discord_cfg" XDG_STATE_HOME="$discord_state" XDG_DATA_HOME="$tmp/discord-data" \
    "$theme" apply --seed ff1a1a --mode dark --prefix "$discord_tree" --no-signals > /dev/null 2>&1
discord_scheme="$discord_tree$discord_state/caelestia/scheme.json"
check "discord clients get a compiled theme" "test -s '$discord'"
check "the discord theme carries the palette" "grep -q '#ffb4a6\|#ffb4ab\|#ffb4a9' '$discord'"

check "the discord template has no remote assets" \
    "! grep -Eqi 'https?://|@import|url[[:space:]]*\(' '$root/share/templates/discord.scss'"

discord_light_cfg="$tmp/discord-light-config"
discord_light_tree="$tmp/discord-light-tree"
discord_light_state="$tmp/discord-light-state"
mkdir -p "$discord_light_tree$discord_light_cfg/Equicord" "$discord_light_cfg/padilha"
printf 'return { theme = { enableDiscord = true } }\n' > "$discord_light_cfg/padilha/theme.lua"
XDG_CONFIG_HOME="$discord_light_cfg" XDG_STATE_HOME="$discord_light_state" XDG_DATA_HOME="$tmp/discord-light-data" \
    "$theme" apply --seed ff1a1a --mode light --prefix "$discord_light_tree" --no-signals > /dev/null 2>&1
discord_light="$discord_light_tree$discord_light_cfg/Equicord/themes/caelestia.theme.css"
discord_light_scheme="$discord_light_tree$discord_light_state/caelestia/scheme.json"
check "discord light mode is compiled" "test -s '$discord_light'"
if /usr/bin/python3 "$root/tests/theme/check-discord.py" \
    "$discord" "$discord_scheme" "$discord_light" "$discord_light_scheme" \
    > "$tmp/discord.log" 2>&1; then
    ok "discord theme contract: standalone, fallbacks, coverage, contrast"
else
    bad "discord theme contract: standalone, fallbacks, coverage, contrast" \
        "$(tail -12 "$tmp/discord.log")"
fi

echo "firefox"

# Apply into a scratch HOME whose profiles.ini has a non-default first profile
# and a Default=1 second one. Only the default profile may be written.
#
# The generated stylesheet was chrome/lilith.css before the rebrand; prefer
# chrome/padilha.css but accept the old name while the engine is being renamed.
ff_css() {
    local dir=$1
    if [ -s "$dir/chrome/padilha.css" ]; then
        printf '%s\n' "$dir/chrome/padilha.css"
    elif [ -s "$dir/chrome/lilith.css" ]; then
        printf '%s\n' "$dir/chrome/lilith.css"
    else
        printf '%s\n' "$dir/chrome/padilha.css"
    fi
}

ff_root="$tmp/firefox/home/machine/.mozilla/firefox"
mkdir -p "$ff_root/notdefault.default" "$ff_root/padilha.default-release"
cat > "$ff_root/profiles.ini" <<'INI'
[Profile0]
Name=notdefault
IsRelative=1
Path=notdefault.default

[Profile1]
Name=default-release
IsRelative=1
Path=padilha.default-release
Default=1

[Install4F96D1932A9F858E]
Default=padilha.default-release
Locked=1
INI
"$theme" apply --seed ff1a1a --mode dark --prefix "$tmp/firefox" --no-signals > /dev/null 2>&1
ffcss=$(ff_css "$ff_root/padilha.default-release")
ff_scheme="$tmp/firefox/home/machine/.local/state/caelestia/scheme.json"
ff_bg=$(/usr/bin/python3 -c "import json;print(json.load(open('$ff_scheme'))['colours']['background'])")
ff_primary=$(/usr/bin/python3 -c "import json;print(json.load(open('$ff_scheme'))['colours']['primary'])")
ff_outline=$(/usr/bin/python3 -c "import json;print(json.load(open('$ff_scheme'))['colours']['outline'])")
ff_prefix=padilha
if grep -q '^  --lilith-' "$ffcss" 2>/dev/null; then ff_prefix=lilith; fi
check "firefox palette lands in the default profile" "test -s '$ffcss'"
check "firefox skips a non-default profile" "! test -e '$ff_root/notdefault.default/chrome'"
check "firefox palette substitutes the background" "grep -qx '  --$ff_prefix-bg: #$ff_bg;' '$ffcss'"
check "firefox palette substitutes the primary" "grep -qx '  --$ff_prefix-primary: #$ff_primary;' '$ffcss'"
check "firefox palette substitutes the outline" "grep -qx '  --$ff_prefix-outline: #$ff_outline;' '$ffcss'"
check "firefox palette records the mode" "grep -qx '  --$ff_prefix-scheme: Dark;' '$ffcss'"
check "firefox palette has no placeholders" "! grep -q '{{' '$ffcss'"

# With no Default=1 the [Install...] Default must win over the first profile.
ff_install_root="$tmp/firefox-install/home/machine/.mozilla/firefox"
mkdir -p "$ff_install_root/first.default" "$ff_install_root/install.default-release"
cat > "$ff_install_root/profiles.ini" <<'INI'
[Profile0]
Name=first
IsRelative=1
Path=first.default

[Install4F96D1932A9F858E]
Default=install.default-release
Locked=1
INI
"$theme" apply --seed ff1a1a --mode dark --prefix "$tmp/firefox-install" --no-signals > /dev/null 2>&1
ff_install_css=$(ff_css "$ff_install_root/install.default-release")
check "firefox falls back to the Install Default" "test -s '$ff_install_css'"
check "firefox does not guess the first profile" "! test -e '$ff_install_root/first.default/chrome'"

# Flatpak is a separate candidate root; a native tree without profiles.ini
# must not shadow it.
ff_flatpak="$tmp/firefox-flatpak/home/machine/.var/app/org.mozilla.firefox/.mozilla/firefox"
mkdir -p "$ff_flatpak/flatpak.default-release"
cat > "$ff_flatpak/profiles.ini" <<'INI'
[Profile0]
Name=default-release
IsRelative=1
Path=flatpak.default-release
Default=1
INI
"$theme" apply --seed ff1a1a --mode dark --prefix "$tmp/firefox-flatpak" --no-signals > /dev/null 2>&1
ff_flatpak_css=$(ff_css "$ff_flatpak/flatpak.default-release")
check "firefox finds the Flatpak profile" "test -s '$ff_flatpak_css'"

# A non-standard profile can be handed to both the installer and the engine.
ff_custom="$tmp/firefox-custom/home/machine/nonstandard"
mkdir -p "$ff_custom"
PADILHA_FIREFOX_PROFILE_DIR=/home/machine/nonstandard \
LILITH_FIREFOX_PROFILE_DIR=/home/machine/nonstandard "$theme" apply \
    --seed ff1a1a --mode dark --prefix "$tmp/firefox-custom" --no-signals > /dev/null 2>&1
ff_custom_css=$(ff_css "$ff_custom")
check "firefox honours the profile directory override" "test -s '$ff_custom_css'"

# Exercise the dotfiles installer when the sibling checkout is present.
dots="$root/../maria-padilha-dotfiles/bin/padilha-dots"
if [ -x "$dots" ]; then
    ff_home="$tmp/dots-home"
    mkdir -p "$ff_home/.mozilla/firefox/abc.default-release" "$ff_home/.config"
    cat > "$ff_home/.mozilla/firefox/profiles.ini" <<'INI'
[Profile0]
Name=default-release
IsRelative=1
Path=abc.default-release
Default=1
INI
    HOME="$ff_home" XDG_CONFIG_HOME="$ff_home/.config" "$dots" firefox > /dev/null 2>&1
    ff_installed="$ff_home/.mozilla/firefox/abc.default-release"
    check "padilha-dots copies user.js" "test -f '$ff_installed/user.js' && [ ! -L '$ff_installed/user.js' ]"
    check "padilha-dots links userChrome.css" "[ -L '$ff_installed/chrome/userChrome.css' ]"
    check "padilha-dots links userContent.css" "[ -L '$ff_installed/chrome/userContent.css' ]"
    check "padilha-dots leaves prefs.js alone" "! test -e '$ff_installed/prefs.js'"

    ff_empty="$tmp/dots-empty"
    mkdir -p "$ff_empty"
    if HOME="$ff_empty" XDG_CONFIG_HOME="$ff_empty/.config" "$dots" firefox > /dev/null 2>&1; then
        ok "padilha-dots skips a missing profile without failing"
    else
        bad "padilha-dots skips a missing profile without failing"
    fi

    # The new environment variable is the one the theme engine prefers; the
    # dotfiles installer used to accept only the pre-rename name.
    ff_override="$tmp/dots-override"
    mkdir -p "$ff_override/custom-profile" "$ff_override/home/.config"
    if HOME="$ff_override/home" XDG_CONFIG_HOME="$ff_override/home/.config" \
        PADILHA_FIREFOX_PROFILE_DIR="$ff_override/custom-profile" \
        "$dots" firefox > /dev/null 2>&1; then
        ok "padilha-dots accepts PADILHA_FIREFOX_PROFILE_DIR"
    else
        bad "padilha-dots accepts PADILHA_FIREFOX_PROFILE_DIR"
    fi
    check "the override profile gets the Firefox chrome" \
        "[ -L '$ff_override/custom-profile/chrome/userChrome.css' ]"

    # MC rewrites ini on exit; it must be a copy, while keymap/ext stay linked.
    mc_home="$tmp/dots-mc"
    mkdir -p "$mc_home/.config"
    HOME="$mc_home" XDG_CONFIG_HOME="$mc_home/.config" "$dots" mc > /dev/null 2>&1
    mc_ini="$mc_home/.config/mc/ini"
    check "padilha-dots copies the mutable MC ini" \
        "[ -f '$mc_ini' ] && [ ! -L '$mc_ini' ]"
    check "padilha-dots links the MC keymap" \
        "[ -L '$mc_home/.config/mc/mc.keymap' ]"
    printf '\n[local-test]\nvalue=keep\n' >> "$mc_ini"
    HOME="$mc_home" XDG_CONFIG_HOME="$mc_home/.config" "$dots" mc > /dev/null 2>&1
    check "padilha-dots keeps a locally changed MC ini" \
        "grep -q '^value=keep$' '$mc_ini'"
else
    printf '  skip %s\n' "padilha-dots not checked out"
fi

echo "modes differ"

"$theme" apply --seed ff1a1a --mode light --prefix "$tmp/light-tree" --no-signals > /dev/null 2>&1
light_surface=$(tone "$(/usr/bin/python3 -c "import json;print(json.load(open('$tmp/light-tree/home/machine/.local/state/caelestia/scheme.json'))['colours']['surface'])")")
check "light mode has a light surface" "[ $light_surface -ge 90 ]" "tone $light_surface"
light_qt="$tmp/light-tree/home/machine/.config/qtengine/caelestia.colors"
check "light mode rewrites the Qt colour scheme" \
    "test -s '$light_qt' && ! cmp -s '$qt_colours' '$light_qt'"
check "both Qt modes keep the same keys" \
    "[ \"\$(grep -E '^[A-Za-z]+=' '$qt_colours' | cut -d= -f1 | sort -u)\" = \"\$(grep -E '^[A-Za-z]+=' '$light_qt' | cut -d= -f1 | sort -u)\" ]"

echo "daylight"

daylight="$root/bin/padilha-daylight"
hour=$((10#$(date +%H)))
if [ "$hour" -ge 6 ] && [ "$hour" -lt 18 ]; then
    want=day; wantmode=light; wantwall=day.jpg
else
    want=night; wantmode=dark; wantwall=night.jpg
fi
out=$(XDG_CONFIG_HOME="$tmp/clean-config" "$daylight" --dry-run 2>&1)
check "dry run follows the clock" "printf '%s' \"$out\" | grep -q \"period=$want mode=$wantmode wallpaper=.*$wantwall\"" "$out"

rm -rf "$tmp/day"
XDG_CONFIG_HOME="$tmp/clean-config" "$daylight" --once --prefix "$tmp/day" > /dev/null 2>&1
# Thunderbird: a profile exists only after its first launch.
tb="$tmp/thumb"
mkdir -p "$tb/home/machine/.config/thunderbird/tb.default"
cat > "$tb/home/machine/.config/thunderbird/profiles.ini" <<'INI'
[Profile0]
Name=default
IsRelative=1
Path=tb.default
Default=1
INI
"$theme" apply --seed ff1a1a --mode light --prefix "$tb" --no-signals > /dev/null 2>&1
tbchrome="$tb/home/machine/.config/thunderbird/tb.default/chrome"
check "thunderbird gets a palette stylesheet" "test -s '$tbchrome/padilha.css'"
check "thunderbird palette carries the accent aliases" "grep -q -- '--color-accent-primary' '$tbchrome/padilha.css'"
check "thunderbird palette carries light mode" "grep -q 'color-scheme: Light' '$tbchrome/padilha.css'"

check "a switch writes the wallpaper state" "test -s '$tmp/day/home/machine/.local/state/caelestia/wallpaper/path.txt'"
check "a switch writes the scheme" "test -s '$tmp/day/home/machine/.local/state/caelestia/scheme.json'"

surface=$(/usr/bin/python3 -c "import json;print(json.load(open('$tmp/day/home/machine/.local/state/caelestia/scheme.json'))['colours']['surface'])")
if [ "$wantmode" = dark ]; then
    check "the shipped default is black" "[ $(tone "$surface") -le 12 ]" "tone $(tone "$surface")"
else
    check "the shipped default is white" "[ $(tone "$surface") -ge 90 ]" "tone $(tone "$surface")"
fi

# A period marker is not proof the theme landed; a login must repair it.
rm -f "$tmp/day/home/machine/.local/state/caelestia/scheme.json"
XDG_CONFIG_HOME="$tmp/clean-config" "$daylight" --once --prefix "$tmp/day" > /dev/null 2>&1
check "a matching period still repairs a missing scheme" \
    "test -s '$tmp/day/home/machine/.local/state/caelestia/scheme.json'"

echo "theme settings"

mkdir -p "$tmp/theme-home/padilha"
printf 'return { theme = { enableBtop = false } }\n' > "$tmp/theme-home/padilha/theme.lua"
XDG_CONFIG_HOME="$tmp/theme-home" "$theme" apply --seed ff1a1a --mode dark \
    --prefix "$tmp/theme-tree" --no-signals > /dev/null 2>&1
check "theme.lua disables btop" \
    "! test -e '$tmp/theme-tree$tmp/theme-home/btop/themes/caelestia.theme'"
check "the rest of the theme is still written" \
    "test -s '$tmp/theme-tree$tmp/theme-home/gtk-3.0/gtk.css'"

mkdir -p "$tmp/spice-home/padilha"
printf 'return { theme = { enableSpicetify = false } }\n' > "$tmp/spice-home/padilha/theme.lua"
XDG_CONFIG_HOME="$tmp/spice-home" "$theme" apply --seed ff1a1a --mode dark \
    --prefix "$tmp/spice-tree" --no-signals > /dev/null 2>&1
check "theme.lua keeps optional Spicetify off" \
    "! test -e '$tmp/spice-tree$tmp/spice-home/spicetify/Themes/caelestia/color.ini'"
check "disabling Spicetify leaves other apps alone" \
    "test -s '$tmp/spice-tree$tmp/spice-home/btop/themes/caelestia.theme'"

echo "bad input"

if "$theme" scheme --seed zzz --print > /dev/null 2>&1; then
    bad "an invalid seed is refused"
else
    ok "an invalid seed is refused"
fi
if "$theme" scheme --seed ff1a1a --mode banana --print > /dev/null 2>&1; then
    bad "an invalid mode is refused"
else
    ok "an invalid mode is refused"
fi
if "$theme" scheme --seed ff1a1a --variant nope --print > /dev/null 2>&1; then
    bad "an invalid variant is refused"
else
    ok "an invalid variant is refused"
fi
if "$theme" scheme --seed '#ff1a1a' --print > /dev/null 2>&1; then
    ok "a hash-prefixed seed is accepted"
else
    bad "a hash-prefixed seed is accepted"
fi

echo "unknown colours fail loudly"

cat > "$tmp/bad.lua" <<'LUA'
return "{{ $notAColour }}"
LUA
# The renderer is only reachable through a template; use the module directly.
if lua -e "package.path='$root/lib/?.lua;'..package.path; local t=require('template'); t.render('{{ \$nope }}', {})" > /dev/null 2>&1; then
    bad "a missing colour is an error"
else
    ok "a missing colour is an error"
fi

rgb=$(lua -e "package.path='$root/lib/?.lua;'..package.path; local t=require('template'); io.write(t.render('{{ \$primary | rgb }}', { primary = '112233' }))")
check "the rgb filter formats a generated colour" "[ \"$rgb\" = '17,34,51' ]" "$rgb"
if lua -e "package.path='$root/lib/?.lua;'..package.path; local t=require('template'); t.render('{{ \$primary | nope }}', { primary = '112233' })" > /dev/null 2>&1; then
    bad "an unknown template filter is an error"
else
    ok "an unknown template filter is an error"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
