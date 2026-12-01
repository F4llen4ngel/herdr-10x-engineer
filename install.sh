#!/bin/bash
# Install the Liquid Glass layout with the tools shipped on macOS.
set -euo pipefail
umask 077

fail() { printf 'Herdr install: %s\n' "$*" >&2; exit 1; }
[[ $(uname -s) == Darwin ]] || fail "This layout installer is for macOS."
bundle=$(cd -P -- "$(dirname -- "$0")" && pwd)
profile=${HERDR_APP_HOME:-"$HOME/.config/herdr-app"}
custom_profile=${HERDR_APP_HOME:-}
app=$(command -v herdr-app || true)
if [[ ! -x $app ]]; then
    for app in "/Applications/Herdr.app/Contents/MacOS/Herdr" "$HOME/Applications/Herdr.app/Contents/MacOS/Herdr"; do
        [[ ! -x $app ]] || break
    done
fi
[[ -x $app ]] || fail "Install Herdr.app in Applications first."

work=$(mktemp -d "${TMPDIR:-/tmp}/herdr-10x.XXXXXXXX")
lock=
stage=
key_tmp=
cleanup() {
    [[ -z $key_tmp ]] || rm -f -- "$key_tmp"
    [[ -z $stage ]] || rm -rf -- "$stage"
    [[ -z $lock ]] || rm -f -- "$lock"
    rm -rf -- "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

# A checkout uses the reviewable source files. A downloaded script contains
# the same seven files in its footer, so installation also works offline.
if [[ ! -f $bundle/RECIPE.md || ! -f $bundle/keys.json || ! -f $bundle/mods/agent-board/main.js || ! -f $bundle/layouts/liquid-glass.json ]]; then
    bundle="$work/payload"
    mkdir "$bundle"
    sed '1,/^# BEGIN EMBEDDED LAYOUT$/d; s/^# //' "$0" |
        /usr/bin/base64 -D | /usr/bin/tar -xz -C "$bundle" || fail "The standalone download is incomplete. Download install.sh again."
fi

export HERDR_APP_HOME="$profile"
active_layout() {
    "$app" status 2>/dev/null | /usr/bin/plutil -extract layout raw -o - -- - 2>/dev/null
}
if ! active_layout >/dev/null; then
    # Herdr creates its own default keys, mods and settings on first launch.
    executable=$(realpath "$app")
    if [[ $executable == *.app/Contents/MacOS/* ]]; then
        launch=(/usr/bin/open -g -a "${executable%/Contents/MacOS/*}")
        if [[ -n $custom_profile ]]; then launch+=(-n); fi
        for var in HERDR_APP_HOME HC_SESSION HC_SOCKET XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_RUNTIME_DIR PATH; do
            if [[ -n ${!var:-} ]]; then launch+=(--env "$var=${!var}"); fi
        done
        "${launch[@]}"
    else
        nohup "$app" </dev/null >/dev/null 2>&1 &
    fi
    for ((attempt=0; attempt<100; attempt++)); do
        if active_layout >/dev/null; then break; fi
        sleep 0.2
    done
fi
active_layout >/dev/null || fail "Herdr did not open a window. Open Herdr and run this installer again."
[[ -d $profile/layouts && -d $profile/mods && -f $profile/keys.json ]] ||
    fail "Herdr has not initialized $profile. Open Herdr once and retry."
/usr/bin/shlock -p "$$" -f "$profile/.herdr-10x-install.lock" || fail "Another installer is using this Herdr profile."
lock="$profile/.herdr-10x-install.lock"
stage=$(mktemp -d "$profile/.herdr-10x-stage.XXXXXXXX")
keys=$(realpath "$profile/keys.json")
cp -p "$keys" "$work/original-keys.json"

# A different layout or mod may already own the requested name. Reuse an
# identical installation and otherwise try a new name, keeping the original.
candidate() {
    case $2 in
        0) printf '%s' "$1" ;;
        1) printf '%s-10x' "$1" ;;
        *) printf '%s-10x-%s' "$1" "$2" ;;
    esac
}
exists() { [[ -e $1 || -L $1 ]]; }

mkdir -p "$stage/mods"
for ((i=0; ; i++)); do
    mod=$(candidate agent-board "$i")
    staged_mod="$stage/mods/$mod"
    mkdir "$staged_mod"
    for file in mod.json data.js projects.js; do cp "$bundle/mods/agent-board/$file" "$staged_mod/"; done
    sed "s/liquid-glass\.agent-board\./liquid-glass.$mod./g" "$bundle/mods/agent-board/main.js" > "$staged_mod/main.js"
    existing_mod="$profile/mods/$mod"
    if ! exists "$existing_mod"; then break; fi
    if [[ -d $existing_mod && ! -L $existing_mod ]] &&
        diff -qr -x gpui-kit.d.ts -x jsconfig.json -x .DS_Store "$staged_mod" "$existing_mod" >/dev/null; then break; fi
done

# osascript's JavaScript runtime and Foundation are part of macOS. Merge only
# this layout's bindings. An existing conflicting binding gets its own layout.
merge_keys() {
    /usr/bin/osascript -l JavaScript - "$work/original-keys.json" "$bundle/keys.json" "$1" "$mod" <<'JXA'
ObjC.import('Foundation')
function read(path) {
    const data = $.NSData.dataWithContentsOfFile(path)
    return JSON.parse(ObjC.unwrap($.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding)))
}
function object(v) { return v !== null && typeof v === 'object' && !Array.isArray(v) }
function chord(k) { return k.toLowerCase().split('-').sort().join('-') }
function run(args) {
    const [existing, recipe, layout, mod] = args
    const keys = read(existing), section = 'layout:' + layout
    if (!object(keys)) throw Error('Expected a JSON object in keys.json')
    const bindings = section in keys ? keys[section] : {}
    if (!object(bindings)) return 'CONFLICT'
    const wanted = read(recipe)['layout:liquid-glass']
    let changed = false
    for (const key of Object.keys(wanted)) {
        const action = wanted[key].replace(/^agent-board\./, mod + '.')
        const matches = Object.keys(bindings).filter(k => chord(k) === chord(key))
        if (matches.some(k => bindings[k] !== action)) return 'CONFLICT'
        if (!matches.length) { bindings[key] = action; changed = true }
    }
    if (!changed) return 'UNCHANGED'
    keys[section] = bindings
    return JSON.stringify(keys, null, 2)
}
JXA
}

for ((i=0; ; i++)); do
    name=$(candidate liquid-glass "$i")
    layout="$profile/layouts/$name.json"
    preview="$profile/layouts/$name.svg"
    sed -E -e "s|(\"mod\"[[:space:]]*:[[:space:]]*\")agent-board\"|\1$mod\"|g" \
        -e "s|layouts/liquid-glass\.svg|layouts/$name.svg|g" "$bundle/layouts/liquid-glass.json" > "$stage/layout.json"
    if exists "$layout" && ! cmp -s "$stage/layout.json" "$layout"; then continue; fi
    if exists "$preview" && ! cmp -s "$bundle/layouts/liquid-glass.svg" "$preview"; then continue; fi
    merge_keys "$name" > "$work/keys.json"
    if ! grep -qx 'CONFLICT' "$work/keys.json"; then break; fi
done
"$app" check "$staged_mod"
cmp -s "$keys" "$work/original-keys.json" || fail "Your shortcuts changed during installation. Run the installer again."

# Publish the dependencies before the layout; a retry reuses completed files.
if ! exists "$existing_mod"; then mv "$staged_mod" "$existing_mod"; fi
if ! exists "$preview"; then
    cp "$bundle/layouts/liquid-glass.svg" "$stage/preview.svg"
    mv "$stage/preview.svg" "$preview"
fi
if ! exists "$layout"; then mv "$stage/layout.json" "$layout"; fi
if ! grep -qx 'UNCHANGED' "$work/keys.json"; then
    backup=$(mktemp -d "$profile/.herdr-10x-backup.XXXXXXXX")
    cp -p "$work/original-keys.json" "$backup/keys.json"
    key_tmp=$(mktemp "$(dirname "$keys")/.herdr-10x-keys.XXXXXXXX")
    cp -p "$keys" "$key_tmp"
    cat "$work/keys.json" > "$key_tmp"
    cmp -s "$keys" "$work/original-keys.json" || fail "Your shortcuts changed during installation. Run the installer again."
    mv -f "$key_tmp" "$keys"
    key_tmp=
    printf 'Previous shortcuts saved in %s/keys.json\n' "$backup"
fi

for ((attempt=0; attempt<25; attempt++)); do
    if [[ $(active_layout || true) == "$name" ]]; then
        printf 'Liquid Glass is active (%s). Press ⌘B for the agent board.\n' "$name"
        exit 0
    fi
    "$app" do layout.switch "{\"name\":\"$name\"}" > "$work/switch.log" 2>&1 || true
    sleep 0.2
done
cat "$work/switch.log" >&2
fail "Herdr installed the files but could not activate $name. Select it in the layout picker or rerun this script."

# BEGIN EMBEDDED LAYOUT
# H4sIAAAAAAAAA+19y3IbSZJgn/UVyazeNmAEJPEiSEKCMCrVc7q6VFaqnrE1ikVLAgkiWwASnZkg
# xZY4NmZ72cOc9rT7Abu/sPf9lP6S9Vc8MwFS1VU1M7uCmUQg3uHh7uHu4eHxJrktoj8V2fo3v9yn
# A5/hcEB/4eP/7R4Nj37TOe70+71Bd0jp3d5xb/ibzi84Jv3ZFmWcQ5d5lpX7yt2X70/uP8jn3aMg
# CJfxbbYtR8v0z9t01r5axkURjgLMgszpata+hJ9SKiqzq6tlMoqvknXZvszifBa2TMl4Wba7WNrK
# j/60XW0g1SvWqy3W84v1a4v1/WKD2mIDv9hRbbEjv9iwttjQL3ZcW+zYL3ZSW+zEL3ZaW+zULjYt
# 82UVvld5tvUATAUrEOaCvUrBCoy5YL9SsAJlLjioFKzAmQseVQpWIM0Fh5WCFVhzweNKwQq0ueBJ
# pWAF3lywCvBOfcGsXCS5XbhYpPOyjliKdJZcxnkIRe8e3T36tyZ668PjLA5/yT6QHx4fH+3i//zd
# 4/9HR93fHP2Sg1Kf/8/5v1p/m/f/3PLA/v2/e9QdHPvrP+wc9T7u/7/Ch/b/dIYsC2dI3CycLrN1
# MruY59nKyAHreJVgsVWcrhXTu07yIs3WmNyJulH3hDgctVHebhJu9UYaXaTLWZ5g4TOqze3q7hWP
# bKlk1cI0W25Xa5NeachuzGrwMo/XM13NafJymU3fuFnTbF0Cg9fz1RmrjFq7yfI3xSaeJu3pAuCS
# hFapO6elIv1LUm1m8xbSBsOdtW7S9Sy7uZjl8RUULPNt8qimYM00BW7tZVqURf10PQjuhqLfhd0N
# zt1t3+mjClLuZgdYKVNAK017+XeVtmoBSzk3SXq1wE669zaySnHKp51He4rtAAFJAL8MCKTpf0sQ
# WL/OPxD15sA5kvyXIzV3BuEmzzZFDRRCGYdHPv7sHkytw1O71iP/27nmSJU2uH5vePLI61JgPxiY
# hJgYw0lHp1zG0zcoYK4RGO+C8CqPZynD6yz8ZNpLTufzAcjwQfhJfBofz4+60/AcfsVrEDURAQZD
# q8PLLJ8RTN4hj5mVCyzRIp6QYXL4STKcD+bz4Ulo1cIutwjjnhlpnsA840vqYx4vC4aw1PGYOS7h
# z8fJDUKUWba0NwmnebXV6IzKiP8mDljGlx9O/FW2vo8/aBKgvhysfSiTIgWljW3m2fKDh6swWTD4
# tFPDPurG61gDLArl0jgSnnxw50/KZjsPJcwjm3W55LyJZ7N0jbA+67SCY7fJ/ZQ1O5335/N+QpQ1
# PbqM53Gv61LW8cDr7gHUdYLUdRyHXk1DYUc/jxyARAIrMLt9IHF8MPonOTCveNkGqcqx+9R0ViNw
# UP5VvIHsk0r6LL1O74Gj0hRxdRbZdcKp8TzpAO/qh3V4umuCdZO0Jlq1bO2YZT0Ncd/30Eh1uFTN
# I7/esL+jIG8j3f6wPpf2lOGgU5trMK8+/36cns6T4/n8aLprGvvp7PR0eprMe6dEZ6ez05Ok3x16
# O1jPYxP4qelrzypaaoqX/4DlEwmpHrr75DnuICYTUDwt02tfeNGFNvG6XpKT/EUSyyrsKLEDy6jd
# +nWRWnlyncRLGuHyJr6t7mnOKESq7Pf2lNpkRVqKHlhmG1+MVZ+dg3IRJvyk2+2e9Po7x/UADD2d
# XQ6ms6PeHkiAtDjdFvsaiU9nJ/N5XMdcdCP3EBOVYa7X3V0A1e06qVV9qrRQl+annDu/HyY9IPbs
# kRp28fWfymqpu+qmVem3KOOdnHZf17u6t4YwT5c1am1lBLuZBY/iHp5AhYRCucddNFKPAPUd3zO1
# 6QIY6q88OdXnh02vJvW8drWFp+6GYoUIPkCFpj23r5U23eQOBbp3UqFo2XlPO9WcPYziAfxsBoo2
# yDmDOjnHZ56XveP+UTKtEe4XMYiWRE+rau4ihU7W9ynPrkCtONsDRVQg43K7w0b1N9kJpOGdWsEe
# XaLfe6AuMXCnrtez60gJD1nLJElAgz/yNYJ79P4B6Onz3glJTZen8Xx+0u27UtNRb6+VYqc27C4j
# VqRKoMUl12lCCFN7TFBcX7FpV3SWy+VWGV/YBLxI2GQMM9ks0pJloXCbXswzmlYYPd9slsmr26JM
# Vn/8+gtMZVsxAss+g47X13Hh6QGSxSYiyroEEHS6+nizVqowNYttPgfk4bykF/f1wd8m22gNozvt
# nfT1IWMep0XCzU2hDqiL+qDSKCWXsxkQa083VyTLZFpKtZP5dMj2m0cuvqACmkyhnhIZw3S92ZYs
# iVxOe7OTY33SPs/yxJrZvDcfzhXBa0XtwiuVDJLTuT4kXm3ViKaXs5NEn47O0pVoVtPOTB8Ax9Mp
# YyJM4HIKwr+b4XfV7XRnvUs9/2zJ9P/J6dE0NnUp3a/amUHVqQs6ES0/6R8d9Y/1mJD8mTwBAvNp
# cqwPl4mXyOzm89P+iW5vxpIWzKI/S2I9wnS25OR4AHKjdYqxnya7p4PjYRd0e6TJ/rzfGcxPOy5N
# 9kWDs5lJF/hBt8c0ZsuGZuUy4GppeQs5XobVCo28K+a5bk9TraVLC5w0FxKKqdGpfRTWerWGRJmW
# Szqfgew1QpFTc1jPdHqxRDWhMMMSnthDY/T5v68T748f+7OLsf+cfdzj/3XUP6qc/x4ddz6e//4a
# n6ew1sHb1XJdjMNFWW5Gh4c3NzfRTT/K8qvDHszkELf5gJjIOOz3OmHARoFxCLlhgBLCp9nbcdgJ
# OiBMdQJMfQZk/3SWzItnxAaeLtN1EudfCvMM0tmYOGsYvO2Nw24Y3PIfxV3/uE5LGE92+Sdg/p8i
# 9wWeB52Ez0RieVqU2SbA/9rEzcbhJ73uYHB0Eh4+47xsPi+Sklp1isH+0RkcQzEe2KE7st3DZac4
# Gm8n6h/9LEMGCQJEARmgsPxxGPXun0V8Ek/ncaVm52TfxJ4eqhV5msMgdy9pDqt5GgagYS3H4TZf
# Nj7BxWpy20+v7AwCSxMHkmdvEhjZ7Bhk27lKsMaG8q4kSsfRiQCHhwOdIljpfylxbI2se6pHduhV
# O+l49Xq4QLriMdc7iY521eyeDHbU7XLdI1X36eGVAaBpoDesrz84kb7DvUCLeyAyDivwOfYg/kmv
# A8g7sCoe9YfHIBX6FY98wJ4wZEGO1aDtmVH2ezzKAeKdqtIddj+4Tg8Le3X69XUsWE7TfLpMgimu
# LYBzCg0MsCSMAWai5i5yHPRmle8Oh3sqkEjoVuhhwR0VRCQ8dBa4O2TQDcyUUAvXCDJUU1Kt9I8H
# l8Oe38qxoGjP4IkFTIFLVzciIvmORsxQ+jaB4FSwmejYzOm0G09Bij+sQ9rjkx1I3+l5WPtJt9c9
# 7fUtxDvtXMazkxqK9jA2ifH0KwwMH9BEby+jLErXLIq3zsf3FOjVteDSAOhjROtdPeuuvQQKet2o
# V63bZVroGRbTPapZPpt8uEa3Y1UZ1laxKEGDDYA7RbDhT3tnGPqEzXPqmzkh1ZqFFO5lD0xB4f4q
# tSwEuajGvpOdFaszms2OkuO6tR/wyvWHsnJDB4wyQYu3d3dBsb7dbndfw92u1fLpnpY1+GRdexYc
# aknZBrlw0r5BhZOHdKU2p1NT73gHvTuY16/UO91ZzVkr0ObWBejjq3FIX5dxmTQ6wVFPb1ZtFCum
# 8WYcslLsMYCeWuBNXC4CEJv+cNoLBieLbnd1FHQWg47FQqbd2WliBBa7xtHRondKNXDChulYzMyr
# MewtukOr6Mnx9Dix95mnKMY++6iH+p9VNvtlnb9/89P8vzvd/kf/71/hQ+tveSb8ErjwE9Z/0D0e
# flz/X+FTWf9ZXMbRn4qfs4/99h9UaoYV+89g8PH+36/xmWbrogzw/CwpgnGwTm6CV0nZONM29JYx
# tLfEft4Sg/l588mjR8nbTZaXwXy7Jjt9sIqnC5ARXs4b8WyWJ6Dokh1a+gHNdwHdSFaUrmfJWyga
# HobQVhDkSbnN11LsadAJJsF6u1wGI12jWKZTkElaXAYq3VWHMM2WeGrwnHyqG+xa3QqUDR2+otsB
# /GG/c3t86EOfzAQOf4g3Ujla4ddg/Cw4iyMZSSuIz5s0aK46zfLEqqh7o7ol1S1N3dKpi+P59PYH
# qWK1QgOlFjbUwiZS7cIknCZoLp/efm0PnudH1QuqDgCfwbSpItTUAMtu1rC+r7C4u2qq9eu0SA1g
# EEGo6yC4WaQgb6tKwe9+FxxI2WgRF7qxpj56VbmQo3OfSB73BbAiYEZX0E19kWV8mSCYyklEX4tJ
# dBYuknyWRzTn8Nwtv8gKbLWKmm6xFCfIKOB0PuFWg8kkaFBTME0ewoSbfhwAAsP/nDjiv7rxdB40
# 9PIQWNIZQEThus7BLiFHVVMwpWlu4hwQ8Yk+oNWkguSByXePNCpIRYeeZVZvktuiwWgDYn7QUBDP
# 5oY81FrhsMuIOEMwHo+DcImeFzh3SN7k2VUeryYREUjw/n1QRnmCZAhYYv2CApsNTFaPiRZeE0KT
# h65pCDYgHPXZuTdCBQsYp27JxVAeR+3yMenXYRVzAshxCbAG87gTYISIItTXJGKnA8QKbF/9tstL
# ibFURCAmeZ7lISCOZrCAL5j9RAP9gLkxYQq3AABEX4h0vU2c5gkrx7Xka5eTxTIjVwl66JJgV8Lr
# XggZtdD0G1ZWmoBlpXWm6tZaY2JInDe0W6PTQ2iuoUYAAL/wmuQyulH9Mwyb2MMSp3f449mPrzfv
# vrmD/77F/74r6P/07p8Pzx8fbltUuszTVcMBQRlfQu8EMGg5vgSOMYfNhxlzGaW8OmogUBjQvKQ5
# z7x2ijdIkfGlgUiDR3oADVASVtUpCnMnkjbCAZpJahBwMekKySDabItF453LDFrUQ4uG0VJr0xI8
# awHfWScjjXWIbrRPI7bRxh2oTOX5saEK+D8vCWKEtUL4ExlMKyBfyWQ2Cg4OJF9SVEsE2pGCsLey
# lKqXO/w243La20cY86hOeECmy8Q9Ua1LKTU6mBX+aarWpjczNSf4amBtHA28DPlBM5U28O7gdKGa
# 4V+VMlm+Hqkm8gRodnaxKgzMkD+rfOLVOqdI1wgsm23YNRVIkz+PNASTP1uMhn9gWd4QNBuVTYEQ
# iESjw8PgOQOpWGbAwOIiwFULLhOERhR8XRawR7wtkYckebACaRjygmIBvwOQDMpFEpBeEMzTvCij
# iqwVF0V6tX61gMTpFqQt8hnKEBnz7Ab/T8o0ByJyhKzrxNqasBzJKPAFqRH+6O3BFnBg/AUxJO6A
# xRqc1JjtQfQdaE96ZPYJaboxkk6w85osjUmYbPXK03MkHxqI3TvVmbhjrt+7sHN7e1Wte7JSHa+f
# 5wkCjTtXYjOhvdk4qMyzcdBpcrkzTDiHWu80+8iT6e10iYSMXlp3XBcEqISlFGp9mayvShS/T6Ud
# YUU1jZAb2V3TauYSCOEN/9az82U9C1OdHpFj6eWVNFgzLpNcJ/ltowHdp00CulP8LD3HRVQ/ZSGL
# WvWgEGT9IXuTrGnOvCbWkCYgAgA9xFQe+Toix8RdaOjjH169/BboN4fdN53fNs5snGpRaaud83pl
# RY3mOVfjNQDevr0EUWYBDDag1Xa1KMQ7WWPKJXmJZQfMw02JelcrhWDULUoV2p5qYGFEUyVbWoCJ
# 9EalmEuerDKQEGdpAYNbow16GgNbWBYZZQGpx8SPouD7ZJnEiGnIc7arS+A32Xp5i2wm1uJnu9gk
# 03SeToN4XdwkueY4cXG7nlbB9hL51ucwIY1irWAxtaEFadslwiu+iVPQBaag3IKAB1qsrhC22xjy
# gBRaU20DYxvzGoP4XSSNBjcFKz7LtgRlkwBynZI7mmoxJHeazVgW6GjIUuMRyYKTCHRrEQ7XGXrS
# kV0dFuzwx3Wm4fL68jAF5a8AfmnqRisYPuwQVo+YZ8nsIOTQmoe6a6R7LI6LtxaxGU0gKLinuBJQ
# HJAdFzF5C/BiDQ/3ARSLYhgqrl+Wp1ekq3JpaOAW1hx5qwag2W4Bijwwk2ShVWXMWs8wOSLOEBlC
# xreEPVFafL0uk6skl3lvQHuCbGI+9ma/EfFOl2LoNiajYvH+Mob/ZvjfX+DfG/i3wv/mALb3U/hX
# 4n/r7fvNDfzdZICSNOX309WsCS28jpK3SXPyW7U6pl8SgpqKUF5lIPygfCwhEwCEK4AuwnWT5G21
# zCAlwpqW8WpTBBh+wahljWYALBB35Gx7tWBzA8vdBbay2kUowI9n/5Tlb76nsoZIoDQ5pf7N5LID
# 08sF7ue4aX6OqNoItXmDRx1s1/F1nC7JIdmhuylrWRbhOXRnlRV9jKsIokwElUBActJNrXWWrwBX
# /0L7qdlK6lUzyWPxeaIEakhXU9etNXA0TVYDdJqCcnMfQPjOxIytcI4h7B3LmDKROiFTRElnqjVS
# qOTbYuidQs0fAAcJnaApYNlo8KJayJiBY1/D7haICTAChl+8STcbGC0VAcEFZkvNA2LjWgazLe93
# VVkRG3mBoEVRrxUYUXGd3dgomC1nlqAH4jcAgQkYREP64ez0apvSfJusEM8RhzWj+AL4YJlgvxFB
# jIRB/St4RqZG89tvlCiS2ZhuXEsFIjn+IS4XESxowxTimWkiweYt3UyZVW2JEKZOCAxgOzD8DlJ5
# 6RQQ6AdaYg6sEcF+hAWdMdpDNhs7FHtiG5EUmgl4NdJITy3eIEYCBsQfXD97nqtiJPgG3CtdIZqC
# rsjlaZ/UY3qGle+UGChzVpPkmY/vmbk/D2WAXRcJSASsXUijDQ0t1ahAyU+zyo1NgcdBd2emxYfe
# rFFdGjtDcGZkrWXDQIW/PBubgnW0f9+iMNhxAXgYoC/b69QM2tZARpaGaa/UQYMr4wCxtM7DcfKI
# m03mGIrM4tkXy/iKzHWwIayzdrZBKgcRDkm8wFOC9jSkmy+gac6LVQYkmOVj0hlM7iydz6N4W2bf
# J6CuFIuvUTiVQufmfMHb1aALGN2LRTJ9A1tCAzT4ljIe4NaW7NvSMLsRXqW4p51FUaSn0qK7sW3a
# c2iAbdSD22W2WcLWu0TH/nfUU7Yemd5wx8boicFJp9O5q90Sx57wZ+1mxrL1Op+8Xv/2kCxYqpFD
# kAhBJIOxEgkVCMDb90pLz7drFtmQk4BglyRGRrTl0opA729FTnEy0XwJPaaFv0ff7VoOBKFeDDwp
# q10NrxLMqhHnV54hN3/IOsEvrCkLgkSBXdYvS7en10VWZq+ckt8PBotz5rKMrh2bd9uC7J00FZzq
# mb7+hpgFUJwmyzhdj697nMJGJv4O1BTjBfD2ZQKz0dd+2u3tusxjlE3adP9xHC+XukaeoMTJ7f8F
# hLNmVGyW0HH4usOjXialGLZgZCGUy+jEA7/pduF3pxWYH0SInkVDRLRsriZq72BGEgHJ9J/SctEI
# P5FeI5xSEAI+6lGo0nSq1x3YloT7GsPBY1s8Cbeh/gMamlBtPfHHj70qhz+edXvb8+BQkRS2gHKc
# ho1SpdRGpmaFm3tjlpSAiiD5hdZ0w88kNcDjIhi5Oc88cc4St2sydr3jmiR7I5/utESp5u+XID7m
# t/RVz+NOmwIkQVM/tyq63+erTXkb0A0zwM7rhJSIIKFU5CTB15/Rkl9m5SJ49dXzdpd0P/zWOxoa
# bpRCzZsUlRIQx/O0RGERVEf2gzfK4CUq/mNeKwIPymNpvGyiUO0QCUiUizZXJ0ym/3FEwpHLWbom
# 5GZlG3Y0aNSR1MoK4eEeo8kkeVu2nYQSUqDyNSfgsYBDSu31doWtCl21aC6UUUdjRCZIaClS0hP4
# 85THJAYtSHn82OV4IHDnaGkAjfT17PH7dvN1qb8cRsQFqQW0cVmnRFTNNxZiDmWcdc8Z0u2wKSsf
# Mbo4iP5O5RGCBY+VyKwbaT5RJQTxKmV6WOZO966Gahv1uGBHpTUBKtBK7wki4rd//KY9S5bpig6Y
# UWxDPEN+TEtAAI0DXpDIM3MLQn+8XvbTPxX/H4yb8qv6/wz73U636v8z7H70//kVPumK5Ll3wT+m
# Ceh0s/QaFIvrq1YA4v8VhusiK1R4tdmm7TcpHurqGouL+TJ52wqu5e+raZ4tl18B+S69isgx7Zr3
# ueRo6bHQJ48tMnIleMaJFxbp8HODZxHbNYuYaMeCfxmW4fvorWCKIinsSNDuIs6xkSIpX8lXPPZ6
# ka1WMF4oucyK5OV1kkPzqLWX6fxWz4E8S+zxOw5GLXNq2fKt+S3XwN6qMVu3jFmk5RnrWo5crYcT
# KR89GJIZ08sfvvr8ewTXEqTX3ycwC9aRvssz3EthQWcwWpiWTthuoJ3k++QqLYA9E0Qx47t0uSys
# ziS5kA55z/r05fPvP0OBxg5q9UQyX3zz8sXvXwVkyrVuldoBtClYGdk6da1vPv/y+Yv/vLeWgp5f
# 6eK7P376zdevvvr8s73V9QlIu9rQ959/+fWrH77f378GxXVXV/z0+Wdffr5/slINyGB2lTiVv/j6
# mx8+/35vZZDzgUzsSi++ev7tfV1OBWnaLHtYtdFHgJR22EcdL79Pzddvs0AyhFRDulp+ZnsC/pP5
# CsW5mDITquLKW/Az+QsF1YGEbvjRuRpZOsXDtqDBLg4YsqMV0IVHPu+7vmqEtFv54UHJ9YqcCx4D
# vuJtVZDK0PiK/zUjZE4XeGO9ATIj0PwFtdngllXfeJHyO3G3alygoR0IZPqWep6+jTD7AjlOfEW2
# zYauyAHeP6UjcqhKFYAnNdwA8DD5dynI7EQ2qIs+0lowrde3oJA21vAfS4ZsV54lE+WYQvWMGg9Z
# nkpGUZBQI+NqKigS2oDOzl1xcy5HMqZjKm2fI2MJ3dtcnddYkhcbEu6saSirb2PlOFQCe9+yZymb
# R+O3qOvQ9/kyg2VYFcFhMMQd05ybqUpPg64eRfi0uwqrBYbGrKISAQm4pPL92+a6f+lTSmLHtsWN
# i0L9BWKULvafoBia/klncxKpK3bpcaGxAjUPmXTjanm7AfXtOl5uAZtRJ0zRJu8cOPM+CtgJbV/c
# NDrN6CreNIbNCCTiVXGB8TVA2HaQt4wofEeTloxXu4Hko/rr9qGTaJauQEHhXNjY7R5AdV3j7tBQ
# +TRC1KqybFmmmwYP1ZvWm+R2CkMj98ads7DpbdHoHqte8dvmbaNfmdefQASDfUkn8KToDC2ZNY6a
# EYdIaXTVNw0EUl8h9QodFSXIilQnYBEX6HYiaAMjzlwUySq9hA3SB6Y5tFPgUB6c9uyzTbKmLb/O
# s1mcWqzjOutIAh1bar2SG80W1RT5B3+yBNSApSAHtZwYivY5GBuXMk0uB9g+mmnp/LUAjqjc2mpq
# sWObf9qqHXRZ8mm8I2e1kXjyOfYv0H+z2e3InAZqQ1uvZ+xsjBS2cQTt1jhJzYwsiathgotukuSN
# trEhH8U67GyGTJQd1lRb4vgkqqypo1qLqDWophL0sJXLlL2+1Ml3ZIxFnyR7dedoCWNB1F5Y46I7
# n0TsMwUMF77r41z+SYutl0tjj2eVtZGFnKIeggDC/m9mXEk7s83pm+4Tvu9y6zB+PbYVvc4X786l
# B6a4L/EplAY9iOLa3NHTmzd0Fr4bLOw00V1U8gA6wL8fB10cjhbNpSAsG7Xa0m3d2cxaJXocCk8x
# /pCQeSLXkm3uni+uyF7ImZNoRaWLM8vv7NzqB32c+SRNi9aEy9rQjD8IvBNoeFSzNSJNAU4RSfEw
# HCqzKWjAFGTs7LNkHuPZxRQlvICokWUNYF/JelaQ2sYywzotGxeiFU3fKjIrFykgEo1c+YPj1QCh
# MMp1bHn1RQpS7SDT1vEiKOmUUkLnvo7ynbnoXkS6zq4CwH4xqAbZ1UwqAg/PDBRWW8eBGHcacg4O
# CCoNwDxJNKKOKoWugUpbbKAL3lt0Wr1ZN/jMgt1+n+lbDIeHwVeoFAZouUKPDpAD2VSKSImn4NNs
# A+CMgpfo4UTeMxy5XA77C2YnkbRHktyTJ+aahJkFKaj6TMRSWhVsDPglfaqUWhy1LsQWOsX3xAEI
# aAHvL5Q3GamaRQConq2npELDZGLRm9UJGtniAA9E2k/ZP7RA0VutfUSU8+ctmsynaOpuodQAYymX
# rM4icrbUATLIGGt1yKAmj8ZTZRKlFsgdHxqpMX4qcKny70iMGQUoOgD3RO2avDpUwDsQUxO2nG+L
# W+W+qCDEnRXcWYvblD6NedPBxGfjoIfMlopG2Kb5BT3xWbfmu5QutldTwRwjuGiuzLT3YCLO2yAN
# t0tA0CiDQLdxhcsQWOzzHZomwKCcLqwGWb6gdWp6rWsY72razAtbnuN+uLytYLhWCMfBZyCURACx
# 6mhn1KMu+thoE3aXk6CPigQwYcI27ZBBJ4Cw6EfB34Fyoxpp0+I0K33JqjiAcZem3bbSYT0i4ee1
# tBZUlp+o7wYB/Y/ILNJlWt42SHoQa5d9nMZSBW4/NIKbuHiFKU1LwgrcrGDM7ts2SrEB4msKp+nw
# SsrGZ+aqqSjuMrsVyYYHZ/nGWCNsOtKA9kuWW0keXzK7E6MAbfN0AMLvqjXoYbX3Z9326Xnzt3IE
# IrWd2xgy8MMf6aG8xr4KhMjcEfJ6rODCUPmG4XG9pRuzGt9o2s2wol6tLGsVUIGI46na+SjU7VEE
# LN2hTh+wW+KVGFdEVgcd9iCYmYwluO3GB3ORSJyuDE74sh2DeORUZsdkRpN3LkX5o6TYoc4giYIs
# gwq2UzGn2GSnvcgQiWCkNCJ9HMZv9rnTsmRVG4u5gQlbVtUlE7cmeVJrP7OG6gp9brpPbJD6FKja
# Ft+xd9RQi29hjBRQlU0SwMr+0srbexJZvvg8duNOJ/uZoxVpcWKb4z3CL8imSKtorx5fJEpMuh6A
# O2tL7cGFskYjsvQiRfyhxox8bcvWHu0/L5XtTaGVM1CNVRohGP+BkE2HNWI6i1haUOefSlTXFWtR
# tnZ5kS5qV1cIRq2ikBq1O3JmaFaYYcMu/HYJWNvdizzy4aJX32yqwPJStOujQ17lho2jSzZxwbNt
# jv6j3k0GJkDyKkhBaTYbM2y9tJnePanDq2Bs4KELvGURPYrnaN2RrViLMUaoYiDCAkpjTW9v1fvp
# nZKL7G1XibTf83UEGNY8vRKbJLrwoBREoi26W9OWhEbLFIPmZCBCkWs1DKXAaybxkttCQzN6HhRB
# A6QLyTJsGuXfbJ3oYk0AODrRlyhFa8EYJ49C8TLL3gBTIWcvSwbe5CkauM2Gf0AlJpGtsSuxll39
# UKqDdXLFV16HdxrZofodOtFyd0gaFmHYpdx9Ra2gEuFt9RGbabGttiWWbueIqc4Lz5opsnanM6AB
# uhMqwvuznWL0U/SovrGrKodLgp6m/Lgkx2BIqggpcyW2istnBbTvcG54xqugLNQrx2p4vDAKwpf8
# 4qsYctHwe2etB02oMW/eWbKCdFzpb65lVp5LZXFVY2TZk9LuWrPTG6MyrrV0ZZe5ql1PW+Fv1aIF
# tdlUiy2UzEvuHSM2uGwrqPP627f6gLxLDCuJO7TAAvg5AQP4WpaJ93LGl/ooPRKyJSbBX13wOfK2
# gvSVLP3ErLGaITkSSv5dMNJj2rEM/P2KvoMwKe2iOCkzaN5pVpSg8ZoNUYVriSo0VFwpGPbvQsTz
# +/i2DUfLNmtVVefnaI+nvaKxwjZWEUtR5PwYIk+8DZvUhWTTnRWn/VVaFKwG6NAPLZ5dUIkGUX/r
# 8SX7glHsgYrZDW2A7+6sABFINQIK51okAt2aK+VVTZSV25OBmsCeiBNku6ilFGOTsq6/dI8sDnjP
# PTSz1rYwTB1aHImIg4FaM8y7PbD1RqkCPDDvUTN3b5f6VWYg8pZ+4ACts86SmaXIkbGsIUhMbt5A
# 2RaVO0K+nqnY1NQFNLLa0bFoo9TCUucX0G/QkrRforV2ky8qNlLBW1omjsSQ+GhrSOdsFSF3WZ27
# 1EP7r2PQVLynSj1ykERygtq6bVPP3yAd6Jkmt44gQK0ZCZl/GqHA7pPjUaAZzlbiJEsbzWhpdog6
# Npi1Tc+2v6i1xxKKHOde+Ym9yendnQo1BbJEQjvnyBmylTQruqPAVOblWh6d7ZclZximzNaxmVBU
# CC3U4g5RZ0NpWngqy+Yanmyf6+yGHK71wZQZib7eICPJLW6DhxMkpLF6K47+DgixiOldSkiCjQZu
# Dk3Kbq5pTcFY/iq8CzFQ8S21tg7TqiCbU1SYlVmTHU3bIo7bvuCI175T3unEWnK161ENZ4Mn5uDv
# 7paJjJgQCnICI38JKQTD2PPIcltN2FlM+Bj7PTXZv8NLNd5Qku9QM3VFV79pUHjhRw+PBA46QBaJ
# Q6EO7qvmfE4xUfah060rVouJ9uozZVwWSX6dkJ9b4e0gLsCUwzj6ShnGzW5WTea7joiLcrod6uiD
# 2PaKtX/PulZvHqHKohYwrzV6uVKIacsRTwSyWJPzFlUy6FC1CFlnorg0Uk2lNe+z4hpDMZ7uV8ti
# EAWEg492jtnJsiApHHdacXcSFYOgJNOAY53ybCgIB44uglfi6AuhnxNLwcTf8MMh2B20BC0iWXTB
# fg6QYCN5SmfgKhZClerutYsTPpt15PbYvse8ScGqWb2L2nQ3p4N0Zne828aKHzkrppFPgpBENLIl
# IHbLcE3wBBOehbyQvs10ER23pMyCv/7rf/nrv/53cmlig9bjoGtvu2rru7No1sGogyqwXHldQwoR
# TX3HRWbTqUI/VpUMDLXLDmXULJK1Ai6gvAMK2lT9nZytzroL/9zJ1HYam9Tt53jLhPd7b2kl394U
# GyqNGJAyXY41MCx8xO8WOOoqNpsu7lgQua8mTMVJ13ZOGseu5XcXtOlD2ixDDZ44S2+zvuZO546R
# rmRzU4//2Zf3dGfs442H+nLk7h1i5Hyd9MtU9GhRg72Nja6B61/WYmkIVDU4VqDwJhlfZp++bfog
# 0SSuxBc6dPwHSJCtjzBWKz8GBt7MlYFWLPOK/2kpXw3MPWS6z3/Itdo7Wx+b1bANZXQRZxoji6hD
# HkcYngKK2KdCChNGgT6JdMM4OQZwqn7O7NwurOzvsuTqJJR7m0hgIJwlXRrmIJdmYvrOuDYhjIJ2
# 1zntY0Y63hWER3YbPqKbRM44dVyeSaC5KnTQcfTnel2XuzVm6wdjx4ehhWNd+lN2WbXOI6pChriu
# STwg+Ebxg2QpMd8RTvSPEeWJHoQ5tYcIzfsPF+2T1LuHYRX36jC8n4xlTjglnJItxiCICEb67JhH
# BV9M6oFCSjYN6hJ618OiWgZyJR+sq7N/ErBU5C7VkTkC4qNuJ6ka++yhXSrZJPwBikngoDjPU7wT
# SGc7fOYhlESh5jYUqXMWVvijAMtAUOD3xJlQ04Lb2As/ZZYPGDGo6ffxPDdGm2tAhaRseU2b6oHW
# hTQBHFTRTosqGEKQup9E1p4uUbhwk5KCZl5Wb5APZBo8pVnSSVuNV0dlOVisIQwji6hqrukv04ts
# u5yt//ov/wO9CPnQiuM4KRkRVWfsg9woQgcmCKefyhY1BdkuE9igP0Il5L7cJMwp9cicwIMgwRZJ
# ooVgRjxmoaE+EtZ3UDzJ938qyVePiqRf9Nxn9zXolTAwtEarllSJBZMqmXuwrrhJ68ZlSqp514fc
# bAEPUY8dfi4Wg3d0/rSujc2MuqgKLfQTzEochYcHUXGOVe3zQVjB1OcYDa1QO77ozVZIP3ie1QU7
# 1aqopvQ9+XNLhz45t5QXnjyZ/IxRyJKGONbUrlOwHNGZDJdfr3EXLm+VXd8Lm7VzcLU2fu03h3Wt
# YyJJ0KddAGJXvMdVdWAdjE2wHj0v53jDfp7ZrMY7jJeBRlcOIkNhhThy0qQSUYYyVWQoE16GIm6Y
# CWhLsuqubqwmwpMMpYWtVw9AqnUPOLJO08LYB1oRZR1dK5+gRY2VD4tWrIhyQcGOOtlQAwEua59g
# MUE0VcmDsWw8crXdVnX4HqRlJSNS9xSTHfRdJWoQ9tbxBlgy0/0HWYjpONUxBvMZq0exuOX6+FV/
# cOB5wGels7wV6PuN7qBaNx5ClWS1g7kQbc/2RaiJQeOM0j2RdsZrO7ZqzwM+0dVAP4Mezy0XY7uO
# DrYmzsZWA3cPwGA9rYfgsClcwWIRZ2H7A95ErxF4PFbNxdandekD5WO6jIvyBXupe7KhlYPSgaqq
# DcAG8/mKqkFZSwJUnjqvOBSa8oeHanmMQR8wetbyNgpIzGTvfgoTGs+u4zUepvEVPA6yX1C0CCEp
# yAOqQmcbVzu3A9rrKwM1spa6SqBdljjmrJz3+p7XvEa+FQLxp8Z7dCLuoBUTJHc0xZktKx791bsN
# 2q+vxu/Y8u3fpXKqS1LelT28J3cxh04aD7ucp+8c6hbSWcO+Ct6Wa694A7DfoXt/3e6ue41y008G
# oCGw69qfksvl+h96e0sBuglosi25vYz4qrDVunVBsHfPBUHTpBXTFBu1LmFSm/R+dgOfpngGq8T3
# Eilt933DZjTd5kWWX2yy1IEwNJetL1bZtkguAMXQATaZYxAafVW5iQWmyxSQ3LqFbE9R7nLqCYRf
# pTOKXhmip3jIYjCLzSxrN0Bc/rRJArPYRvDe6//538ELcfDjwkaullJ0BdbqmbFDNyH3Rl8RI5Lk
# Jl0gHdGtb3LuTXK84dc9agUG3vy6vAVrdT8zpLmGTYPyV2n5PVAiCT2lu5fes/25uw5d52Ke5HBV
# iStExSZVTysd4okK2iHjSdyiX5Y+pPyaDjjH37DVAyfaD0pCTYYvgfHDGiKfw3WUu2f6qAAVUMj6
# 67/8L1plDF9m3930FHp9SxmDrJn4Y3K9V9/yrRpmSg5GjqObmAB2Z69fH54/lgh2EheJEw+BA2Sb
# RpPBoeDuc6EbxYKce9Ddjs8wFAu6WSTrxsGBCpGlyY4xZMfkVOnwU14gwG3EY5WM4a+99nGye1rX
# mMvlKC4CwUdaZkmk2i4jlEGBShd8Y9vhG3ihW3IFD5UTYWWpcfl9lGha5IIhuZlYphx6hL30OGrI
# 8isKo0Jfv0WPMM9RTT0nQvdwq0+HwARJ+rClRFx6q73HzFYYQDf8QISltarrrOoOq6VTqvbwDR41
# VJbXbzhWgkmFLiFxYkd9M5n0Zg/5i1Fn4T/jWOC7RGTTBZVg/+RDGQoqG/fzEyxVw05WhdK9/XCw
# FNQzaHNmpKJ6StGV00eyBOGLlIhVYdVnFcYK8Tmh2fPLJI/dSA64TqjUcbZjdkvJ4ZCxlPfRE/fy
# v3WDX0kJD5MtYN/Uz85QN/ygUJzCZBT+6wK4f+iNZxKoDKjIT4Zc68aoqBpr3yEtVYJ+cXfWHo27
# FEZD2tGQ2ffUbqZcxHE/67XcxtRpjXC/66oEhaTZVpShLJaGO9ogdjjlEctZKG7dNk40NNUydHs7
# IylgR3K9fbdgBQLVNp8DneqWfXHHDc7Ae3eNgGPEFlbcjE3Mefpjh6RZ3SU8rEJQHFdkkd3xLyxB
# cCBi4D0xIixrjLROVhO8batlLpXiczp/emafIT4oBtfKZiASVGgkL7e4tb94UyZ06Vpz93v2w1JT
# hPMdu1Ello4VYWPXThV+jQ02a2Ys/KnSV20oEVzWQX1MFB5Ed3eEFOlWrY3NOg1bDH8AbUvbbSWS
# UUA4C+yZGOA3bPMhvR0VULSSsuF2Vq1QgybMHah7zRrsIC0CkGbzb8P+oWoPmedPo4ReLTAtbGdH
# cW+YWiqyN2qALIEoJxBKFGiYPkkJIDD9QcqhIs8vmgm5SIFyZy8h26NCusdC8XrZu9SLV6KEZHl6
# Si2UufyjopOHNZ2RHu7qFr6ASFv5biTGFTnZi7g16mdViQt/kLiz+AI3nr/FKW3DChHRrzEto+Db
# 5Cag2MBBnCccIhOfFkg2MWzraFgJd2CErfBS0DAOCYr7Acbxou3AJuvHuEZWyV0MqNKuCiSKLasw
# Y37jf/2v/800LxUqHIRzTejiZ3izn1ymk90ytIPJfgvIrNfJTQ234pIcQfUndyTVsRf+ih1V8Enr
# hgcsHJKM/4HqQajMdE7oakv+xzBwjTOyonK8NQr9e659WOXs6SFagS/JeDtOrwNcZmHzrYUtsZi9
# 2kgqgz0xnxyJxLXq+JS3aPT6KuaUvZV8gMBAFHpcK9eqGeFAyDh87w5ca2KqE0frIlIxw63vAaZ4
# XDsux/pkcZvdiCo2GudIw+eJjszK9j4OEENSK9qjXRyg9dY7l+xQOLD5Mru5uL3gypexY/xiYrDG
# sYMCYO4DkniP9yjLiNtVCSln6cd5fY5t7K5y7B5/3kMUNpGxBRL1C4ypaXvyeBYq5ehE5SyPJnr1
# d6OiAGqfNMdjK+fbEp6pn1uyXw7Gp383/F7uuR3OQFv2MfAnn3ErwykqQuT6CTkvqR86piMCrJ4M
# UH1T23GXMy1Ifcdbl2b/TMLx63BD8ueizC6QYhu2U4HzBu6iio8qUmdYIwAbZlTDCAYa1zWCvhUE
# RYrFfUL9tIZqKq2JzC5Y4280LiSMJUeSfFeZ7rsHTNi56hzcBXcuOSIWe6vtH7jHU3kVxbiP4tt5
# UWqdLNvnfBrj2GUVJDj2Ie6gCLeJjGnYuBbrVGMneNAKtblyOvMDB/YGRNsneqd42KnB7nMDAcJO
# /dbK33tyoM4OKq3WHg54QvUuMa/28GDXiJip7zk5+KCzA7nHaAW+oOWo1Zw2EZ/r4wEBosrEKLf4
# 0zsG8FWO+C2GgRwe1YSfFMYEkxIhiEMw1SrBfNHMujl217RP19e4+H6IGXYBSVYJnqOvyUXWBDVo
# 3Rv25eeO38Lbirlhwp4CNbdbdEgZiilDUmEluAzfmHUjnLm3LR96cdNxJMYkdvq2IqPVel6TU+PC
# d/R9wMXLB1/ysdzerbGY0Cy1UWjsBohBUsAAE+OafZrds/Nav1HpvMZ1VAFgTJ5vU3M07hyDOxO6
# z2PDu7G3wwe74mqlq8iJk+fSbm/rVXcMy0btmbX5Jv5ETe1sTwxEp0rz3AuoYpurlLOt7bpd95Ru
# 1YH7sQm8IqDnt2kNSNxrCeSkudNfX124FdEN/Zc0am+WcQlLtWKbGEw0K+j9P/JK+EM8JWMG/QDF
# G3YTHVTIapTOGcYUk96943sp4aJrBGlcGnw83T2U16KLFqfR0tsjufdUaTCulH/ycBMSbLbH92pI
# JxXdwz+5PW4Fxuq7RxWSPvZoQ8N7tSHxuLyUU2C/N17yPdL3jvGZdVjgSbnof73+XgXwgw43dmz1
# uzf1+kN+YxbCI337DH+33fEtLtKgZc7Sfb1Oc9lJncBGgeN9ebqq2p00q5Kzp9ppsZWaJLEVv2n1
# i2wT+F9LU7l3e4dK41kffDnrnDcfaLBwjmpEfcQB71aHwy9SDvUoGwcfoz6pMhn3/F5fSm3UXFhs
# yhGjH1WLg2qaOsa/2t2AKvV3Ovo6u80G9xoihapHbkpCv0jwVnSrutueVjCyc1NO+exPnDenedpQ
# cOdj06ABmUK1RZ74LqGVG2vVLbVyJcyeqLMV7ZksP6997xx5me6Zoyn0E+fIwTSojO1iyhKTuk2H
# UUqoI3OtDsPeRFHkoFQrMCg1khoY/sYpxDLLXZ2+TfyAJe6PTy/9B/9U33/KZhG+7vwz9rH//SfM
# 7FTefxoOBh/ff/oVPsggQ4pDHupw/yxHYNivkFy7MAdFn/Ajuf8/96nQv/Xc08/Vx3767w66vQr9
# D/vD/kf6/xU+5k02ujf3Sj2M1fKeWK5/fUxeKWC5iY0xVoxdJ1dbDlDCdQJQokzvXwazC+B1Lx2A
# 5xt0FRgHEjvtGX/Z9Yiy6OJJjHEtNzG+RvmM/n6I0ypM8/AQXShF/Cko6Ce1RqFE4+UyCp7jsTGe
# zGMAVnybeYPOJSCJJilF+qVO975lvSeIpv2sBnsecmT3+x/BRiGN7zZZfsS7Hh4Jah9e9p/Expm0
# 0TISl+P4ssiWoC5xDvrZcnSl9izNP/C1bOtNZgqRIUvdUA8sN6svNYff6yexLWeOylvNKkqaHfhx
# FFTav7Of3dBrs8gKkJI5qKy8kWStxjZfKlyU52g1Bk0+OQec6jZBO31ilUf94/DHxqIsN8XkfVEs
# 3gPUmqPXh68PG5PR2Y+Hf3/+d3/fnDRen529nsXt+ej88evz92evb6L2+eMmFBnh07DN5gTKR4+b
# vz1MOdg5jMR6DqaY4p3hA+wOLcaQGaXr6XI7S4pGODo8DDniyuGP0PBjaHg0kkeOsRmVFbf/cj5i
# SkjdXJgAj3X0ujh/vHu4o8bZj69fn0d/Vx0n2S3V+GC4O3ASwY/8AktOEHxnPTQsQgWMwxyV2TfZ
# TZK/iIvEfpYHOPp6xha2dwRpkF8Ggz5gKf6CHycdPAspFvC1h69vwxrA19NB9yS8M83IzVHoFXTw
# vrWM8bYENpmWt2Tcg4THQYMKw2Tor4TXokGc4ai75+5Yz9GUOKKjr4z8d0PzQjfzKXvOAzXnHsxZ
# c64fXx8+fg//fnt4xczLMEF0WAKQO0/JH1C7QFrA3ba4Q7XxT3d+LkuP2dWX4rEmLwKaQaHZxfYS
# Y+cBBsk4ibPtWAg5LBpbECO3a5w3VLOpU6LBhDmRGoFGvZbGsXepH3lsGRCYebOKxHu35236DwlY
# a9F2tuEXuO99X/5EhcOW3SYtyp2cFOeGjBEb1yuDNfY+SR++iNfrjF/ykI0IGypCC9T8WPJY8zVq
# VFibYkq0OR7qiLCfZhlsjWurEW4XL5xhaxbPgLW7StchHrmo72jfp1LWO89d9E7HROB6lv2fowdi
# 0969nP1wAvS9Sso2sAzeX8KWDNAGYHX7eDD83JAHzOmFojXLr25DplMuqEmGf7JZRLvx8/s2EnPQ
# FTqAhxKhvn8dXcZ50tRSS5UoyIJJNLEvWDPTCUo7Dey3yhCofbqIgWXomIZjO6tw1g3rsoY56XBu
# a2DLTG34fpCODowAF8kHX3+fz0kWkubkFaSYo7LnqwSfr0rRdQXSYJmwKX1+lScwugJwOQX6wxgE
# bG2Mgt8nycZ6pJ6P6mK8OLotsKv8DQaIrOzgXkxFFavNC6u4TK7i6a2c4/GP79RrsZTqvB8mwQT5
# mr1qUQcZvGvpc0Q3n1LvFJ83Fr8DVQSz6uP80jDti6z+qwpoZOQLwUHlwYVa46JBUnKBSGYqgopl
# XFbyM4JDee+oQLacSsZ7smG2gpQk+TPnCA9Sz83DnlJHvQIvHUcFRlhoxK3gklpoWB1SBNbYHABO
# JsHpKT7AUCl06RdqetA079wpXLtDyMognBD8Ouyld1JqB8aof9YCq1M8BQlJrw9F41ICPlgxxrwz
# WsnXsrp7Biu5Vgh0nS9pv/udtlRjSXoR1ylHKdKO2prtfHnz05u0P9HA1BCoVCI2qDcfD7TFWoXV
# 1YiusesqWSe5Ou1uGGKx0p1nAhVjxdAcSPhjjiahX1IABOLYKGN5HsB+EwAyBGMFXWkChWvQ55hM
# VAcN9mxAhwpmRGgst59fdGKQ6mfrLNw707i3OrdCouMlvhT2VwFx00FCK76fjlKqgv5hvGVJbJkA
# r5J5ZTKbfDyuUF/dEKf79xK7FiP+guIEUyf9Xh58wyR8/30V3yJPh11MMyOiuOAb9ExCfsGNFdvN
# Rh66wzAqaSyPxB0KY2WfP8oHfRnRB4BDYd7za+D1sB0UFD2J/QJc4DF14NvGEgrjDNbDDslBlZoc
# zJ9BwHEUzpuuvCHgDsY2pFSwRN+1Qx50VX1K3XvD8TOqqdMjarzGbwTIIc2d8B5UT0lmHMiOdCN6
# 05Vidpn+aBBcpn4QEhzIM+lwHy0FhpYahRfu/yqPVeQRiRTMc8ILlzb/RlmvQk9udIQCBQlNSOTC
# iikpOj96e4EwCB3FU54B4LiqeL1T/dDvCRUmeAw9fmvtBx68qq3bjJwrWgd9UvgAs6Fl5JZ2sDbd
# MIX6Io5tMQ9PdtDHgno0mkdrvqKqj4h/Em+RQ7em8Cz+6aDU2LDAhlozxQNdGZTlJxZjKhSiMA79
# PfFtDxO1lbFMe+LAtmy4iMX6YP78OhJ7VynuLUfEBvOFlLO1TVSmcg3m24FiH4D7SmYW9BAZzOba
# KgpGMbJg59OIGVJLQ65F4262rMnuMBc57mXqrQtbdLx3p1hZ24OEsL7vzQwSBy0/L16+2q1i5eOG
# aI2as8oLN+hRMduC1jiNS6dA7XClJxmuMy5WEXkP4xsMVrsU/0fSGcW5uJdshqsj3T/P8/g2wg2r
# 4XXeClaMrDwEICo9efIwHdn9W+PCJ8GUUDSSh1DMOz8qi9UlxouRfkNYYfs9oUjVnoySzCPttSox
# 9JUMLCJwrJwxgMd0OyTwXnpJ8Cdmr1lyvVsmL7LVBjZvKCi+tFbzLAYgOORBIwFG9UUjdmsNMgk0
# EZPCrKLYtfTcO95jzNjLk4/ngx8/Hz8fPx8/Hz8fPx8/Hz8fPx8//64//xdm+YzaAPAAAA==
