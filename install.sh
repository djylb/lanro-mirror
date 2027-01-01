#!/bin/sh
# Obtain the pinned release script independently of the archive mirrors.
fail() { printf '%s\n' "$*" >&2; exit 1; }
private_dir() {
    if command -v mktemp >/dev/null 2>&1; then
        mktemp -d "${TMPDIR:-/tmp}/lanro.XXXXXXXXXX" && return
    fi
    nonce=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
    [ "${#nonce}" = 32 ] || return 1
    tmp="${TMPDIR:-/tmp}/lanro.$nonce"
    mkdir "$tmp" && printf '%s\n' "$tmp"
}
run_installer() {
    if [ -n "$user_default" ]; then set -- "$@" --user; fi
    if [ -n "$elevate" ]; then "$elevate" "$@"; else "$@"; fi
}
# Keep one prefix for this pin. A Range on a split mirror is relative
# to the current part. A server that ignores Range sends its prefix again.
fetch() {
    case $1 in http://*|https://*) ;; *) return 1 ;; esac
    skip=$2
    : >"$d/chunk" || return 1
    if command -v curl >/dev/null 2>&1; then
        if [ "$skip" -gt 0 ]; then set -- "${1%\?parts=1}" -r "$skip-"; else set -- "$1"; fi
        reply=$(curl "$progress" -fSL --proto '=https,http' --connect-timeout 8 --speed-limit 1 --speed-time 8 \
            -w '%{http_code} %{url_effective}' -o "$d/chunk" "$@") || :
        case $reply in
            "206 "*) skip=0 ;;
            "200 "*) ;;
            *) return 1 ;;
        esac
        if [ "${reply#* }" = "$cdn.001" ]; then origin=$cdn; split=1; fi
    else
        # These clients do not report the final URL. Ask for a whole file.
        if [ "$skip" -gt 0 ]; then tail -c "$skip" "$d/archive" >"$d/chunk" || return 1; fi
        if command -v uclient-fetch >/dev/null 2>&1; then
            uclient-fetch -q -c -T 5 -O "$d/chunk" "${1%\?parts=1}" || :
        else
            wget -q -c -t 1 -T 5 -O "$d/chunk" "${1%\?parts=1}" || :
        fi
    fi
    tail -c "+$((skip+1))" "$d/chunk" >>"$d/archive"
}
verified() {
    input=${1:-$d/archive}
    if command -v sha256sum >/dev/null 2>&1; then
        got=$(sha256sum "$input") || return 1
    elif command -v sha256 >/dev/null 2>&1; then
        got=$(sha256 -q "$input") || return 1
    else
        got=$(shasum -a 256 "$input") || return 1
    fi
    [ "${got%% *}" = "${2:-$pin}" ]
}
transfer() {
    origin=$1 split=$2
    initial=$(wc -c <"$d/archive") || return 1
    have=$initial
    while :; do
        if [ "$split" = 1 ]; then
            target="$origin.$(printf '%03d' "$((have/part_size+1))")"
            offset=$((have%part_size))
        else
            target=$origin offset=$have
        fi
        fetch "$target" "$offset" || return 1
        before=$have
        have=$(wc -c <"$d/archive") || return 1
        [ "$have" -gt "$before" ] || return 1
        if [ "$split" = 1 ]; then
            start=$((before/part_size*part_size))
            end=$((start+part_size))
            if [ "$end" -gt "$size" ]; then end=$size; fi
            if [ "$have" -lt "$end" ]; then continue; fi
            index=$((start/part_size))
            for part_sum in $part_sums; do
                [ "$index" -eq 0 ] && break
                index=$((index-1))
            done
            if [ "$have" -ne "$end" ] || ! tail -c "$((end-start))" "$d/archive" >"$d/chunk" ||
                ! verified "$d/chunk" "$part_sum"; then
                # Keep earlier volumes for the next mirror. Only retry here
                # if this volume included bytes from a previous source.
                damaged=1
                if [ "$start" -gt 0 ] && head -c "$start" "$d/archive" >"$d/chunk" 2>/dev/null; then
                    cp "$d/chunk" "$d/archive" || return 1
                else
                    : >"$d/archive" || return 1
                    start=0
                fi
                [ "$initial" -gt "$start" ] || return 1
                initial=$start have=$start
                continue
            fi
        fi
        if [ "$have" -ge "$size" ]; then
            [ "$have" -eq "$size" ] && verified && return 0
            damaged=1
            : >"$d/archive" || return 1
            # A prefix from an earlier source may have been corrupt.
            [ "$initial" -gt 0 ] || return 1
            initial=0 have=0
        fi
    done
}
download() {
    : >"$d/archive" || return 1
    idle=0 damaged=''
    while :; do
        seen=$(wc -c <"$d/archive") || return 1
        try_sources && return 0
        # A connection that stalled keeps its prefix, so ask again. Without
        # one, or after wrong data, another round would not help.
        have=$(wc -c <"$d/archive") || return 1
        if [ "$have" -eq 0 ] || [ -n "$damaged" ]; then return 1; fi
        if [ "$have" -gt "$seen" ]; then idle=0; else idle=$((idle+1)); fi
        [ "$idle" -lt 4 ] || return 1
        sleep "$((idle*2+1))"
    done
}
try_sources() {
    while IFS= read -r base; do
        for url in "$base/$archive" "$base/v$version/$archive"; do
            transfer "$url" 0 && return 0
            if [ "$parts" -gt 1 ]; then transfer "$url" 1 && return 0; fi
        done
    done <"$d/mirrors"
    while IFS= read -r url; do
        if [ "$url" = "$cdn" ] && [ "$parts" -gt 1 ]; then
            transfer "$url" 1 && return 0
        else
            transfer "$url" 0 && return 0
        fi
    done <<EOF
$urls
EOF
    return 1
}
main() {
    set -eu
    umask 077
    case ${1-} in
        lanroc|lanros|lanro-desktop) program=$1; shift ;;
        *) fail 'usage: install.sh PROGRAM [--version VERSION] [--mirror URL]... [--file ARCHIVE | --uninstall] [service options]' ;;
    esac
    system=$(uname -s)
    if [ -n "${TERMUX_VERSION-}" ]; then system=Android; fi
    elevate=
    user_default=
    scope=
    json=
    for option do
        case $option in
            --json) json=1 ;;
            --user|--system)
                if [ "$program" = lanro-desktop ] && [ -n "$scope" ] && [ "$scope" != "$option" ]; then
                    fail 'Choose --user or --system'
                fi
                scope=$option ;;
        esac
    done
    if [ "$system" != Android ] && [ "$(id -u)" != 0 ]; then
        case "$program/$scope" in
            */--user) ;;
            lanroc/) user_default=1 ;;
            *) for tool in sudo doas run0; do
                   if command -v "$tool" >/dev/null 2>&1; then elevate=$tool; break; fi
               done
               if [ -z "$elevate" ]; then
                   if [ "$program" = lanro-desktop ]; then
                       fail 'Run as root or use lanro-desktop --user / 请以管理员身份运行，或使用 lanro-desktop --user'
                   fi
                   fail 'Run as root or install sudo, doas or run0'
               fi ;;
        esac
    fi
    d=$(private_dir) || fail 'Cannot create private temporary directory'
    trap 'rm -rf "$d"' EXIT
    trap 'exit 1' HUP INT TERM
    file=
    version=
    : >"$d/mirrors"
    uninstall=
    value=
    # Iterate over the original arguments, keeping service options in order.
    for option do
        shift
        case $value in
            --mirror)
                case $option in http://*|https://*) ;; *) fail 'expected HTTP(S) mirror directory' ;; esac
                printf '%s\n' "${option%/}" >>"$d/mirrors" ;;
            --version) version=${option:?missing version} ;;
            --file) file=${option:?missing archive} ;;
            --) set -- "$@" "$option"; continue ;;
            *)
                case $option in
                    --mirror|--version|--file|--) value=$option; continue ;;
                    --uninstall) uninstall=1 ;;
                    --user|--system) if [ "$program" != lanro-desktop ]; then set -- "$@" "$option"; fi ;;
                    *) set -- "$@" "$option" ;;
                esac ;;
        esac
        value=
    done
    case $value in --mirror|--version|--file) fail "missing value for $value" ;; esac
    if [ -n "$uninstall" ]; then
        [ -z "$file" ] || fail 'cannot combine --file and --uninstall'
        case "$program/$system" in
            lanro-desktop/*)
                desktop=/opt/lanro-desktop
                if [ "$scope" = --user ]; then desktop=$HOME/.local/opt/lanro-desktop; fi
                if [ "$system" = Darwin ]; then
                    desktop=/Applications/Lanro.app/Contents/MacOS
                    if [ "$scope" = --user ]; then desktop=$HOME$desktop; fi
                fi
                run_installer "$desktop/lanroc" package erase "$@" ;;
            */Android) rm -f "${PREFIX:?}/bin/$program" ;;
            *) run_installer "$program" uninstall "$@" ;;
        esac
        return
    fi
    if [ "$program" = lanro-desktop ] && [ "$#" -gt 0 ]; then
        fail 'Desktop installation takes no service options'
    fi
    for option do
        [ "$option" != --allow-older ] || fail 'Use --version to select an older release'
    done
    if [ -n "$version" ]; then set -- --allow-older "$@"; fi
    pin='' archive='' urls='' cdn='' parts=1 size=0 part_size=0 part_sums='' releases=''
    if [ "$system/$program/$scope" = Darwin/lanro-desktop/--user ]; then program=lanro-desktop-user; fi
version=${version:-'0.9.18'}
releases='https://lanro.net/download/'
settings_en='https://lanro.net/en/set/'
change_en='Change settings'
settings_zh='https://lanro.net/zh-cn/set/'
change_zh='更改设置'
case "$system" in
Linux) case "$(uname -m)" in x86_64) a='amd64';; amd64) a='amd64';; aarch64) a='arm64';; arm64) a='arm64';; armv8*) a='arm64';; armv5*) a='arm/5';; arm) a='arm/5';; armv6*) a='arm/6';; armv7*) a='arm/7';; i386) a='386';; i486) a='386';; i586) a='386';; i686) a='386';; riscv64) a='riscv64';; mips) a='mips';; mipsle) a='mipsle';; mips64) a='mips64';; mips64le) a='mips64le';; ppc64le) a='ppc64le';; s390x) a='s390x';; loongarch64) a='loong64';; *) a=;; esac; case "$a" in mips|mips64) case "$(dd if=/bin/sh bs=1 skip=5 count=1 2>/dev/null | od -An -tx1 2>/dev/null | tr -d ' ')" in 01) a="${a}le";; 02) :;; *) case "$a" in mips) case "${LC_ALL:-${LC_MESSAGES:-${LANG-}}}" in zh-CN*|zh_CN*) msg='无法确定 MIPS 字节序，手动选择 linux/mips（大端）或 linux/mipsle（小端）';; zh*) msg='无法确定 MIPS 字节序，手动选择 linux/mips（大端）或 linux/mipsle（小端）';; *) msg='Cannot determine MIPS byte order. Choose linux/mips (big-endian) or linux/mipsle (little-endian) manually';; esac;; mips64) case "${LC_ALL:-${LC_MESSAGES:-${LANG-}}}" in zh-CN*|zh_CN*) msg='无法确定 MIPS 字节序，手动选择 linux/mips64（大端）或 linux/mips64le（小端）';; zh*) msg='无法确定 MIPS 字节序，手动选择 linux/mips64（大端）或 linux/mips64le（小端）';; *) msg='Cannot determine MIPS byte order. Choose linux/mips64 (big-endian) or linux/mips64le (little-endian) manually';; esac;; esac; printf '%s\n' "$msg" >&2; exit 1;; esac;; esac;;
Darwin) case "$(uname -m)" in x86_64) a='amd64';; arm64) a='arm64';; *) a=;; esac;;
*) a= ;;
esac
case "$version/$system/$a/$program" in
'0.9.18/Linux/amd64/lanroc') pin='8700bba0c6cf06feab8ce67b68896987ad348951339256c3e9d651f01ca760ed' archive='lanroc-linux-amd64.tar.gz' urls='https://lanro.net/dl/v0.9.18/lanroc-linux-amd64.tar.gz?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.18/lanroc-linux-amd64.tar.gz
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanroc-linux-amd64.tar.gz' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanroc-linux-amd64.tar.gz' parts=8 size=31614686 part_size=4194304 part_sums='a444d85bc28e39832512821793c45a5e99585405ee560818b3fe5499eb81776c 63e8b4f0865c15c59624d862f180d0525eea3e5d672ae1e1229789873f7363b9 1b14fee72c4f58e5938e01a46269a14aa116e66faefa6db6f8c1cafc11b1e97f e063e37d41c9ab3a20dc008cfaf5a1259f781061a7d5c27128cda4daae96e81a 9f81ea0aa8418414d2420461552bb1bdf4338949520fbf1ae0a09c612d39ef48 7d1c813b3f6fe4b47c0571f3ce35a2e6be45cb5ced4139b6ce7d32f568e08175 90521d33a24487c3cc80dd76aff2108b872d87eb355a5a413db2fa2880815cc8 2f5f078920799bb1c5a77c2ed1a43296b07aab47cced81f05912181e40fd76e2' ;;
'0.9.18/Linux/amd64/lanros') pin='7e85ff2e79319c246806e6081cc3013aa78235f4beaac16045724ae7a9548faa' archive='lanros-linux-amd64.tar.gz' urls='https://lanro.net/dl/v0.9.18/lanros-linux-amd64.tar.gz?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.18/lanros-linux-amd64.tar.gz
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanros-linux-amd64.tar.gz' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanros-linux-amd64.tar.gz' parts=13 size=50341169 part_size=4194304 part_sums='ef2010e60546635ab8e87718cc5db082ac5db300552fafab5df2db389b6512d3 90ba24b2cc2fbd13d4343d205d36a20861eb820302f22b168058c7fa7353db3d 1a4198bb14ff4307375d3455f03ece362e18dec4684c56eedfc58030e23895f8 b3413317d51fd26255a561eb707bb541753ed20484bd286c589c380e077fec32 1a036e1ba8d7e21bca956a715c576e8e87867437ccf3cc697e9b81eaed785454 189a03ccd9791a9e22b5bb17a93cd4f1d9a75c299aa85b563e7792e1a492b27c a37e5540afc8e9a4a6c4bbf983686cc2ff59ee9bc8aefc469353cf7b843b9241 dddd46b1e4661e9a57a6f667ca36a4c5c45457f72f778f32a1891a004f076c5d c91ddca027ee9b4c30608b547e62986b33a66474ced6e9be00081cdc65ae6613 49bd90b7292cac69a8631000bacac8b89e859a4d891bb90fb3e1f85d8eee2f23 379c95873adf3c1259fc843257ef35115aaca8718cb82dac71efea07c06a0e1b 5d6b5ad76176c26a77859dc62e81f1beff25b2dfe16c7bf3d96e516d907d779d c55bfbe178fca9c7ca7ef15232aeaa1ab28eb634bc7db7358f504f2206e8b786' ;;
'0.9.18/Linux/arm64/lanroc') pin='17a75891d6c31fb915dce4886d884b495bceb9f464a85aa99a2d710720e1f95d' archive='lanroc-linux-arm64.tar.gz' urls='https://lanro.net/dl/v0.9.18/lanroc-linux-arm64.tar.gz?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.18/lanroc-linux-arm64.tar.gz
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanroc-linux-arm64.tar.gz' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanroc-linux-arm64.tar.gz' parts=8 size=29430967 part_size=4194304 part_sums='4455d64063bac26fc1393ccb97455314c4e8886a56268379aa0f97dcbdac8a7e 4ed6b02a388401103ed8f89b5a1807e9dfa0782a842fab289ee37601a69212c2 3ae7ecda412f6c17fd5258a25fecafc67f9a88423810830d2e1b00e74b5d3bc2 178c9a2e62257c9ebe4f3805bc6a392026ab64317e68d9479e18ed4001c0d9d1 3735f10a0136ff30b5fc8f37ddb2761d6440f77204b10f5b88f10e21a3b5117f 92549634d1deec989ec045c707e4f74b1c05d770471975f24b0f9ebf4a3dbcac 2ae2b683a52be37e769f0497ab653358765b780e81e89a6eb988d65f56fabb78 cf2d9afd40d5295dad06f2b29e5dc99873de75d81fe546a4318b03f9c9fde2bf' ;;
'0.9.18/Linux/arm64/lanros') pin='0402c433b378ffcd541cf6e7f73ccbfda586661ed5a923e7af45103408324679' archive='lanros-linux-arm64.tar.gz' urls='https://lanro.net/dl/v0.9.18/lanros-linux-arm64.tar.gz?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.18/lanros-linux-arm64.tar.gz
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanros-linux-arm64.tar.gz' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanros-linux-arm64.tar.gz' parts=12 size=46632895 part_size=4194304 part_sums='4f476139eb3e91c7ec1c61b6115f04eddb38aba7f7e23cde513503e011d49ca9 35744b9e862d86ab211848a970cda363c564a0eed496886a1fcd25ff15195ea3 2ac4cb3407a00d99a76abe1dda916908472711f8fd7d7cb221bcdb67cceccb19 35ed927b6389789e3b129726d66b50f29579be33668438c11b28eb4708fdd2df 9f9bc0e94fea7b038263dbc90d57a9b24826c366f4ebcfe96d620c1385222d93 087144a3c69c3dcffbae0c76df2f35790cfe6542f5ba90fdacaa6582703f5367 e1c578c0118e9e8304337556f5883dbb5b932c316ffd05358419e409464b0493 a7406bd35de003946b2fb5ebcc30ee5d880bdda012da38a91440ff1448526965 a53a7a34d6702df8bedd5bf4a76c1d3d5e484b8438a21bbf189f36427604029d f3b91f89a59cee141de63ff0c503074da872f980b457157ae0551800af01b959 75fe5b0a4a9e9a0014440e20cb408f9a4fbdcb39369ceec1727c378f9c2980bf 3e9d6a377521d465c4d0f402cd29d2ac228acd90abea1a29ecce03095f1d92fc' ;;
'0.9.18/Darwin/arm64/lanroc') pin='3018c68074ad920ec75870d9e58605cfa728f538d5bb7e53f97cb63407c5ccbe' archive='lanroc-darwin-arm64.tar.gz' urls='https://lanro.net/dl/v0.9.18/lanroc-darwin-arm64.tar.gz?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.18/lanroc-darwin-arm64.tar.gz
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanroc-darwin-arm64.tar.gz' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanroc-darwin-arm64.tar.gz' parts=8 size=29405472 part_size=4194304 part_sums='907c203a52b5e29123b63a4b46cff9c23ca4871e31438ea92a0b2696d313aa84 cbcfaf612b30d2cc91b5215a03d49320573bde8b6925f232bad21e2717f241ce 172a08743e79ea42f2daf29c71c56b52c69d563984113e53709c1427d14c267f 0925e5d178af0b2f8df2dab7d8ba627b4fdcbb41914f9e40a03dc74fa981de14 e3d9f41a0985e0981261a59f0693d0019b290d3ae45535a552c68d64aedc6225 79496cfdf0ecdf2ce2883993ff1c299732d25bd69e24c3106b019eba179f87b3 7e2e1254460d54d214f51d49cbbb8c2d216701151628eafb8047a6a128e29834 4600a0ccec477d2048565b76bcccf9b45d7fc49ae1da476f0a6abcf6c1f68c2a' ;;
'0.9.18/Darwin/arm64/lanros') pin='54290d784e952313d216e0fd3130ea3cf5d1fda43768c0133740dea4339b1f4b' archive='lanros-darwin-arm64.tar.gz' urls='https://lanro.net/dl/v0.9.18/lanros-darwin-arm64.tar.gz?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.18/lanros-darwin-arm64.tar.gz
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanros-darwin-arm64.tar.gz' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanros-darwin-arm64.tar.gz' parts=12 size=47538909 part_size=4194304 part_sums='f2848724128d702e5fa986cb7d262e73649df25071b1e3014485a42bb69d62fb 07b12433e52b9c9107da616877064db8125d91701bea877cdd040a5e60e6e942 c140dc33312cccdc954b90c23b6089d960f764df65e4ac50d043b012a041101b facf5d68cb35d0b4e91a73c64e2232f4eb808e4c194ab3dac1f7ddef6ce1c0a2 32cb77c9f86e8a11799bf294e86434e60b264fa4b24068d4805c5dfb169b2594 51c2cd684b42202f359a57a6adfbb9def9a76d71ab48694fb671157d0712869c 8e0f6df85bedee15eb8aff618897ab87789adf88f256a498de6e7470e7423e43 c5ead56d593d43a4a8ee38fac265567ecbe63c8fb2813d448e631f8c99cd9fde f9d2096778588fd2e1fcef9f2288cfbc93255db66f4d00837be83dab37d461b3 f17a3dbd56848a8bed703db5e1d3807c009b2f80572a4ace1a636526ed375acf f71d3a3156e1589fca3099a98d7d791160e92c22ebc4543f9a9d5fabcdbd13f5 b0174d527cb28cbfc98c44fef4b66bc19cc5254e0a75b0621ad871d66f1ea523' ;;
'0.9.18/Darwin/arm64/lanro-desktop') pin='30ab025ee7bd286b7116fea1e453895f5736d563df599da0e046206ac89bb445' archive='lanro-desktop-0.9.18-arm64.pkg' urls='https://lanro.net/dl/v0.9.18/lanro-desktop-0.9.18-arm64.pkg?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.18/lanro-desktop-0.9.18-arm64.pkg
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanro-desktop-0.9.18-arm64.pkg' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanro-desktop-0.9.18-arm64.pkg' parts=10 size=38217044 part_size=4194304 part_sums='61f14daac2f855b57e6c9269c8bad973fdaf7d35350f496227e1b869d6845813 5c3d1b5756fab466cf0562d51ead9e92dde40e5b19414c42fb46029417d02c27 44d3592fde307304de290ba9f8753ac511939523af7ba8c7ddc257600d725ff0 661183f840bcd3da65e91023231dd8b627a2bc93af415fd3c2fcdd5fe5166eb7 560826f86878d963ec29bda3e61d6451bc8b8fa596838c6856a27208f734d45d 8c94de0514c6e7cdfa892f76022ffb9c3a226b3ab09f328197c46d0fa28dd0dc b1e7152ede3c42909dd7ecae1d88c1ee9cb2e18c4ef13c8df7d14683e6ed4cb0 82544ee48d4c4218c97060a0058e45c0c3f1e3e87e27de45dd2d482e4fa0269f 2079472055e5a7860b2cc1529b5ea84f513e4fae088bff2e9fd739d4c2d22754 d7ddc1e7281354c043624081601b3b079f850b8aa9daa3f87829d7967f9ce72b' ;;
'0.9.18/Darwin/arm64/lanro-desktop-user') pin='79cdcbca714b77bb18aa9c3b428183f31ee6343c7707ecacc7da91ff15f44913' archive='lanro-desktop-0.9.18-darwin-arm64.zip' urls='https://lanro.net/dl/v0.9.18/lanro-desktop-0.9.18-darwin-arm64.zip?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.18/lanro-desktop-0.9.18-darwin-arm64.zip
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanro-desktop-0.9.18-darwin-arm64.zip' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanro-desktop-0.9.18-darwin-arm64.zip' parts=10 size=38203730 part_size=4194304 part_sums='77fcdd8b276be47816ebdadb7616581b6b5e46a67a86cd572adfbd66ae46ab2f d27974cea027b6b86be6a354eeea2e9339c01aa01763ec1f62c2c1f85ff31ffa fc11afb4cc0aded6dede9fa146c933e1d2cc90c9e25f2f21d7b5b77dce78dca5 1e82774c0c1fec4e97da4c546e1062364b45a2514ebc4f36b7faec9baed83c28 063dbfa007c9e9f010e525781df7963f52a13f9407dc8c88397bf475a65e778b 25c26c9d45acd697ac9a768376c08677f4b55ed6e5e491da1139fefa720b6bd1 56066fb58511542ed414c09d7be6c5f2a5c178cbb265c163cd4da44e5ccb5193 ebacc75e391f6e1fe522f6a03402192c72fe804251225c7956575914e12a1f12 a97b125f5c43778473a1a5684439d6d9ea204796b4032babac6f5dba8564886d 5293828d3c82a26a12bc1798b20c8dca54468fdc438046cdcbfaa18be24533eb' ;;
'0.9.18/Linux/amd64/lanro-desktop') pin='89396188901e71f8de8752446996ba4d7955dda2f7000fe6c7817fa6fc5bc6fe' archive='lanro-desktop-0.9.18-linux-amd64.tar.gz' urls='https://lanro.net/dl/v0.9.18/lanro-desktop-0.9.18-linux-amd64.tar.gz?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.18/lanro-desktop-0.9.18-linux-amd64.tar.gz
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanro-desktop-0.9.18-linux-amd64.tar.gz' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanro-desktop-0.9.18-linux-amd64.tar.gz' parts=10 size=41288611 part_size=4194304 part_sums='1d0b84720fa3db64020434f3ddca720b4fca221afd98027a5424776138ac5b01 225e764e2c887959a59693d7d64edbebb5eef83536b147a00d1eca2fa7c80fc2 837fe65a83b56fed8141323e6d249744545b95bbb4d9deab78d43b9732a36137 1c71424ce2e80aea840515e1b014186c063a7cc825a38845ecaba0973a625542 8c4d3d9f2cd24f1a3bfc19274555b169dce13a1d0f32cf388d78fecef4867931 5b1aa661572305ed1a454a8592c64087d7025ebe036f3d5e4bdb037b8b962055 3d5c57ff3d55f429c41970274325b6f1db012af270a8955e63e0085c3d08ca97 0db214a466f88d3c6438140b95ab5f2da42cf52e0ea6f8c9ae67dc8fb49499bd d0691527eb5b6c03d1c24ef3fba4556267eba32a6736f0e5a9b55d2341479485 fed77d30c466f593b6a6a99ff9a16a0ccae802cd5e33a8061f09723ef6960269' ;;
'0.9.18/Linux/arm64/lanro-desktop') pin='456901c967a442f7a6b6595b4a11d39f9339c8ac282a83b1f980d90250aa7edf' archive='lanro-desktop-0.9.18-linux-arm64.tar.gz' urls='https://lanro.net/dl/v0.9.18/lanro-desktop-0.9.18-linux-arm64.tar.gz?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.18/lanro-desktop-0.9.18-linux-arm64.tar.gz
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanro-desktop-0.9.18-linux-arm64.tar.gz' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanro-desktop-0.9.18-linux-arm64.tar.gz' parts=10 size=38211637 part_size=4194304 part_sums='eef9e65481b3a636d40a3d84f890266ee2baba9968fb3f90dcedc45c0f3e52dc 2bcdab41985d2b42d205651d1dcca4e8235ce1578b263236011353da3b6a0087 6040c6390faf33b5ea281ca3fc907830e45cb90b590de4c62cd8c977fd45552b dadcc8df8770bb69b02a616bac9c865b34d950b159b6e6541b7f02afb8540f1d 18063518f318e198c6357a4be0e99e547b749e08936a6d28b2ec8eb62af1d186 ba13372c4b3b81b8a8cc336c319fe5a775ed2bbbb6b31c5c542e6907281bc421 a8035cc92d911db3ccfb0e19f9863d21fb5f6b92eea2706ef9a602c245723e01 29e4ab8338e57e3127156fe9f6a68f550e5e0c90e501a645b49b9bacfc48d3c7 71a8fb29ee7ca20fadf7209e66674de4f946a583b13339884830698609074231 c627b4dc8207aa60cda0ccb2408bff89799a8afb3b4c66c679a503dd3f10f672' ;;
'0.9.17/Darwin/arm64/lanroc') pin='ef5b10a0c26c1bdab252ee5829ff3783d73253310ecdf65c16afa27b2ded9ac7' archive='lanroc-darwin-arm64.tar.gz' urls='https://lanro.net/dl/v0.9.17/lanroc-darwin-arm64.tar.gz?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.17/lanroc-darwin-arm64.tar.gz
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanroc-darwin-arm64.tar.gz' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanroc-darwin-arm64.tar.gz' parts=8 size=29400696 part_size=4194304 part_sums='522fe41d4218f2dc048df056936f401504847c1f78cdc92d7dc9c3c9ce749cc4 23b1ba632a8b6bf79fb61b31b6294d8f79f63ddd8c0f8f80ee5e0baf0857c535 fd9b8a25b8150e4a020888b5552f6f6c6eb2499250a7bca463ebbf3e60108afa ec9992014f145c5f8771599466e016a29635ce4b7209f70af95b3f4898226b77 3d030cb082fa0b5a240c8b482f25e4f8440cbbbcfda4ab7534a8ae7bb23c089e 0ab6fd36350dccb6ca1fe4a0b4d3b039a847c84fd85de7b203508dab7f3124be 6dc2d79122d1ecced3833f822c2aa064412c91235261ee64ad2960c5facbc099 dfd6183c38c99b2a3442bff278c42046d876e23dd6e6d1fb8d09d2c6e267c1da' ;;
'0.9.17/Darwin/arm64/lanros') pin='d3b8ebfb02290079d9e4a416a112a3bd0be1bcccbf088052ab6675610afb982c' archive='lanros-darwin-arm64.tar.gz' urls='https://lanro.net/dl/v0.9.17/lanros-darwin-arm64.tar.gz?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.17/lanros-darwin-arm64.tar.gz
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanros-darwin-arm64.tar.gz' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanros-darwin-arm64.tar.gz' parts=12 size=47526968 part_size=4194304 part_sums='1f40e0385783314e121d0904f40597a81524030003e4d0b09b558bef62ab9aa9 b93f60ea69ddcbfe2440022b3a0c4b6233b7e59b33557444ab6c2e90fd68c192 6f24bee25d9aeea2a86a729731fa16fd635bd1b0b1308d69d2cbafc2acc4282b 925877af1aaf3a880c24a75e14efc079d18b0063a6092dddca2cef021b2794ab 7de9680d4133bcff996a6e90a089f1ba746891ab1fea46f169097bc01622bded 419a9e5587b6742c326712ce4230017ad64c97d3ecc0fda2901095f54fba7d95 68399e3156f7fd9219740d41233b4de2e2f28b4f6ab24f10eefa9e80e19cdef3 8c3aec589c1c8fb697b9524fa6e01712d47be282c1307625cbc29ffa53c540a1 9b98c113c68d9a2aacba9bf773c963110e528ae002e4af7351359cf68a418a1e a46b24e15dc233b89885fd17b8913ba7704ac525df3de0dbe3af08914d08d6ec ea3591c18b37ee39610d94d404eb99a3862317c4db5a01a650f8ee340dc7a789 32d2bb6b4041775bd23efc80a610e458d64d63171ef55ac7c59a30166bfaf453' ;;
'0.9.17/Darwin/arm64/lanro-desktop') pin='81ab34d385df48840fbf5496579998e8c7813474feb13a3931851fbeffb0d00b' archive='lanro-desktop-0.9.17-arm64.pkg' urls='https://lanro.net/dl/v0.9.17/lanro-desktop-0.9.17-arm64.pkg?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.17/lanro-desktop-0.9.17-arm64.pkg
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanro-desktop-0.9.17-arm64.pkg' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanro-desktop-0.9.17-arm64.pkg' parts=10 size=38209421 part_size=4194304 part_sums='c5ec9cb86688b6e6554ef745eb6e7b086db7d88f9e63c0077411d2187b9fa939 ad8a5fbcc5a7516eca3f6b1d0511983ab97f1b63d5a6c3a6c290b2459921db06 98b087bdf0d6082734a3204c2e9d6487f04fe8b569e4fca0c650530b0686bad7 2744e5c56d31bd618f1db2fc1b70e5eabae04ff8dea05720c5fe402c66550c34 010fee3e3b045571166f774010ba29a20eb93bbfad1f6e39715d4188fb829ddc 5b8ee64df12762ebe1a15af7d52bad42bbca5059ba8791596cd829bf254e0831 ec32463b3706e919f52619d52db634f8e7c76b32eae2a66ff34f8972bda89a83 998ff0fa10e6d233413e0281d388a839ee4a95229c5069130c78eb591af0cf1c cff0de71fc84fc668be62a3d19b99b20d31f72035ddf3f241ad0384e404f8325 01126fde49489dd3bdd55b36e4092da746e0cd88b6b2daa6578361385f3de2da' ;;
'0.9.17/Darwin/arm64/lanro-desktop-user') pin='060885a7d7244d8e24d03abc9fe7f198af41d20bc0cb004b3fd7e284accfa933' archive='lanro-desktop-0.9.17-darwin-arm64.zip' urls='https://lanro.net/dl/v0.9.17/lanro-desktop-0.9.17-darwin-arm64.zip?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.17/lanro-desktop-0.9.17-darwin-arm64.zip
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanro-desktop-0.9.17-darwin-arm64.zip' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanro-desktop-0.9.17-darwin-arm64.zip' parts=10 size=38200212 part_size=4194304 part_sums='3e4c5374d7020a1025246d561195abc334be662c1c74c770f3186ebd40d53caf fbeaefe20b932ae01f22d54d5e74243e7ebc234ec9ad4b9964272bfa2ee472c1 bb8bccbdfc998a37e1310a42b37e678f98b3ccbc0d3cb6c8706390a6037a0478 57e4806441af7f4e70ea2f91b0654212310347457d5108f21a30f9e4b8a37989 6b7a2ffeac66345518ef7f18cc5d7944ccd5a5128263ff9510ba055f67e50e66 16e67cfb0cac7090dc143243802523fad9f54bfbf6e4ac32f5000ccb1cd5d6f8 afd23c9526d95bb527b6d56aafb1efeca49d1c6ad72709ce4a0b9e0a9c49e5c2 1eab0ecbe2e5952263293146372e7179c1a6b1dc8b08c785e9812568a6c0d187 130317f466914b9f2e36369b96a9329e9a00a9830cfa7fe88985614ca5817754 a42ca8ec919cfa5ceed144e6aa44354648c38a3cb32e99cc622d00c8ff323359' ;;
'0.9.17/Linux/amd64/lanroc') pin='1b270b1a8ebc606b0e274155fd541e8148876f35089ebc3f32f778247d8e475a' archive='lanroc-linux-amd64.tar.gz' urls='https://lanro.net/dl/v0.9.17/lanroc-linux-amd64.tar.gz?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.17/lanroc-linux-amd64.tar.gz
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanroc-linux-amd64.tar.gz' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanroc-linux-amd64.tar.gz' parts=8 size=31606646 part_size=4194304 part_sums='90c8e5c8053def5a0d0ad722474e0bfb9b74169775e5b4ec4f49676535c9f91a d5476c9ac961e678f9083afa4e57531aeebb6fddd98ea1dd123b41d15fecc561 e3f8a89c8cf25112c8dda2d8d50e36c0ce05aaa2f812052c5cedecad7080d77b 9561b84fba76eda9385b91f4043d136d15af32c47026e543795c6844b75d980f 3bd9d8f810e63262644c55d2e1a6dff92d0e919e8f1875e227e1f6d7b75845fd 2fe1dc65a47031bcd44b77f0aa11e80676e7236df9031eb531cca932f81fd815 b4c0b7bae43636b736f134c64ee985963bfb4deda66b993526cf1d3632427582 2d0ffdb6240d1a3b3395b00a9c7ee3be55345c0e2ba8b68fdb504439fbb6bd73' ;;
'0.9.17/Linux/amd64/lanros') pin='f9d9ca9229f2fcb9a75352eaa2c8973894bb0cc3f6805f5c160e389ee23d2501' archive='lanros-linux-amd64.tar.gz' urls='https://lanro.net/dl/v0.9.17/lanros-linux-amd64.tar.gz?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.17/lanros-linux-amd64.tar.gz
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanros-linux-amd64.tar.gz' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanros-linux-amd64.tar.gz' parts=13 size=50336543 part_size=4194304 part_sums='ee121ceb48e1f9abc1935b3b6d4b5229dcdf0a79c0e571d95402e3f918887247 ab6e2b80490307aeb2d15bf977c1e704529603b3f76511a30d431fa31bd53e9c e4c1037d87947164b9345038b1f416ecf9022f91353bcf52448c45f939d23b13 15b1959a1b30c15ebb77400ed4448210868d98c1160835634b27ff4f3a70b16b c4635616dab8b411530b3353733ab6f43d8c66c015f09676190878c2f3dba0c1 1dd7539984184f9b21dfd6d51c822786e25a67d9a2ed0bb9ba289068bc86101c 6e10da4337a451edb119d7c3fede3bc6b04bb090dacc52d6945aa4cb8e2d82a7 da2dc9a70106e641e8cd361f833d5795323aa8512f5fd35d5c67f86112d6ea9a 98fa811c6afdbf361516fd32f6c7003bbe9c94331e587ffa868bc53f0cd1764c 6d4b357499b0c793f56665db5380fd6ebf262c4ff300de5595053bf2e54a84f2 3eba08a2af71df52d9103a477a9b7f6901827e4176172de54fc264dbc4ca4622 ee534925d9e8a38b63dbcad6585e0245183e652953a1ce33464394b44e30e936 8175e5129cf3008d8bc9c50e09f9c948fd97d9e3ec617d180521f9acc0922d17' ;;
'0.9.17/Linux/amd64/lanro-desktop') pin='879019fa395a0b8f24c79fe404bfa65843dda3bb4ecb7dc95bc25a377628941d' archive='lanro-desktop-0.9.17-linux-amd64.tar.gz' urls='https://lanro.net/dl/v0.9.17/lanro-desktop-0.9.17-linux-amd64.tar.gz?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.17/lanro-desktop-0.9.17-linux-amd64.tar.gz
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanro-desktop-0.9.17-linux-amd64.tar.gz' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanro-desktop-0.9.17-linux-amd64.tar.gz' parts=10 size=41288025 part_size=4194304 part_sums='095d55dfced9a7578141d18f6714ad14f62bf81c25d001de3f19d0ee06314a30 8fbdb77a0d6e5aef39b0e2848ff1ab4fc44c0ba468af5ec994237cb1eccd78f3 9d19e7d7081b6870ea75f6bef8761fb943166dd141eb63487afda195b7aef3ec c7272007599d0410a19192fc6fb8a91cf78fb745b1c2ee2804f41ecb54056e4a 5eb8e564b72d4132e43c7f3862293b06a313588cf92e6ed522caec0de15040e6 789449cc7ddaf3bc51e85c67e935cf2cabef24a7d0a483c2fbf6a64e550a4a2f 757fda1e435271333da2019174901e8ad5b1e78ed6c704aa613444480041ac0d 0f23ca39e5351efe008b5d0f750fba15c801471bfa07583721aacefbc47787b5 3165f7101073ba932caf6dd9d4d8b975d15b8a9cb2a867420e966abdd2309391 6aaf27d8995a90d8ac03963a2822cd7deeab04274849f778b6275c8ce621ce33' ;;
'0.9.17/Linux/arm64/lanroc') pin='bc5a7240a3269345e49c7560d09903c355ffa21bd5c04101cf8308ed073fc81b' archive='lanroc-linux-arm64.tar.gz' urls='https://lanro.net/dl/v0.9.17/lanroc-linux-arm64.tar.gz?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.17/lanroc-linux-arm64.tar.gz
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanroc-linux-arm64.tar.gz' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanroc-linux-arm64.tar.gz' parts=8 size=29429551 part_size=4194304 part_sums='8d5a0cd96c74f0a84776ceaaba594b5375dde382a96795ab7641fcaf240feeb7 dee8eb3c3af65234de8dbc7cab4d342e7ac77da3ee923fda8552938e0bc8562f bafb69dc1f78606fbc1fd220baf1962ac01db2999a122515097be3e289f41e01 9f3ed435bbdbfcb653a5fc511902526466e23e21391038a61995111498dad36f dc3011bc878ac3254badc39db9b6362e2750314b30933bfb029b63c66af30f42 118255f8930cd7209858c9a41f13f419e3241bd029fd97f848fb4d06e373fa2e 292c6f26c13b69fed802b80718bb4c476a7ccf58e59c338fa276a6b0030d089a ffd3026990f832db5e6d4829ba923242f9bac3df02895c3cbbb55a04a350b94a' ;;
'0.9.17/Linux/arm64/lanros') pin='eec9c75cbf256ba946c2f71a41243b1a1ce9dace81d93b9e01a22fc6cf0e0302' archive='lanros-linux-arm64.tar.gz' urls='https://lanro.net/dl/v0.9.17/lanros-linux-arm64.tar.gz?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.17/lanros-linux-arm64.tar.gz
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanros-linux-arm64.tar.gz' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanros-linux-arm64.tar.gz' parts=12 size=46633004 part_size=4194304 part_sums='accd60440630099b48609931b3a0bd39e6bfc31d1d44ef6bf80e9ec4a3c35f79 c0fb349e38e20752c177a0b8fbb7c5adb868440b7075dc1945ae1d64471fba82 6db58d33c4382282379551f1d5043174484e39b491922f38af723b76e2ae6c6b 12c4613d85d9d67e570293e6aec4620cd6103afa4c34bd8167c8a3df9a9e08f8 cbae5508573829224ff1692df715bbfdd64339f8db3b9a3be02bbe8675cf24c5 468b25bc7c6fd72939f53d1b149e88056fe333b58b3428438e2c1459fb4e4967 6ceec9c3b04651d6df1a662794a9d2c83104f9fe17a71df269be796ce9243cbf 33503801c734475420dbf015faa4353d46f41a441a9483ebe81431ca12a3e499 4579ff57b95bb64e755f480fefe79c19f3911e26c201374b2930ed5fb9e7d568 688980f8ea6bb69bbb678029959129b2c21321f260806031f3bd2f169a407fc6 9bd2e2a09251d9d18a4e2c95958eaae0f1d24587573831f2af49b868dc902ddd 9aff4276697c17af3d7d8dda02fba5fb59e12ee1bf7a9beb624811fcc8e0ee78' ;;
'0.9.17/Linux/arm64/lanro-desktop') pin='a25ba3dacedac169d3a8016acbf5baae0713590fc7a0211891b904982c217f96' archive='lanro-desktop-0.9.17-linux-arm64.tar.gz' urls='https://lanro.net/dl/v0.9.17/lanro-desktop-0.9.17-linux-arm64.tar.gz?parts=1
https://github.com/djylb/lanro/releases/download/v0.9.17/lanro-desktop-0.9.17-linux-arm64.tar.gz
https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanro-desktop-0.9.17-linux-arm64.tar.gz' cdn='https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanro-desktop-0.9.17-linux-arm64.tar.gz' parts=10 size=38208171 part_size=4194304 part_sums='d1ec5e822f47e3aa6904cb18c3b2a634751c9efcfb340a7ad7026a0d42c08b30 6e6897639090dad080915633879f0ac7e726b579fe8bceca5df0039d93a3f694 38f4c6830ef88e7251ed68c89d841c6c2aef927319a31ab567b20b7fa0f8ff1a d44f16618f9613d726e4e05c8f3b484908ed106271bebf5929996142e7454d01 da8802a72a9cec7e9446399363eddbd8fc274adbf2f76c5c0c6b01cd55a9ff49 816103df44900ee1674ccc36b5026f425efca0fcecdd0864126351fbeac2ec39 9769fd184f8a770593f8027243d14a1b51a81dc77f4801b8e04c33c1b33714bd 408ba6a7310b8c2332dec7c0d2b82f10dd39866614a4d58632d7a3813cbe0e9a c53da2a0d99ef6522db8d22d6d9c12905be637fc3476d8db35f34cfaf09c5c94 fea777d7bc8f084538642c1e362c692b49999cec7132ef0753c6f57696167951' ;;
*) : ;;
esac
case "$system/$a/$program" in
'Linux/amd64/lanro-desktop') printf '%s' '{
  "payload": "eyJwdWJsaXNoZWQiOiIyMDI2LTEyLTMxVDE4OjEzOjA1Ljc0MjE3NTUwMVoiLCJleHBpcmVzIjoiMjAzNi0xMi0zMVQxODoxMzowNS43NDIxNzU1MDFaIiwicHJvZHVjdCI6ImxhbnJvcyIsImJhc2VsaW5lIjpbXSwicmVsZWFzZXMiOlt7InZlcnNpb24iOiIwLjkuMTgiLCJjaGFubmVscyI6WyJ0ZXN0aW5nIiwic3RhYmxlIl0sImF0dHJzIjp7ImRldGFpbHNfdXJsIjoiaHR0cHM6Ly9naXRodWIuY29tL2RqeWxiL2xhbnJvL3JlbGVhc2VzL3RhZy92MC45LjE4IiwicGFydF9zaGEyNTYiOnsiMDQwMmM0MzNiMzc4ZmZjZDU0MWNmNmU3ZjczY2NiZmRhNTg2NjYxZWQ1YTkyM2U3YWY0NTEwMzQwODMyNDY3OSI6WyI0ZjQ3NjEzOWViM2U5MWM3ZWMxYzYxYjYxMTVmMDRlZGRiMzhhYmE3ZjdlMjNjZGU1MTM1MDNlMDExZDQ5Y2E5IiwiMzU3NDRiOWU4NjJkODZhYjIxMTg0OGE5NzBjZGEzNjNjNTY0YTBlZWQ0OTY4ODZhMWZjZDI1ZmYxNTE5NWVhMyIsIjJhYzRjYjM0MDdhMDBkOTlhNzZhYmUxZGRhOTE2OTA4NDcyNzExZjhmZDdkN2NiMjIxYmNkYjY3Y2NlY2NiMTkiLCIzNWVkOTI3YjYzODk3ODllM2IxMjk3MjZkNjZiNTBmMjk1NzliZTMzNjY4NDM4YzExYjI4ZWI0NzA4ZmRkMmRmIiwiOWY5YmMwZTk0ZmVhN2IwMzgyNjNkYmM5MGQ1N2E5YjI0ODI2YzM2NmY0ZWJjZmU5NmQ2MjBjMTM4NTIyMmQ5MyIsIjA4NzE0NGEzYzY5YzNkY2ZmYmFlMGM3NmRmMmYzNTc5MGNmZTY1NDJmNWJhOTBmZGFjYWE2NTgyNzAzZjUzNjciLCJlMWM1NzhjMDExOGU5ZTgzMDQzMzc1NTZmNTg4M2RiYjViOTMyYzMxNmZmZDA1MzU4NDE5ZTQwOTQ2NGIwNDkzIiwiYTc0MDZiZDM1ZGUwMDM5NDZiMmZiNWViY2MzMGVlNWQ4ODBiZGRhMDEyZGEzOGE5MTQ0MGZmMTQ0ODUyNjk2NSIsImE1M2E3YTM0ZDY3MDJkZjhiZWRkNWJmNGE3NmMxZDNkNWU0ODRiODQzOGEyMWJiZjE4OWYzNjQyNzYwNDAyOWQiLCJmM2I5MWY4OWE1OWNlZTE0MWRlNjNmZjBjNTAzMDc0ZGE4NzJmOTgwYjQ1NzE1N2FlMDU1MTgwMGFmMDFiOTU5IiwiNzVmZTViMGE0YTllOWEwMDE0NDQwZTIwY2I0MDhmOWE0ZmJkY2IzOTM2OWNlZWMxNzI3YzM3OGY5YzI5ODBiZiIsIjNlOWQ2YTM3NzUyMWQ0NjVjNGQwZjQwMmNkMjlkMmFjMjI4YWNkOTBhYmVhMWEyOWVjY2UwMzA5NWYxZDkyZmMiXSwiMGJhZDNhYmVmOWFkZjNlMGUyMmYzMjdiYzI0MWZlNTBjYWUzMGMzZDIxYjg4NDQ0OThjZTliNzRiZGIyOWNhZiI6WyIyYzAzNGZkZGNkNmYxY2VhZTJhZDU4ODhjOWJkNDc3YzViMzU2OWE0ZTY0MTE3OGNmMzdiMWI2NzkzMGMxZTk4IiwiNzk1OGJlNWQ4ZTJkMzJlNTQ4MTUxZWJiZDBlMjYzMzIzODhiNWZhOTE1MDFmMDA0ZjllYzIyZjEyZTRjMzlmNiIsIjkwN2NiODgxOWRhMzNhYzA5YzM2ZTgwY2Q4MzQ5ZWQxOTFjNTBmMzIwNTYzNDdjMjU0MmRiMGRjNDBmYmExNTciLCI4ZWVjZWU5Yjk1YmM4MGYxOGI3NGE0ZjIzMDZhYzY5YjgxYjdlNWJmOThhZDU5MWU4MzYwMTEzMTgxZGFmMTdjIiwiMDNjYjA2MTYyNmMxYTQwODA3Y2RjNTI1YjcxZWZlN2VmZDFlNzdjMDJiMWQ4ZTNhMTExOWRhOTc4MDAxNGMxMCIsImViMjY2YjIzMDBiYWYxNGJkMjY5M2YwYmRmMjMxNzQ5NmRkYWZiOTNjYmQ1NjQzNmJhYjJhODg0MDlhYjQ1ZTYiLCIxZDY4NDUzYTMyMjEzODI2OWVkMDllY2ZhYjIyZGRkOWEwYmJkODg3N2IzNGZiODY5YTJiYzA0OWVhOGJlMTM2IiwiYjA5NDhkZDZjYmUyNzA0NTI3OTg4NjYyN2FiNGZjNzA4N2VhMTc2NGVlN2NlNTU4MWIyYTFmZWEyZGI3ZGE0YiIsIjllNWE1NmYxNjNmMzNmNDAyOTUzYmU3NTYyMDIxMGRiNDQ1YmU4MzdlN2VlYWVkODA4NDI2YTA2M2I2ZmZkN2EiLCI5YjNkMGIwZTEzZmMzYjE0MmJlZmYzYTcwYjI5ZTJhZWQzMmI0NjA2NGVhY2MxYmEzMDM4ZThiYjVhYzJlZDg2Il0sIjE3YTc1ODkxZDZjMzFmYjkxNWRjZTQ4ODZkODg0YjQ5NWJjZWI5ZjQ2NGE4NWFhOTlhMmQ3MTA3MjBlMWY5NWQiOlsiNDQ1NWQ2NDA2M2JhYzI2ZmMxMzkzY2NiOTc0NTUzMTRjNGU4ODg2YTU2MjY4Mzc5YWEwZjk3ZGNiZGFjOGE3ZSIsIjRlZDZiMDJhMzg4NDAxMTAzZWQ4Zjg5YjVhMTgwN2U5ZGZhMDc4MmE4NDJmYWIyODllZTM3NjAxYTY5MjEyYzIiLCIzYWU3ZWNkYTQxMmY2YzE3ZmQ1MjU4YTI1ZmVjYWZjNjdmOWE4ODQyMzgxMDgzMGQyZTFiMDBlNzRiNWQzYmMyIiwiMTc4YzlhMmU2MjI1N2M5ZWJlNGYzODA1YmM2YTM5MjAyNmFiNjQzMTdlNjhkOTQ3OWUxOGVkNDAwMWMwZDlkMSIsIjM3MzVmMTBhMDEzNmZmMzBiNWZjOGYzN2RkYjI3NjFkNjQ0MGY3NzIwNGIxMGY1Yjg4ZjEwZTIxYTNiNTExN2YiLCI5MjU0OTYzNGQxZGVlYzk4OWVjMDQ1YzcwN2U0Zjc0YjFjMDVkNzcwNDcxOTc1ZjI0YjBmOWViZjRhM2RiY2FjIiwiMmFlMmI2ODNhNTJiZTM3ZTc2OWYwNDk3YWI2NTMzNTg3NjViNzgwZTgxZTg5YTZlYjk4OGQ2NWY1NmZhYmI3OCIsImNmMmQ5YWZkNDBkNTI5NWRhZDA2ZjJiMjllNWRjOTk4NzNkZTc1ZDgxZmU1NDZhNDMxOGIwM2Y5YzlmZGUyYmYiXSwiMzAxOGM2ODA3NGFkOTIwZWM3NTg3MGQ5ZTU4NjA1Y2ZhNzI4ZjUzOGQ1YmI3ZTUzZjk3Y2I2MzQwN2M1Y2NiZSI6WyI5MDdjMjAzYTUyYjVlMjkxMjNiNjNhNGI0NmNmZjljMjNjYTQ4NzFlMzE0MzhlYTkyYTBiMjY5NmQzMTNhYTg0IiwiY2JjZmFmNjEyYjMwZDJjYzkxYjUyMTVhMDNkNDkzMjA1NzNiZGU4YjY5MjVmMjMyYmFkMjFlMjcxN2YyNDFjZSIsIjE3MmEwODc0M2U3OWVhNDJmMmRhZjI5YzcxYzU2YjUyYzY5ZDU2Mzk4NDExM2U1MzcwOWMxNDI3ZDE0YzI2N2YiLCIwOTI1ZTVkMTc4YWYwYjJmOGRmMmRhYjdkOGJhNjI3YjRmZGNiYjQxOTE0ZjllNDBhMDNkYzc0ZmE5ODFkZTE0IiwiZTNkOWY0MWEwOTg1ZTA5ODEyNjFhNTlmMDY5M2QwMDE5YjI5MGQzYWU0NTUzNWE1NTJjNjhkNjRhZWRjNjIyNSIsIjc5NDk2Y2ZkZjBlY2RmMmNlMjg4Mzk5M2ZmMWMyOTk3MzJkMjViZDY5ZTI0YzMxMDZiMDE5ZWJhMTc5Zjg3YjMiLCI3ZTJlMTI1NDQ2MGQ1NGQyMTRmNTFkNDljYmJiOGMyZDIxNjcwMTE1MTYyOGVhZmI4MDQ3YTZhMTI4ZTI5ODM0IiwiNDYwMGEwY2NlYzQ3N2QyMDQ4NTY1Yjc2YmNjY2Y5YjQ1ZDdmYzQ5YWUxZGE0NzZmMGE2YWJjZjZjMWY2OGMyYSJdLCIzMGFiMDI1ZWU3YmQyODZiNzExNmZlYTFlNDUzODk1ZjU3MzZkNTYzZGY1OTlkYTBlMDQ2MjA2YWM4OWJiNDQ1IjpbIjYxZjE0ZGFhYzJmODU1YjU3ZTZjOTI2OWM4YmFkOTczZmRhZjdkMzUzNTBmNDk2MjI3ZTFiODY5ZDY4NDU4MTMiLCI1YzNkMWI1NzU2ZmFiNDY2Y2YwNTYyZDUxZWFkOWU5MmRkZTQwZTViMTk0MTRjNDJmYjQ2MDI5NDE3ZDAyYzI3IiwiNDRkMzU5MmZkZTMwNzMwNGRlMjkwYmE5Zjg3NTNhYzUxMTkzOTUyM2FmN2JhOGM3ZGRjMjU3NjAwZDcyNWZmMCIsIjY2MTE4M2Y4NDBiY2QzZGE2NWU5MTAyMzIzMWRkOGI2MjdhMmJjOTNhZjQxNWZkM2MyZmNkZDVmZTUxNjZlYjciLCI1NjA4MjZmODY4NzhkOTYzZWMyOWJkYTNlNjFkNjQ1MWJjOGI4ZmE1OTY4MzhjNjg1NmEyNzIwOGY3MzRkNDVkIiwiOGM5NGRlMDUxNGM2ZTdjZGZhODkyZjc2MDIyZmZiOWMzYTIyNmIzYWIwOWYzMjgxOTdjNDZkMGZhMjhkZDBkYyIsImIxZTcxNTJlZGUzYzQyOTA5ZGQ3ZWNhZTFkODhjMWVlOWNiMmUxOGM0ZWYxM2M4ZGY3ZDE0NjgzZTZlZDRjYjAiLCI4MjU0NGVlNDhkNGM0MjE4Yzk3MDYwYTAwNThlNDVjMGMzZjFlM2U4N2UyN2RlNDVkZDJkNDgyZTRmYTAyNjlmIiwiMjA3OTQ3MjA1NWU1YTc4NjBiMmNjMTUyOWI1ZWE4NGY1MTNlNGZhZTA4OGJmZjJlOWZkNzM5ZDRjMmQyMjc1NCIsImQ3ZGRjMWU3MjgxMzU0YzA0MzYyNDA4MTYwMWIzYjA3OWY4NTBiOGFhOWRhYTNmODc4MjlkNzk2N2Y5Y2U3MmIiXSwiMzRiMDQ1YTliNGNjYTY3MjRhMDE2MDVkMDk1NzIzNGUwOTFhMDBlYmU5NTNiNTQxMmY0NGJlMWRjYWI5ZDBjZCI6WyJmZjdmMDIzODEwMmFmNzY3NGI4NWY5ZjUyMzA5ZDU5YTg3MjhkOTYwNzlmZDZhNDUwNDRjMGUzNTUyNDNlZDk4IiwiMDhmZmI3YjYwNjI1NjFjNTllZGJkZDNmNDAxYWNiZjYxZjc1ZjJlMjNiN2Y4NmRhY2Y4YjZiMmEyMzdlMjdkOSIsImU3NDY1OTdiOTc1M2JhODgzMzZiZGEyMWMxOWQ3YTM1Y2Q2N2RkYmFiODVkMGZlZTczODZhZmVhNjU2NGNkMzQiLCJkMGQzNzViMzM0ZGU3NGNmNzIzZTU3NDVlZTFlZTY0NDZhNDdmNzk4MWVmOTlhNGE5NjFjNTM4Mzc4NTI1OThjIiwiZGQ5MmFiOTQwYjQwNzZhZmE1YWNjODI1MDJkYTkzNjE4M2RmNDk1YzUxYmUyMTM2ZjdlNWE5NWI1OGYzYzA0NCIsIjRhNzg1MzgzMDk2NGU4ZGRjOTRkNjE3MWVlMDZiNWMxMWVmMWNlZDBkMGNmZjM5Y2NmN2I0NzM3MzU1OTY0ZDIiLCI4OWJhMzNjNTk3YjQ0NWFjZTQxODZhMDFlMGI0YjIwNmU5YTVlOGIzOTE2NGUwNTdiODljNDY3MzA0MGZmYzZmIiwiNTI3Y2ViMWU1ZjhiNjllNWMxN2QyOGQ3YjNkY2Y3MzEzYjg5NTM3ZmU1MTJhYTkxNDUwNDA3ZTBmNmQyNGY1NiJdLCI0NTY5MDFjOTY3YTQ0MmY3YTZiNjU5NWI0YTExZDM5ZjkzMzljOGFjMjgyYTgzYjFmOTgwZDkwMjUwYWE3ZWRmIjpbImVlZjllNjU0ODFiM2E2MzZkNDBhM2Q4NGY4OTAyNjZlZTJiYWJhOTk2OGZiM2Y5MGRjZWRjNDVjMGYzZTUyZGMiLCIyYmNkYWI0MTk4NWQyYjQyZDIwNTY1MWQxZGNjYTRlODIzNWNlMTU3OGIyNjMyMzYwMTEzNTNkYTNiNmEwMDg3IiwiNjA0MGM2MzkwZmFmMzNiNWVhMjgxY2EzZmM5MDc4MzBlNDVjYjkwYjU5MGRlNGM2MmNkOGM5NzdmZDQ1NTUyYiIsImRhZGNjOGRmODc3MGJiNjliMDJhNjE2YmFjOWM4NjViMzRkOTUwYjE1OWI2ZTY1NDFiN2YwMmFmYjg1NDBmMWQiLCIxODA2MzUxOGYzMThlMTk4YzYzNTdhNGJlMGU5OWU1NDdiNzQ5ZTA4OTM2YTZkMjhiMmVjOGViNjJhZjFkMTg2IiwiYmExMzM3MmM0YjNiODFiOGE4Y2MzMzZjMzE5ZmU1YTc3NWVkMmJiYmI2YjMxYzVjNTQyZTY5MDcyODFiYzQyMSIsImE4MDM1Y2M5MmQ5MTFkYjNjY2ZiMGUxOWY5ODYzZDIxZmI1ZjZiOTJlZWEyNzA2ZWY5YTYwMmMyNDU3MjNlMDEiLCIyOWU0YWI4MzM4ZTU3ZTMxMjcxNTZmZTlmNmE2OGY1NTBlNWUwYzkwZTUwMWE2NDViNDliOWJhY2ZjNDhkM2M3IiwiNzFhOGZiMjllZTdjYTIwZmFkZjcyMDllNjY2NzRkZTRmOTQ2YTU4M2IxMzMzOTg4NDgzMDY5ODYwOTA3NDIzMSIsImM2MjdiNGRjODIwN2FhNjBjZGEwY2NiMjQwOGJmZjg5Nzk5YThhZmIzYjRjNjZjNjc5YTUwM2RkM2YxMGY2NzIiXSwiNTQyOTBkNzg0ZTk1MjMxM2QyMTZlMGZkMzEzMGVhM2NmNWQxZmRhNDM3NjhjMDEzMzc0MGRlYTQzMzliMWY0YiI6WyJmMjg0ODcyNDEyOGQ3MDJlNWZhOTg2Y2I3ZDI2MmU3MzY0OWRmMjUwNzFiMWUzMDE0NDg1YTQyYmI2OWQ2MmZiIiwiMDdiMTI0MzNlNTJiOWM5MTA3ZGE2MTY4NzcwNjRkYjgxMjVkOTE3MDFiZWE4NzdjZGQwNDBhNWU2MGU2ZTk0MiIsImMxNDBkYzMzMzEyY2NjZGM5NTRiOTBjMjNiNjA4OWQ5NjBmNzY0ZGY2NWU0YWM1MGQwNDNiMDEyYTA0MTEwMWIiLCJmYWNmNWQ2OGNiMzVkMGI0ZTkxYTczYzY0ZTIyMzJmNGViODA4ZTRjMTk0YWIzZGFjMWY3ZGRlZjZjZTFjMGEyIiwiMzJjYjc3YzlmODZlOGExMTc5OWJmMjk0ZTg2NDM0ZTYwYjI2NGZhNGIyNDA2OGQ0ODA1YzVkZmIxNjliMjU5NCIsIjUxYzJjZDY4NGI0MjIwMmYzNTlhNTdhNmFkZmJiOWRlZjlhNzZkNzFhYjQ4Njk0ZmI2NzExNTdkMDcxMjg2OWMiLCI4ZTBmNmRmODViZWRlZTE1ZWI4YWZmNjE4ODk3YWI4Nzc4OWFkZjg4ZjI1NmE0OThkZTZlNzQ3MGU3NDIzZTQzIiwiYzVlYWQ1NmQ1OTNkNDNhNGE4ZWUzOGZhYzI2NTU2N2VjYmU2M2M4ZmIyODEzZDQ0OGU2MzFmOGM5OWNkOWZkZSIsImY5ZDIwOTY3Nzg1ODhmZDJlMWZjZWY5ZjIyODhjZmJjOTMyNTVkYjY2ZjRkMDA4MzdiZTgzZGFiMzdkNDYxYjMiLCJmMTdhM2RiZDU2ODQ4YThiZWQ3MDNkYjVlMWQzODA3YzAwOWIyZjgwNTcyYTRhY2UxYTYzNjUyNmVkMzc1YWNmIiwiZjcxZDNhMzE1NmUxNTg5ZmNhMzA5OWE5OGQ3ZDc5MTE2MGU5MmMyMmViYzQ1NDNmOWE5ZDVmYWJjZGJkMTNmNSIsImIwMTc0ZDUyN2NiMjhjYmZjOThjNDRmZWY0YjY2YmMxOWNjNTI1NGUwYTc1YjA2MjFhZDg3MWQ2NmYxZWE1MjMiXSwiNzljZGNiY2E3MTRiNzdiYjE4YWE5YzNiNDI4MTgzZjMxZWU2MzQzYzc3MDdlY2FjYzdkYTkxZmYxNWY0NDkxMyI6WyI3N2ZjZGQ4YjI3NmJlNDc4MTZlYmRhZGI3NjE2NTgxYjZiNWU0NmE2N2E4NmNkNTcyYWRmYmQ2NmFlNDZhYjJmIiwiZDI3OTc0Y2VhMDI3YjZiODZiZTZhMzU0ZWVlYTJlOTMzOWMwMWFhMDE3NjNlYzFmNjJjMmMxZjg1ZmYzMWZmYSIsImZjMTFhZmI0Y2MwYWRlZDZkZWRlOWZhMTQ2YzkzM2UxZDJjYzkwYzllMjVmMmYyMWQ3YjViNzdkY2U3OGRjYTUiLCIxZTgyNzc0YzBjMWZlYzRlOTdkYTRjNTQ2ZTEwNjIzNjRiNDVhMjUxNGViYzRmMzZiN2ZhZWM5YmFlZDgzYzI4IiwiMDYzZGJmYTAwN2M5ZTlmMDEwZTUyNTc4MWRmNzk2M2Y1MmExM2Y5NDA3ZGM4Yzg4Mzk3YmY0NzVhNjVlNzc4YiIsIjI1YzI2YzlkNDVhY2Q2OTdhYzlhNzY4Mzc2YzA4Njc3ZjRiNTVlZDZlNWU0OTFkYTExMzlmZWZhNzIwYjZiZDEiLCI1NjA2NmZiNTg1MTE1NDJlZDQxNGMwOWQ3YmU2YzVmMmE1YzE3OGNiYjI2NWMxNjNjZDRkYTQ0ZTVjY2I1MTkzIiwiZWJhY2M3NWUzOTFmNmUxZmU1MjJmNmEwMzQwMjE5MmM3MmZlODA0MjUxMjI1Yzc5NTY1NzU5MTRlMTJhMWYxMiIsImE5N2IxMjVmNWM0Mzc3ODQ3M2ExYTU2ODQ0MzlkNmQ5ZWEyMDQ3OTZiNDAzMmJhYmFjNmY1ZGJhODU2NDg4NmQiLCI1MjkzODI4ZDNjODJhMjZhMTJiYzE3OThiMjBjOGRjYTU0NDY4ZmRjNDM4MDQ2Y2RjYmZhYTE4YmUyNDUzM2ViIl0sIjdlODVmZjJlNzkzMTljMjQ2ODA2ZTYwODFjYzMwMTNhYTc4MjM1ZjRiZWFhYzE2MDQ1NzI0YWU3YTk1NDhmYWEiOlsiZWYyMDEwZTYwNTQ2NjM1YWI4ZTg3NzE4Y2M1ZGIwODJhYzVkYjMwMDU1MmZhZmFiNWRmMmRiMzg5YjY1MTJkMyIsIjkwYmEyNGIyY2MyZmJkMTNkNDM0M2QyMDVkMzZhMjA4NjFlYjgyMDMwMmYyMmIxNjgwNThjN2ZhNzM1M2RiM2QiLCIxYTQxOThiYjE0ZmY0MzA3Mzc1ZDM0NTVmMDNlY2UzNjJlMThkZWM0Njg0YzU2ZWVkZmM1ODAzMGUyMzg5NWY4IiwiYjM0MTMzMTdkNTFmZDI2MjU1YTU2MWViNzA3YmI1NDE3NTNlZDIwNDg0YmQyODZjNTg5YzM4MGUwNzdmZWMzMiIsIjFhMDM2ZTFiYThkN2UyMWJjYTk1NmE3MTVjNTc2ZThlODc4Njc0MzdjY2YzY2M2OTdlOWI4MWVhZWQ3ODU0NTQiLCIxODlhMDNjY2Q5NzkxYTllMjJiNWJiMTdhOTNjZDRmMWQ5YTc1YzI5OWFhODViNTYzZTc3OTJlMWE0OTJiMjdjIiwiYTM3ZTU1NDBhZmM4ZTlhNGE2YzRiYmY5ODM2ODZjYzJmZjU5ZWU5YmM4YWVmYzQ2OTM1M2NmN2I4NDNiOTI0MSIsImRkZGQ0NmIxZTQ2NjFlOWE1N2E2ZjY2N2NhMzZhNGM1YzQ1NDU3ZjcyZjc3OGYzMmExODkxYTAwNGYwNzZjNWQiLCJjOTFkZGNhMDI3ZWU5YjRjMzA2MDhiNTQ3ZTYyOTg2YjMzYTY2NDc0Y2VkNmU5YmUwMDA4MWNkYzY1YWU2NjEzIiwiNDliZDkwYjcyOTJjYWM2OWE4NjMxMDAwYmFjYWM4Yjg5ZTg1OWE0ZDg5MWJiOTBmYjNlMWY4NWQ4ZWVlMmYyMyIsIjM3OWM5NTg3M2FkZjNjMTI1OWZjODQzMjU3ZWYzNTExNWFhY2E4NzE4Y2I4MmRhYzcxZWZlYTA3YzA2YTBlMWIiLCI1ZDZiNWFkNzYxNzZjMjZhNzc4NTlkYzYyZTgxZjFiZWZmMjViMmRmZTE2YzdiZjNkOTZlNTE2ZDkwN2Q3NzlkIiwiYzU1YmZiZTE3OGZjYTljN2NhN2VmMTUyMzJhZWFhMWFiMjhlYjYzNGJjN2RiNzM1OGY1MDRmMjIwNmU4Yjc4NiJdLCI4NzAwYmJhMGM2Y2YwNmZlYWI4Y2U2N2I2ODg5Njk4N2FkMzQ4OTUxMzM5MjU2YzNlOWQ2NTFmMDFjYTc2MGVkIjpbImE0NDRkODViYzI4ZTM5ODMyNTEyODIxNzkzYzQ1YTVlOTk1ODU0MDVlZTU2MDgxOGIzZmU1NDk5ZWI4MTc3NmMiLCI2M2U4YjRmMDg2NWMxNWM1OTYyNGQ4NjJmMTgwZDA1MjVlZWEzZTVkNjcyYWUxZTEyMjk3ODk4NzNmNzM2M2I5IiwiMWIxNGZlZTcyYzRmNThlNTkzOGUwMWE0NjI2OWExNGFhMTE2ZTY2ZmFlZmE2ZGI2ZjhjMWNhZmMxMWIxZTk3ZiIsImUwNjNlMzdkNDFjOWFiM2EyMGRjMDA4Y2ZhZjVhMTI1OWY3ODEwNjFhN2Q1YzI3MTI4Y2RhNGRhYWU5NmU4MWEiLCI5ZjgxZWEwYWE4NDE4NDE0ZDI0MjA0NjE1NTJiYjFiZGY0MzM4OTQ5NTIwZmJmMWFlMGEwOWM2MTJkMzllZjQ4IiwiN2QxYzgxM2IzZjZmZTRiNDdjMDU3MWYzY2UzNWEyZTZiZTQ1Y2I1Y2VkNDEzOWI2Y2U3ZDMyZjU2OGUwODE3NSIsIjkwNTIxZDMzYTI0NDg3YzNjYzgwZGQ3NmFmZjIxMDhiODcyZDg3ZWIzNTVhNWE0MTNkYjJmYTI4ODA4MTVjYzgiLCIyZjVmMDc4OTIwNzk5YmIxYzVhNzdjMmVkMWE0MzI5NmIwN2FhYjQ3Y2NlZDgxZjA1OTEyMTgxZTQwZmQ3NmUyIl0sIjg5Mzk2MTg4OTAxZTcxZjhkZTg3NTI0NDY5OTZiYTRkNzk1NWRkYTJmNzAwMGZlNmM3ODE3ZmE2ZmM1YmM2ZmUiOlsiMWQwYjg0NzIwZmEzZGI2NDAyMDQzNGYzZGRjYTcyMGI0ZmNhMjIxYWZkOTgwMjdhNTQyNDc3NjEzOGFjNWIwMSIsIjIyNWU3NjRlMmM4ODc5NTlhNTk2OTNkN2Q2NGVkYmViYjVlZWY4MzUzNmIxNDdhMDBkMWVjYTJmYTdjODBmYzIiLCI4MzdmZTY1YTgzYjU2ZmVkODE0MTMyM2U2ZDI0OTc0NDU0NWI5NWJiYjRkOWRlYWI3OGQ0M2I5NzMyYTM2MTM3IiwiMWM3MTQyNGNlMmU4MGFlYTg0MDUxNWUxYjAxNDE4NmMwNjNhN2NjODI1YTM4ODQ1ZWNhYmEwOTczYTYyNTU0MiIsIjhjNGQzZDlmMmNkMjRmMWEzYmZjMTkyNzQ1NTViMTY5ZGNlMTNhMWQwZjMyY2YzODhkNzhmZWNlZjQ4Njc5MzEiLCI1YjFhYTY2MTU3MjMwNWVkMWE0NTRhODU5MmM2NDA4N2Q3MDI1ZWJlMDM2ZjNkNWU0YmRiMDM3YjhiOTYyMDU1IiwiM2Q1YzU3ZmYzZDU1ZjQyOWM0MTk3MDI3NDMyNWI2ZjFkYjAxMmFmMjcwYTg5NTVlNjNlMDA4NWMzZDA4Y2E5NyIsIjBkYjIxNGE0NjZmODhkM2M2NDM4MTQwYjk1YWI1ZjJkYTQyY2Y1MmUwZWE2ZjhjOWFlNjdkYzhmYjQ5NDk5YmQiLCJkMDY5MTUyN2ViNWI2YzAzZDFjMjRlZjNmYmE0NTU2MjY3ZWJhMzJhNjczNmYwZTVhOWI1NWQyMzQxNDc5NDg1IiwiZmVkNzdkMzBjNDY2ZjU5M2I2YTZhOTlmZjlhMTZhMGNjYWU4MDJjZDVlMzNhODA2MWYwOTcyM2VmNjk2MDI2OSJdLCI4YmU3NjZiZmM2NTE3NmM0M2JkOWU3Nzc1MDkwYmQ4NWQwNzViMmVjNTM0OTdjMWQxZDk0NGIwMGY4ZmFlZWE1IjpbImU5NTI4NTY2MWNjZjI4M2UyMjMzNDk0NGQ3MjZkMDMwZjVkN2ZlMWYzNjNhN2NmNzJmMGI3ODJhMDc3NTlkZWIiLCI2YzdmZDlmZmM2Y2ZlY2Q3NjVjNGUzZmY1ZDY3YWE4NjI0NWIzZmVkNWRlZjViMDM5NGM2ODA3ZWU2YjcyNTBiIiwiNmIyZTI4NzQ3ZWE0MDkzYzA5ZWFlNGEyMWNiZGE1Yzk4YmMwYjZlNTFiOWZkMzlhYjMzZTdmY2I2MTAyZTVjYyIsImNlNmI4NTgyZTQ5OTljZjRlZjEwMjNjZTVhMzc2OGQ1NDNkYjg2NmVlMzZiMjQ0ZjgyNWFkNDhmZTMxMTFiODciLCIwM2JiOWExNzEwMzAwMmI3OWEzOGFkZDhkNjZmZDA0MjUzYzZmYjU4YTQzMWEzMTJhYWU5ZTdkOWQyYzBhOWQzIiwiZTg4N2MxZDMyZGZhNzQwZGY2NjY1MDZlYjIwOGY0YTZkZDZlYjU0OGFmOTU3MDYwZDYyNjYyNzcwYjhmN2Q2NCIsIjA5YzBlNTUzMzQ0Yzk1MGRjNTE3M2FmNWI4ZjU3NmMxYTU3NzBkYWY0YWYyMjBmZDYwNmMyY2VmZDVmNDcxMzUiLCI5MWQwYzJhZWFiNGM2MDc4MGZmMmIzNGU2YWEzMzEyYzQ1ODI4Mjg5NTM2MTY3MGQ0Y2NjMmY0NjBkMmY2NDkxIiwiN2VjZmVkZDlhY2MzMDA1OGYyOGE2MTA2NDMyZjY1Yzk1MjViNGYxNmY0YzlkYjFiZDk3YjBjZmEyYTRiMjQxMCIsIjQyMmQxY2EyYTE1NmRkYjRkODQ1YjY3YjE1ODMwZDg5NDUyZTVhOTdlNmI5ZThlYzhmOWMxZDBiNmQxMWY4NTUiLCI3M2Y3YmFkMWVlYjcyYmZkNTg5MWJmYjg0MTU3OTk2YmFiYjgzYjg0Mjc3ZjQ4YzNhY2ZiM2RkNzVkZTNiNTIwIiwiNzY3NGY1YzJlNTgxYjdiNzYwNTE5ZWZmMWFmOGY1MGJkODc1MzRhMThiODk2ODczNTg4ZDRmNGI2MzEwNDY1MiJdLCJkN2MzZTg1MTk3YmJjMzMyYTFiM2YwNThmNTFjMjVkZjVlMjhlNjA2MDVhN2E0MjJlNzJmYzFhY2I1NjdjNjlhIjpbImI5YzFjNTlmNWJiZGZmMjI2MWVmOTU3YjAxMDIwODFjNWFmM2JiNTAxOTQyMzg4Mjk4ZTcwMTUyODMxMDY4YzYiLCI4MmM0NTRjMjMyMTJjMWFmNjA1MmEwOTliODk4NWJhZmU4M2Y5MjQ1OTEzYjQ1NzEyYWMwZWIwNWYzNTI0NTNmIiwiNTI0YjdiY2MxNGE2ZDAzODNlYzlmNTg5ZWNlYmNiMzk0NWYyOGUyYWI1ZmYxMTAxZTI3N2VhZGQ0ODk2ODUwNiIsImI5Yzg2YzMwMGYwZDM0OWQwYWM3ZDY4NzJlODQzNmUxOWIyZmFkOTExYTg1OGMwNmMyN2IwZDMyZjc2M2RmYjkiLCI2OTU0OTM3YjlmNWIyYzcwZjVlNjJiM2NlNzI4ZjFlZjY2MDZlYmJiMTU1ODk3MGIyN2U4MWY0YTdkMDJmYzQzIiwiYjEzYmEwZmIxYTBjOTlkNWY5ZDhkMWFmMmFhYjZiM2JkMGNkMjkwMzk5NDEyNjZiZGNmMGJmZTVjNTk4NWQ0NyIsIjkzYzk5NjJjMDk1ZDQxZWM1MTVjNzMxOTRlOThkZmI0MTc0MTMwNjVhY2E0ZWVjNWI5N2Y1YmNiM2MxYzA4N2YiLCI0NWJjYzVhYjNmYjAxNjhjZjk1MmQ5YjU4ZWJlOTFlYTk5NzdiMDE2NDUzMDQzOTQwMDI3MzkxZTM5NTBmZWUwIiwiYWVmZWMxZGQ3MGFlMWYwZGUyMzZmZjM3Y2NlMGY0NzFlZDBiY2YyNzNhZTk1MDgxZmU0YTgxYjVjNjNkNzkxMCIsIjI3ZGZjYmU0NTE5YjQzYjdiMzZjMjZhMzBmZTRkNzE1MTRlODZjYzM0MGI0YjUxNjY2MzEwZWJhZmJiODg1ZGQiLCI0ODIzMjQyYjZhMjdiMjc3N2ZiNGUwMjQ3ODZjM2NmMTNmNDYxNDZkNDI3NDZkYTRhYjczZjdhOWYxMTljMzdiIiwiMzE5YzNiZjhlYjNlYjczNWFiZmNkMjQ0ZWI3MmZjZGUzOWUxNGE5NWM2MTI5YmVjMDU2YWRiMGUxNTM4MGU2YSJdfX0sImFydGlmYWN0cyI6W3sibmFtZSI6ImxhbnJvYyIsIm9zIjoibGludXgiLCJhcmNoIjoiYW1kNjQiLCJ1cmwiOiJodHRwczovL2dpdGh1Yi5jb20vZGp5bGIvbGFucm8vcmVsZWFzZXMvZG93bmxvYWQvdjAuOS4xOC9sYW5yb2MtbGludXgtYW1kNjQudGFyLmd6Iiwic2hhMjU2IjoiODcwMGJiYTBjNmNmMDZmZWFiOGNlNjdiNjg4OTY5ODdhZDM0ODk1MTMzOTI1NmMzZTlkNjUxZjAxY2E3NjBlZCIsIm1pcnJvcnMiOlt7InVybCI6Imh0dHBzOi8vY2RuLmpzZGVsaXZyLm5ldC9naC9kanlsYi9sYW5yby1taXJyb3JAdjAuOS4xOC9sYW5yb2MtbGludXgtYW1kNjQudGFyLmd6IiwicGFydF9zaXplIjo0MTk0MzA0fV0sInNpemUiOjMxNjE0Njg2LCJmb3JtYXQiOiJ0YXIuZ3oifSx7Im5hbWUiOiJsYW5yb3MiLCJvcyI6ImxpbnV4IiwiYXJjaCI6ImFtZDY0IiwidXJsIjoiaHR0cHM6Ly9naXRodWIuY29tL2RqeWxiL2xhbnJvL3JlbGVhc2VzL2Rvd25sb2FkL3YwLjkuMTgvbGFucm9zLWxpbnV4LWFtZDY0LnRhci5neiIsInNoYTI1NiI6IjdlODVmZjJlNzkzMTljMjQ2ODA2ZTYwODFjYzMwMTNhYTc4MjM1ZjRiZWFhYzE2MDQ1NzI0YWU3YTk1NDhmYWEiLCJtaXJyb3JzIjpbeyJ1cmwiOiJodHRwczovL2Nkbi5qc2RlbGl2ci5uZXQvZ2gvZGp5bGIvbGFucm8tbWlycm9yQHYwLjkuMTgvbGFucm9zLWxpbnV4LWFtZDY0LnRhci5neiIsInBhcnRfc2l6ZSI6NDE5NDMwNH1dLCJzaXplIjo1MDM0MTE2OSwiZm9ybWF0IjoidGFyLmd6In0seyJuYW1lIjoibGFucm8tZGVza3RvcCIsIm9zIjoibGludXgiLCJhcmNoIjoiYW1kNjQiLCJ1cmwiOiJodHRwczovL2dpdGh1Yi5jb20vZGp5bGIvbGFucm8vcmVsZWFzZXMvZG93bmxvYWQvdjAuOS4xOC9sYW5yby1kZXNrdG9wLTAuOS4xOC1saW51eC1hbWQ2NC50YXIuZ3oiLCJzaGEyNTYiOiI4OTM5NjE4ODkwMWU3MWY4ZGU4NzUyNDQ2OTk2YmE0ZDc5NTVkZGEyZjcwMDBmZTZjNzgxN2ZhNmZjNWJjNmZlIiwibWlycm9ycyI6W3sidXJsIjoiaHR0cHM6Ly9jZG4uanNkZWxpdnIubmV0L2doL2RqeWxiL2xhbnJvLW1pcnJvckB2MC45LjE4L2xhbnJvLWRlc2t0b3AtMC45LjE4LWxpbnV4LWFtZDY0LnRhci5neiIsInBhcnRfc2l6ZSI6NDE5NDMwNH1dLCJzaXplIjo0MTI4ODYxMSwiZm9ybWF0IjoidGFyLmd6In1dfV0sImZvcm1hdCI6MSwic2VyaWFsIjoxMX0=",
  "signatures": [
    {
      "key_id": "c73b3befa63b2076",
      "sig": "FU8hQB6FaFm9wnmw+brxcOlGBltkZ9ckLEpjBjJ/3a74Thh3EPY4kUb5F+YAoSRYX7EzGO9huVQqWeL+QXaRDg=="
    }
  ]
}' >"$d/manifest.json" ;;
'Linux/arm64/lanro-desktop') printf '%s' '{
  "payload": "eyJwdWJsaXNoZWQiOiIyMDI2LTEyLTMxVDE4OjEzOjA1Ljc0MjE3NTUwMVoiLCJleHBpcmVzIjoiMjAzNi0xMi0zMVQxODoxMzowNS43NDIxNzU1MDFaIiwicHJvZHVjdCI6ImxhbnJvcyIsImJhc2VsaW5lIjpbXSwicmVsZWFzZXMiOlt7InZlcnNpb24iOiIwLjkuMTgiLCJjaGFubmVscyI6WyJ0ZXN0aW5nIiwic3RhYmxlIl0sImF0dHJzIjp7ImRldGFpbHNfdXJsIjoiaHR0cHM6Ly9naXRodWIuY29tL2RqeWxiL2xhbnJvL3JlbGVhc2VzL3RhZy92MC45LjE4IiwicGFydF9zaGEyNTYiOnsiMDQwMmM0MzNiMzc4ZmZjZDU0MWNmNmU3ZjczY2NiZmRhNTg2NjYxZWQ1YTkyM2U3YWY0NTEwMzQwODMyNDY3OSI6WyI0ZjQ3NjEzOWViM2U5MWM3ZWMxYzYxYjYxMTVmMDRlZGRiMzhhYmE3ZjdlMjNjZGU1MTM1MDNlMDExZDQ5Y2E5IiwiMzU3NDRiOWU4NjJkODZhYjIxMTg0OGE5NzBjZGEzNjNjNTY0YTBlZWQ0OTY4ODZhMWZjZDI1ZmYxNTE5NWVhMyIsIjJhYzRjYjM0MDdhMDBkOTlhNzZhYmUxZGRhOTE2OTA4NDcyNzExZjhmZDdkN2NiMjIxYmNkYjY3Y2NlY2NiMTkiLCIzNWVkOTI3YjYzODk3ODllM2IxMjk3MjZkNjZiNTBmMjk1NzliZTMzNjY4NDM4YzExYjI4ZWI0NzA4ZmRkMmRmIiwiOWY5YmMwZTk0ZmVhN2IwMzgyNjNkYmM5MGQ1N2E5YjI0ODI2YzM2NmY0ZWJjZmU5NmQ2MjBjMTM4NTIyMmQ5MyIsIjA4NzE0NGEzYzY5YzNkY2ZmYmFlMGM3NmRmMmYzNTc5MGNmZTY1NDJmNWJhOTBmZGFjYWE2NTgyNzAzZjUzNjciLCJlMWM1NzhjMDExOGU5ZTgzMDQzMzc1NTZmNTg4M2RiYjViOTMyYzMxNmZmZDA1MzU4NDE5ZTQwOTQ2NGIwNDkzIiwiYTc0MDZiZDM1ZGUwMDM5NDZiMmZiNWViY2MzMGVlNWQ4ODBiZGRhMDEyZGEzOGE5MTQ0MGZmMTQ0ODUyNjk2NSIsImE1M2E3YTM0ZDY3MDJkZjhiZWRkNWJmNGE3NmMxZDNkNWU0ODRiODQzOGEyMWJiZjE4OWYzNjQyNzYwNDAyOWQiLCJmM2I5MWY4OWE1OWNlZTE0MWRlNjNmZjBjNTAzMDc0ZGE4NzJmOTgwYjQ1NzE1N2FlMDU1MTgwMGFmMDFiOTU5IiwiNzVmZTViMGE0YTllOWEwMDE0NDQwZTIwY2I0MDhmOWE0ZmJkY2IzOTM2OWNlZWMxNzI3YzM3OGY5YzI5ODBiZiIsIjNlOWQ2YTM3NzUyMWQ0NjVjNGQwZjQwMmNkMjlkMmFjMjI4YWNkOTBhYmVhMWEyOWVjY2UwMzA5NWYxZDkyZmMiXSwiMGJhZDNhYmVmOWFkZjNlMGUyMmYzMjdiYzI0MWZlNTBjYWUzMGMzZDIxYjg4NDQ0OThjZTliNzRiZGIyOWNhZiI6WyIyYzAzNGZkZGNkNmYxY2VhZTJhZDU4ODhjOWJkNDc3YzViMzU2OWE0ZTY0MTE3OGNmMzdiMWI2NzkzMGMxZTk4IiwiNzk1OGJlNWQ4ZTJkMzJlNTQ4MTUxZWJiZDBlMjYzMzIzODhiNWZhOTE1MDFmMDA0ZjllYzIyZjEyZTRjMzlmNiIsIjkwN2NiODgxOWRhMzNhYzA5YzM2ZTgwY2Q4MzQ5ZWQxOTFjNTBmMzIwNTYzNDdjMjU0MmRiMGRjNDBmYmExNTciLCI4ZWVjZWU5Yjk1YmM4MGYxOGI3NGE0ZjIzMDZhYzY5YjgxYjdlNWJmOThhZDU5MWU4MzYwMTEzMTgxZGFmMTdjIiwiMDNjYjA2MTYyNmMxYTQwODA3Y2RjNTI1YjcxZWZlN2VmZDFlNzdjMDJiMWQ4ZTNhMTExOWRhOTc4MDAxNGMxMCIsImViMjY2YjIzMDBiYWYxNGJkMjY5M2YwYmRmMjMxNzQ5NmRkYWZiOTNjYmQ1NjQzNmJhYjJhODg0MDlhYjQ1ZTYiLCIxZDY4NDUzYTMyMjEzODI2OWVkMDllY2ZhYjIyZGRkOWEwYmJkODg3N2IzNGZiODY5YTJiYzA0OWVhOGJlMTM2IiwiYjA5NDhkZDZjYmUyNzA0NTI3OTg4NjYyN2FiNGZjNzA4N2VhMTc2NGVlN2NlNTU4MWIyYTFmZWEyZGI3ZGE0YiIsIjllNWE1NmYxNjNmMzNmNDAyOTUzYmU3NTYyMDIxMGRiNDQ1YmU4MzdlN2VlYWVkODA4NDI2YTA2M2I2ZmZkN2EiLCI5YjNkMGIwZTEzZmMzYjE0MmJlZmYzYTcwYjI5ZTJhZWQzMmI0NjA2NGVhY2MxYmEzMDM4ZThiYjVhYzJlZDg2Il0sIjE3YTc1ODkxZDZjMzFmYjkxNWRjZTQ4ODZkODg0YjQ5NWJjZWI5ZjQ2NGE4NWFhOTlhMmQ3MTA3MjBlMWY5NWQiOlsiNDQ1NWQ2NDA2M2JhYzI2ZmMxMzkzY2NiOTc0NTUzMTRjNGU4ODg2YTU2MjY4Mzc5YWEwZjk3ZGNiZGFjOGE3ZSIsIjRlZDZiMDJhMzg4NDAxMTAzZWQ4Zjg5YjVhMTgwN2U5ZGZhMDc4MmE4NDJmYWIyODllZTM3NjAxYTY5MjEyYzIiLCIzYWU3ZWNkYTQxMmY2YzE3ZmQ1MjU4YTI1ZmVjYWZjNjdmOWE4ODQyMzgxMDgzMGQyZTFiMDBlNzRiNWQzYmMyIiwiMTc4YzlhMmU2MjI1N2M5ZWJlNGYzODA1YmM2YTM5MjAyNmFiNjQzMTdlNjhkOTQ3OWUxOGVkNDAwMWMwZDlkMSIsIjM3MzVmMTBhMDEzNmZmMzBiNWZjOGYzN2RkYjI3NjFkNjQ0MGY3NzIwNGIxMGY1Yjg4ZjEwZTIxYTNiNTExN2YiLCI5MjU0OTYzNGQxZGVlYzk4OWVjMDQ1YzcwN2U0Zjc0YjFjMDVkNzcwNDcxOTc1ZjI0YjBmOWViZjRhM2RiY2FjIiwiMmFlMmI2ODNhNTJiZTM3ZTc2OWYwNDk3YWI2NTMzNTg3NjViNzgwZTgxZTg5YTZlYjk4OGQ2NWY1NmZhYmI3OCIsImNmMmQ5YWZkNDBkNTI5NWRhZDA2ZjJiMjllNWRjOTk4NzNkZTc1ZDgxZmU1NDZhNDMxOGIwM2Y5YzlmZGUyYmYiXSwiMzAxOGM2ODA3NGFkOTIwZWM3NTg3MGQ5ZTU4NjA1Y2ZhNzI4ZjUzOGQ1YmI3ZTUzZjk3Y2I2MzQwN2M1Y2NiZSI6WyI5MDdjMjAzYTUyYjVlMjkxMjNiNjNhNGI0NmNmZjljMjNjYTQ4NzFlMzE0MzhlYTkyYTBiMjY5NmQzMTNhYTg0IiwiY2JjZmFmNjEyYjMwZDJjYzkxYjUyMTVhMDNkNDkzMjA1NzNiZGU4YjY5MjVmMjMyYmFkMjFlMjcxN2YyNDFjZSIsIjE3MmEwODc0M2U3OWVhNDJmMmRhZjI5YzcxYzU2YjUyYzY5ZDU2Mzk4NDExM2U1MzcwOWMxNDI3ZDE0YzI2N2YiLCIwOTI1ZTVkMTc4YWYwYjJmOGRmMmRhYjdkOGJhNjI3YjRmZGNiYjQxOTE0ZjllNDBhMDNkYzc0ZmE5ODFkZTE0IiwiZTNkOWY0MWEwOTg1ZTA5ODEyNjFhNTlmMDY5M2QwMDE5YjI5MGQzYWU0NTUzNWE1NTJjNjhkNjRhZWRjNjIyNSIsIjc5NDk2Y2ZkZjBlY2RmMmNlMjg4Mzk5M2ZmMWMyOTk3MzJkMjViZDY5ZTI0YzMxMDZiMDE5ZWJhMTc5Zjg3YjMiLCI3ZTJlMTI1NDQ2MGQ1NGQyMTRmNTFkNDljYmJiOGMyZDIxNjcwMTE1MTYyOGVhZmI4MDQ3YTZhMTI4ZTI5ODM0IiwiNDYwMGEwY2NlYzQ3N2QyMDQ4NTY1Yjc2YmNjY2Y5YjQ1ZDdmYzQ5YWUxZGE0NzZmMGE2YWJjZjZjMWY2OGMyYSJdLCIzMGFiMDI1ZWU3YmQyODZiNzExNmZlYTFlNDUzODk1ZjU3MzZkNTYzZGY1OTlkYTBlMDQ2MjA2YWM4OWJiNDQ1IjpbIjYxZjE0ZGFhYzJmODU1YjU3ZTZjOTI2OWM4YmFkOTczZmRhZjdkMzUzNTBmNDk2MjI3ZTFiODY5ZDY4NDU4MTMiLCI1YzNkMWI1NzU2ZmFiNDY2Y2YwNTYyZDUxZWFkOWU5MmRkZTQwZTViMTk0MTRjNDJmYjQ2MDI5NDE3ZDAyYzI3IiwiNDRkMzU5MmZkZTMwNzMwNGRlMjkwYmE5Zjg3NTNhYzUxMTkzOTUyM2FmN2JhOGM3ZGRjMjU3NjAwZDcyNWZmMCIsIjY2MTE4M2Y4NDBiY2QzZGE2NWU5MTAyMzIzMWRkOGI2MjdhMmJjOTNhZjQxNWZkM2MyZmNkZDVmZTUxNjZlYjciLCI1NjA4MjZmODY4NzhkOTYzZWMyOWJkYTNlNjFkNjQ1MWJjOGI4ZmE1OTY4MzhjNjg1NmEyNzIwOGY3MzRkNDVkIiwiOGM5NGRlMDUxNGM2ZTdjZGZhODkyZjc2MDIyZmZiOWMzYTIyNmIzYWIwOWYzMjgxOTdjNDZkMGZhMjhkZDBkYyIsImIxZTcxNTJlZGUzYzQyOTA5ZGQ3ZWNhZTFkODhjMWVlOWNiMmUxOGM0ZWYxM2M4ZGY3ZDE0NjgzZTZlZDRjYjAiLCI4MjU0NGVlNDhkNGM0MjE4Yzk3MDYwYTAwNThlNDVjMGMzZjFlM2U4N2UyN2RlNDVkZDJkNDgyZTRmYTAyNjlmIiwiMjA3OTQ3MjA1NWU1YTc4NjBiMmNjMTUyOWI1ZWE4NGY1MTNlNGZhZTA4OGJmZjJlOWZkNzM5ZDRjMmQyMjc1NCIsImQ3ZGRjMWU3MjgxMzU0YzA0MzYyNDA4MTYwMWIzYjA3OWY4NTBiOGFhOWRhYTNmODc4MjlkNzk2N2Y5Y2U3MmIiXSwiMzRiMDQ1YTliNGNjYTY3MjRhMDE2MDVkMDk1NzIzNGUwOTFhMDBlYmU5NTNiNTQxMmY0NGJlMWRjYWI5ZDBjZCI6WyJmZjdmMDIzODEwMmFmNzY3NGI4NWY5ZjUyMzA5ZDU5YTg3MjhkOTYwNzlmZDZhNDUwNDRjMGUzNTUyNDNlZDk4IiwiMDhmZmI3YjYwNjI1NjFjNTllZGJkZDNmNDAxYWNiZjYxZjc1ZjJlMjNiN2Y4NmRhY2Y4YjZiMmEyMzdlMjdkOSIsImU3NDY1OTdiOTc1M2JhODgzMzZiZGEyMWMxOWQ3YTM1Y2Q2N2RkYmFiODVkMGZlZTczODZhZmVhNjU2NGNkMzQiLCJkMGQzNzViMzM0ZGU3NGNmNzIzZTU3NDVlZTFlZTY0NDZhNDdmNzk4MWVmOTlhNGE5NjFjNTM4Mzc4NTI1OThjIiwiZGQ5MmFiOTQwYjQwNzZhZmE1YWNjODI1MDJkYTkzNjE4M2RmNDk1YzUxYmUyMTM2ZjdlNWE5NWI1OGYzYzA0NCIsIjRhNzg1MzgzMDk2NGU4ZGRjOTRkNjE3MWVlMDZiNWMxMWVmMWNlZDBkMGNmZjM5Y2NmN2I0NzM3MzU1OTY0ZDIiLCI4OWJhMzNjNTk3YjQ0NWFjZTQxODZhMDFlMGI0YjIwNmU5YTVlOGIzOTE2NGUwNTdiODljNDY3MzA0MGZmYzZmIiwiNTI3Y2ViMWU1ZjhiNjllNWMxN2QyOGQ3YjNkY2Y3MzEzYjg5NTM3ZmU1MTJhYTkxNDUwNDA3ZTBmNmQyNGY1NiJdLCI0NTY5MDFjOTY3YTQ0MmY3YTZiNjU5NWI0YTExZDM5ZjkzMzljOGFjMjgyYTgzYjFmOTgwZDkwMjUwYWE3ZWRmIjpbImVlZjllNjU0ODFiM2E2MzZkNDBhM2Q4NGY4OTAyNjZlZTJiYWJhOTk2OGZiM2Y5MGRjZWRjNDVjMGYzZTUyZGMiLCIyYmNkYWI0MTk4NWQyYjQyZDIwNTY1MWQxZGNjYTRlODIzNWNlMTU3OGIyNjMyMzYwMTEzNTNkYTNiNmEwMDg3IiwiNjA0MGM2MzkwZmFmMzNiNWVhMjgxY2EzZmM5MDc4MzBlNDVjYjkwYjU5MGRlNGM2MmNkOGM5NzdmZDQ1NTUyYiIsImRhZGNjOGRmODc3MGJiNjliMDJhNjE2YmFjOWM4NjViMzRkOTUwYjE1OWI2ZTY1NDFiN2YwMmFmYjg1NDBmMWQiLCIxODA2MzUxOGYzMThlMTk4YzYzNTdhNGJlMGU5OWU1NDdiNzQ5ZTA4OTM2YTZkMjhiMmVjOGViNjJhZjFkMTg2IiwiYmExMzM3MmM0YjNiODFiOGE4Y2MzMzZjMzE5ZmU1YTc3NWVkMmJiYmI2YjMxYzVjNTQyZTY5MDcyODFiYzQyMSIsImE4MDM1Y2M5MmQ5MTFkYjNjY2ZiMGUxOWY5ODYzZDIxZmI1ZjZiOTJlZWEyNzA2ZWY5YTYwMmMyNDU3MjNlMDEiLCIyOWU0YWI4MzM4ZTU3ZTMxMjcxNTZmZTlmNmE2OGY1NTBlNWUwYzkwZTUwMWE2NDViNDliOWJhY2ZjNDhkM2M3IiwiNzFhOGZiMjllZTdjYTIwZmFkZjcyMDllNjY2NzRkZTRmOTQ2YTU4M2IxMzMzOTg4NDgzMDY5ODYwOTA3NDIzMSIsImM2MjdiNGRjODIwN2FhNjBjZGEwY2NiMjQwOGJmZjg5Nzk5YThhZmIzYjRjNjZjNjc5YTUwM2RkM2YxMGY2NzIiXSwiNTQyOTBkNzg0ZTk1MjMxM2QyMTZlMGZkMzEzMGVhM2NmNWQxZmRhNDM3NjhjMDEzMzc0MGRlYTQzMzliMWY0YiI6WyJmMjg0ODcyNDEyOGQ3MDJlNWZhOTg2Y2I3ZDI2MmU3MzY0OWRmMjUwNzFiMWUzMDE0NDg1YTQyYmI2OWQ2MmZiIiwiMDdiMTI0MzNlNTJiOWM5MTA3ZGE2MTY4NzcwNjRkYjgxMjVkOTE3MDFiZWE4NzdjZGQwNDBhNWU2MGU2ZTk0MiIsImMxNDBkYzMzMzEyY2NjZGM5NTRiOTBjMjNiNjA4OWQ5NjBmNzY0ZGY2NWU0YWM1MGQwNDNiMDEyYTA0MTEwMWIiLCJmYWNmNWQ2OGNiMzVkMGI0ZTkxYTczYzY0ZTIyMzJmNGViODA4ZTRjMTk0YWIzZGFjMWY3ZGRlZjZjZTFjMGEyIiwiMzJjYjc3YzlmODZlOGExMTc5OWJmMjk0ZTg2NDM0ZTYwYjI2NGZhNGIyNDA2OGQ0ODA1YzVkZmIxNjliMjU5NCIsIjUxYzJjZDY4NGI0MjIwMmYzNTlhNTdhNmFkZmJiOWRlZjlhNzZkNzFhYjQ4Njk0ZmI2NzExNTdkMDcxMjg2OWMiLCI4ZTBmNmRmODViZWRlZTE1ZWI4YWZmNjE4ODk3YWI4Nzc4OWFkZjg4ZjI1NmE0OThkZTZlNzQ3MGU3NDIzZTQzIiwiYzVlYWQ1NmQ1OTNkNDNhNGE4ZWUzOGZhYzI2NTU2N2VjYmU2M2M4ZmIyODEzZDQ0OGU2MzFmOGM5OWNkOWZkZSIsImY5ZDIwOTY3Nzg1ODhmZDJlMWZjZWY5ZjIyODhjZmJjOTMyNTVkYjY2ZjRkMDA4MzdiZTgzZGFiMzdkNDYxYjMiLCJmMTdhM2RiZDU2ODQ4YThiZWQ3MDNkYjVlMWQzODA3YzAwOWIyZjgwNTcyYTRhY2UxYTYzNjUyNmVkMzc1YWNmIiwiZjcxZDNhMzE1NmUxNTg5ZmNhMzA5OWE5OGQ3ZDc5MTE2MGU5MmMyMmViYzQ1NDNmOWE5ZDVmYWJjZGJkMTNmNSIsImIwMTc0ZDUyN2NiMjhjYmZjOThjNDRmZWY0YjY2YmMxOWNjNTI1NGUwYTc1YjA2MjFhZDg3MWQ2NmYxZWE1MjMiXSwiNzljZGNiY2E3MTRiNzdiYjE4YWE5YzNiNDI4MTgzZjMxZWU2MzQzYzc3MDdlY2FjYzdkYTkxZmYxNWY0NDkxMyI6WyI3N2ZjZGQ4YjI3NmJlNDc4MTZlYmRhZGI3NjE2NTgxYjZiNWU0NmE2N2E4NmNkNTcyYWRmYmQ2NmFlNDZhYjJmIiwiZDI3OTc0Y2VhMDI3YjZiODZiZTZhMzU0ZWVlYTJlOTMzOWMwMWFhMDE3NjNlYzFmNjJjMmMxZjg1ZmYzMWZmYSIsImZjMTFhZmI0Y2MwYWRlZDZkZWRlOWZhMTQ2YzkzM2UxZDJjYzkwYzllMjVmMmYyMWQ3YjViNzdkY2U3OGRjYTUiLCIxZTgyNzc0YzBjMWZlYzRlOTdkYTRjNTQ2ZTEwNjIzNjRiNDVhMjUxNGViYzRmMzZiN2ZhZWM5YmFlZDgzYzI4IiwiMDYzZGJmYTAwN2M5ZTlmMDEwZTUyNTc4MWRmNzk2M2Y1MmExM2Y5NDA3ZGM4Yzg4Mzk3YmY0NzVhNjVlNzc4YiIsIjI1YzI2YzlkNDVhY2Q2OTdhYzlhNzY4Mzc2YzA4Njc3ZjRiNTVlZDZlNWU0OTFkYTExMzlmZWZhNzIwYjZiZDEiLCI1NjA2NmZiNTg1MTE1NDJlZDQxNGMwOWQ3YmU2YzVmMmE1YzE3OGNiYjI2NWMxNjNjZDRkYTQ0ZTVjY2I1MTkzIiwiZWJhY2M3NWUzOTFmNmUxZmU1MjJmNmEwMzQwMjE5MmM3MmZlODA0MjUxMjI1Yzc5NTY1NzU5MTRlMTJhMWYxMiIsImE5N2IxMjVmNWM0Mzc3ODQ3M2ExYTU2ODQ0MzlkNmQ5ZWEyMDQ3OTZiNDAzMmJhYmFjNmY1ZGJhODU2NDg4NmQiLCI1MjkzODI4ZDNjODJhMjZhMTJiYzE3OThiMjBjOGRjYTU0NDY4ZmRjNDM4MDQ2Y2RjYmZhYTE4YmUyNDUzM2ViIl0sIjdlODVmZjJlNzkzMTljMjQ2ODA2ZTYwODFjYzMwMTNhYTc4MjM1ZjRiZWFhYzE2MDQ1NzI0YWU3YTk1NDhmYWEiOlsiZWYyMDEwZTYwNTQ2NjM1YWI4ZTg3NzE4Y2M1ZGIwODJhYzVkYjMwMDU1MmZhZmFiNWRmMmRiMzg5YjY1MTJkMyIsIjkwYmEyNGIyY2MyZmJkMTNkNDM0M2QyMDVkMzZhMjA4NjFlYjgyMDMwMmYyMmIxNjgwNThjN2ZhNzM1M2RiM2QiLCIxYTQxOThiYjE0ZmY0MzA3Mzc1ZDM0NTVmMDNlY2UzNjJlMThkZWM0Njg0YzU2ZWVkZmM1ODAzMGUyMzg5NWY4IiwiYjM0MTMzMTdkNTFmZDI2MjU1YTU2MWViNzA3YmI1NDE3NTNlZDIwNDg0YmQyODZjNTg5YzM4MGUwNzdmZWMzMiIsIjFhMDM2ZTFiYThkN2UyMWJjYTk1NmE3MTVjNTc2ZThlODc4Njc0MzdjY2YzY2M2OTdlOWI4MWVhZWQ3ODU0NTQiLCIxODlhMDNjY2Q5NzkxYTllMjJiNWJiMTdhOTNjZDRmMWQ5YTc1YzI5OWFhODViNTYzZTc3OTJlMWE0OTJiMjdjIiwiYTM3ZTU1NDBhZmM4ZTlhNGE2YzRiYmY5ODM2ODZjYzJmZjU5ZWU5YmM4YWVmYzQ2OTM1M2NmN2I4NDNiOTI0MSIsImRkZGQ0NmIxZTQ2NjFlOWE1N2E2ZjY2N2NhMzZhNGM1YzQ1NDU3ZjcyZjc3OGYzMmExODkxYTAwNGYwNzZjNWQiLCJjOTFkZGNhMDI3ZWU5YjRjMzA2MDhiNTQ3ZTYyOTg2YjMzYTY2NDc0Y2VkNmU5YmUwMDA4MWNkYzY1YWU2NjEzIiwiNDliZDkwYjcyOTJjYWM2OWE4NjMxMDAwYmFjYWM4Yjg5ZTg1OWE0ZDg5MWJiOTBmYjNlMWY4NWQ4ZWVlMmYyMyIsIjM3OWM5NTg3M2FkZjNjMTI1OWZjODQzMjU3ZWYzNTExNWFhY2E4NzE4Y2I4MmRhYzcxZWZlYTA3YzA2YTBlMWIiLCI1ZDZiNWFkNzYxNzZjMjZhNzc4NTlkYzYyZTgxZjFiZWZmMjViMmRmZTE2YzdiZjNkOTZlNTE2ZDkwN2Q3NzlkIiwiYzU1YmZiZTE3OGZjYTljN2NhN2VmMTUyMzJhZWFhMWFiMjhlYjYzNGJjN2RiNzM1OGY1MDRmMjIwNmU4Yjc4NiJdLCI4NzAwYmJhMGM2Y2YwNmZlYWI4Y2U2N2I2ODg5Njk4N2FkMzQ4OTUxMzM5MjU2YzNlOWQ2NTFmMDFjYTc2MGVkIjpbImE0NDRkODViYzI4ZTM5ODMyNTEyODIxNzkzYzQ1YTVlOTk1ODU0MDVlZTU2MDgxOGIzZmU1NDk5ZWI4MTc3NmMiLCI2M2U4YjRmMDg2NWMxNWM1OTYyNGQ4NjJmMTgwZDA1MjVlZWEzZTVkNjcyYWUxZTEyMjk3ODk4NzNmNzM2M2I5IiwiMWIxNGZlZTcyYzRmNThlNTkzOGUwMWE0NjI2OWExNGFhMTE2ZTY2ZmFlZmE2ZGI2ZjhjMWNhZmMxMWIxZTk3ZiIsImUwNjNlMzdkNDFjOWFiM2EyMGRjMDA4Y2ZhZjVhMTI1OWY3ODEwNjFhN2Q1YzI3MTI4Y2RhNGRhYWU5NmU4MWEiLCI5ZjgxZWEwYWE4NDE4NDE0ZDI0MjA0NjE1NTJiYjFiZGY0MzM4OTQ5NTIwZmJmMWFlMGEwOWM2MTJkMzllZjQ4IiwiN2QxYzgxM2IzZjZmZTRiNDdjMDU3MWYzY2UzNWEyZTZiZTQ1Y2I1Y2VkNDEzOWI2Y2U3ZDMyZjU2OGUwODE3NSIsIjkwNTIxZDMzYTI0NDg3YzNjYzgwZGQ3NmFmZjIxMDhiODcyZDg3ZWIzNTVhNWE0MTNkYjJmYTI4ODA4MTVjYzgiLCIyZjVmMDc4OTIwNzk5YmIxYzVhNzdjMmVkMWE0MzI5NmIwN2FhYjQ3Y2NlZDgxZjA1OTEyMTgxZTQwZmQ3NmUyIl0sIjg5Mzk2MTg4OTAxZTcxZjhkZTg3NTI0NDY5OTZiYTRkNzk1NWRkYTJmNzAwMGZlNmM3ODE3ZmE2ZmM1YmM2ZmUiOlsiMWQwYjg0NzIwZmEzZGI2NDAyMDQzNGYzZGRjYTcyMGI0ZmNhMjIxYWZkOTgwMjdhNTQyNDc3NjEzOGFjNWIwMSIsIjIyNWU3NjRlMmM4ODc5NTlhNTk2OTNkN2Q2NGVkYmViYjVlZWY4MzUzNmIxNDdhMDBkMWVjYTJmYTdjODBmYzIiLCI4MzdmZTY1YTgzYjU2ZmVkODE0MTMyM2U2ZDI0OTc0NDU0NWI5NWJiYjRkOWRlYWI3OGQ0M2I5NzMyYTM2MTM3IiwiMWM3MTQyNGNlMmU4MGFlYTg0MDUxNWUxYjAxNDE4NmMwNjNhN2NjODI1YTM4ODQ1ZWNhYmEwOTczYTYyNTU0MiIsIjhjNGQzZDlmMmNkMjRmMWEzYmZjMTkyNzQ1NTViMTY5ZGNlMTNhMWQwZjMyY2YzODhkNzhmZWNlZjQ4Njc5MzEiLCI1YjFhYTY2MTU3MjMwNWVkMWE0NTRhODU5MmM2NDA4N2Q3MDI1ZWJlMDM2ZjNkNWU0YmRiMDM3YjhiOTYyMDU1IiwiM2Q1YzU3ZmYzZDU1ZjQyOWM0MTk3MDI3NDMyNWI2ZjFkYjAxMmFmMjcwYTg5NTVlNjNlMDA4NWMzZDA4Y2E5NyIsIjBkYjIxNGE0NjZmODhkM2M2NDM4MTQwYjk1YWI1ZjJkYTQyY2Y1MmUwZWE2ZjhjOWFlNjdkYzhmYjQ5NDk5YmQiLCJkMDY5MTUyN2ViNWI2YzAzZDFjMjRlZjNmYmE0NTU2MjY3ZWJhMzJhNjczNmYwZTVhOWI1NWQyMzQxNDc5NDg1IiwiZmVkNzdkMzBjNDY2ZjU5M2I2YTZhOTlmZjlhMTZhMGNjYWU4MDJjZDVlMzNhODA2MWYwOTcyM2VmNjk2MDI2OSJdLCI4YmU3NjZiZmM2NTE3NmM0M2JkOWU3Nzc1MDkwYmQ4NWQwNzViMmVjNTM0OTdjMWQxZDk0NGIwMGY4ZmFlZWE1IjpbImU5NTI4NTY2MWNjZjI4M2UyMjMzNDk0NGQ3MjZkMDMwZjVkN2ZlMWYzNjNhN2NmNzJmMGI3ODJhMDc3NTlkZWIiLCI2YzdmZDlmZmM2Y2ZlY2Q3NjVjNGUzZmY1ZDY3YWE4NjI0NWIzZmVkNWRlZjViMDM5NGM2ODA3ZWU2YjcyNTBiIiwiNmIyZTI4NzQ3ZWE0MDkzYzA5ZWFlNGEyMWNiZGE1Yzk4YmMwYjZlNTFiOWZkMzlhYjMzZTdmY2I2MTAyZTVjYyIsImNlNmI4NTgyZTQ5OTljZjRlZjEwMjNjZTVhMzc2OGQ1NDNkYjg2NmVlMzZiMjQ0ZjgyNWFkNDhmZTMxMTFiODciLCIwM2JiOWExNzEwMzAwMmI3OWEzOGFkZDhkNjZmZDA0MjUzYzZmYjU4YTQzMWEzMTJhYWU5ZTdkOWQyYzBhOWQzIiwiZTg4N2MxZDMyZGZhNzQwZGY2NjY1MDZlYjIwOGY0YTZkZDZlYjU0OGFmOTU3MDYwZDYyNjYyNzcwYjhmN2Q2NCIsIjA5YzBlNTUzMzQ0Yzk1MGRjNTE3M2FmNWI4ZjU3NmMxYTU3NzBkYWY0YWYyMjBmZDYwNmMyY2VmZDVmNDcxMzUiLCI5MWQwYzJhZWFiNGM2MDc4MGZmMmIzNGU2YWEzMzEyYzQ1ODI4Mjg5NTM2MTY3MGQ0Y2NjMmY0NjBkMmY2NDkxIiwiN2VjZmVkZDlhY2MzMDA1OGYyOGE2MTA2NDMyZjY1Yzk1MjViNGYxNmY0YzlkYjFiZDk3YjBjZmEyYTRiMjQxMCIsIjQyMmQxY2EyYTE1NmRkYjRkODQ1YjY3YjE1ODMwZDg5NDUyZTVhOTdlNmI5ZThlYzhmOWMxZDBiNmQxMWY4NTUiLCI3M2Y3YmFkMWVlYjcyYmZkNTg5MWJmYjg0MTU3OTk2YmFiYjgzYjg0Mjc3ZjQ4YzNhY2ZiM2RkNzVkZTNiNTIwIiwiNzY3NGY1YzJlNTgxYjdiNzYwNTE5ZWZmMWFmOGY1MGJkODc1MzRhMThiODk2ODczNTg4ZDRmNGI2MzEwNDY1MiJdLCJkN2MzZTg1MTk3YmJjMzMyYTFiM2YwNThmNTFjMjVkZjVlMjhlNjA2MDVhN2E0MjJlNzJmYzFhY2I1NjdjNjlhIjpbImI5YzFjNTlmNWJiZGZmMjI2MWVmOTU3YjAxMDIwODFjNWFmM2JiNTAxOTQyMzg4Mjk4ZTcwMTUyODMxMDY4YzYiLCI4MmM0NTRjMjMyMTJjMWFmNjA1MmEwOTliODk4NWJhZmU4M2Y5MjQ1OTEzYjQ1NzEyYWMwZWIwNWYzNTI0NTNmIiwiNTI0YjdiY2MxNGE2ZDAzODNlYzlmNTg5ZWNlYmNiMzk0NWYyOGUyYWI1ZmYxMTAxZTI3N2VhZGQ0ODk2ODUwNiIsImI5Yzg2YzMwMGYwZDM0OWQwYWM3ZDY4NzJlODQzNmUxOWIyZmFkOTExYTg1OGMwNmMyN2IwZDMyZjc2M2RmYjkiLCI2OTU0OTM3YjlmNWIyYzcwZjVlNjJiM2NlNzI4ZjFlZjY2MDZlYmJiMTU1ODk3MGIyN2U4MWY0YTdkMDJmYzQzIiwiYjEzYmEwZmIxYTBjOTlkNWY5ZDhkMWFmMmFhYjZiM2JkMGNkMjkwMzk5NDEyNjZiZGNmMGJmZTVjNTk4NWQ0NyIsIjkzYzk5NjJjMDk1ZDQxZWM1MTVjNzMxOTRlOThkZmI0MTc0MTMwNjVhY2E0ZWVjNWI5N2Y1YmNiM2MxYzA4N2YiLCI0NWJjYzVhYjNmYjAxNjhjZjk1MmQ5YjU4ZWJlOTFlYTk5NzdiMDE2NDUzMDQzOTQwMDI3MzkxZTM5NTBmZWUwIiwiYWVmZWMxZGQ3MGFlMWYwZGUyMzZmZjM3Y2NlMGY0NzFlZDBiY2YyNzNhZTk1MDgxZmU0YTgxYjVjNjNkNzkxMCIsIjI3ZGZjYmU0NTE5YjQzYjdiMzZjMjZhMzBmZTRkNzE1MTRlODZjYzM0MGI0YjUxNjY2MzEwZWJhZmJiODg1ZGQiLCI0ODIzMjQyYjZhMjdiMjc3N2ZiNGUwMjQ3ODZjM2NmMTNmNDYxNDZkNDI3NDZkYTRhYjczZjdhOWYxMTljMzdiIiwiMzE5YzNiZjhlYjNlYjczNWFiZmNkMjQ0ZWI3MmZjZGUzOWUxNGE5NWM2MTI5YmVjMDU2YWRiMGUxNTM4MGU2YSJdfX0sImFydGlmYWN0cyI6W3sibmFtZSI6ImxhbnJvYyIsIm9zIjoibGludXgiLCJhcmNoIjoiYXJtNjQiLCJ1cmwiOiJodHRwczovL2dpdGh1Yi5jb20vZGp5bGIvbGFucm8vcmVsZWFzZXMvZG93bmxvYWQvdjAuOS4xOC9sYW5yb2MtbGludXgtYXJtNjQudGFyLmd6Iiwic2hhMjU2IjoiMTdhNzU4OTFkNmMzMWZiOTE1ZGNlNDg4NmQ4ODRiNDk1YmNlYjlmNDY0YTg1YWE5OWEyZDcxMDcyMGUxZjk1ZCIsIm1pcnJvcnMiOlt7InVybCI6Imh0dHBzOi8vY2RuLmpzZGVsaXZyLm5ldC9naC9kanlsYi9sYW5yby1taXJyb3JAdjAuOS4xOC9sYW5yb2MtbGludXgtYXJtNjQudGFyLmd6IiwicGFydF9zaXplIjo0MTk0MzA0fV0sInNpemUiOjI5NDMwOTY3LCJmb3JtYXQiOiJ0YXIuZ3oifSx7Im5hbWUiOiJsYW5yb3MiLCJvcyI6ImxpbnV4IiwiYXJjaCI6ImFybTY0IiwidXJsIjoiaHR0cHM6Ly9naXRodWIuY29tL2RqeWxiL2xhbnJvL3JlbGVhc2VzL2Rvd25sb2FkL3YwLjkuMTgvbGFucm9zLWxpbnV4LWFybTY0LnRhci5neiIsInNoYTI1NiI6IjA0MDJjNDMzYjM3OGZmY2Q1NDFjZjZlN2Y3M2NjYmZkYTU4NjY2MWVkNWE5MjNlN2FmNDUxMDM0MDgzMjQ2NzkiLCJtaXJyb3JzIjpbeyJ1cmwiOiJodHRwczovL2Nkbi5qc2RlbGl2ci5uZXQvZ2gvZGp5bGIvbGFucm8tbWlycm9yQHYwLjkuMTgvbGFucm9zLWxpbnV4LWFybTY0LnRhci5neiIsInBhcnRfc2l6ZSI6NDE5NDMwNH1dLCJzaXplIjo0NjYzMjg5NSwiZm9ybWF0IjoidGFyLmd6In0seyJuYW1lIjoibGFucm8tZGVza3RvcCIsIm9zIjoibGludXgiLCJhcmNoIjoiYXJtNjQiLCJ1cmwiOiJodHRwczovL2dpdGh1Yi5jb20vZGp5bGIvbGFucm8vcmVsZWFzZXMvZG93bmxvYWQvdjAuOS4xOC9sYW5yby1kZXNrdG9wLTAuOS4xOC1saW51eC1hcm02NC50YXIuZ3oiLCJzaGEyNTYiOiI0NTY5MDFjOTY3YTQ0MmY3YTZiNjU5NWI0YTExZDM5ZjkzMzljOGFjMjgyYTgzYjFmOTgwZDkwMjUwYWE3ZWRmIiwibWlycm9ycyI6W3sidXJsIjoiaHR0cHM6Ly9jZG4uanNkZWxpdnIubmV0L2doL2RqeWxiL2xhbnJvLW1pcnJvckB2MC45LjE4L2xhbnJvLWRlc2t0b3AtMC45LjE4LWxpbnV4LWFybTY0LnRhci5neiIsInBhcnRfc2l6ZSI6NDE5NDMwNH1dLCJzaXplIjozODIxMTYzNywiZm9ybWF0IjoidGFyLmd6In1dfV0sImZvcm1hdCI6MSwic2VyaWFsIjoxMX0=",
  "signatures": [
    {
      "key_id": "c73b3befa63b2076",
      "sig": "nTz8CNtiJdiCb44g4NbA9SdxxoBZdJ7xhsz0gW7cJlhTPcxQ6OEkIC6wwxcMfB9vko11w52wtnYUCEfOJeleCA=="
    }
  ]
}' >"$d/manifest.json" ;;
*) : ;;
esac
    [ -n "$pin" ] || fail "Unsupported $program $version on $system $(uname -m). See $releases"
    if [ -z "$file" ]; then
        progress=-s
        if [ -z "$json" ]; then
            printf 'Downloading %s %s (%s MB)\n' "$program" "$version" "$(((size+999999)/1000000))"
            if [ -t 2 ]; then progress=-#; fi
        fi
        download || fail 'No source supplied a complete archive with the expected SHA-256. Check your connection and free space in the temporary directory, then retry or use --mirror URL with a trusted mirror.'
    else
        cp "$file" "$d/archive"
        verified || fail 'archive checksum mismatch'
    fi
    case "$system/$program" in
        Darwin/lanro-desktop)
            mv "$d/archive" "$d/desktop.pkg" || exit 1
            run_installer /usr/sbin/installer -pkg "$d/desktop.pkg" -target / ||
                fail 'For a current-user installation use lanro-desktop --user / 普通安装（仅当前用户）使用 lanro-desktop --user'
            return ;;
        Darwin/lanro-desktop-user)
            if [ -d /Applications/Lanro.app ]; then
                echo 'Open the existing system installation / 已有系统安装，直接打开 Lanro'
                return
            fi
            app=$HOME/Applications/Lanro.app
            if [ ! -d "$app" ]; then
                mkdir -p "$HOME/Applications" && /usr/bin/ditto -x -k "$d/archive" "$d/unpacked" &&
                    mv "$d/unpacked/Lanro.app" "$app" || exit 1
            fi
            /usr/bin/open "$app"
            return ;;
    esac
    if [ "$program" = lanro-desktop ]; then
        tar -xzf "$d/archive" -C "$d"
        resolver=$d/lanroc
    else
        tar -xzf "$d/archive" -C "$d" "$program"
    fi
    if [ "$program" = lanro-desktop ]; then
        result=$("$resolver" package archive "$d" '' "$program" "$version") || fail 'release manifest verification failed'
        [ "${result%% *}" = "$pin" ] || fail 'signed manifest differs from release script'
    fi
    if [ "$system" = Android ]; then
        [ -n "$json" ] || printf "Installing %s %s in %s/bin\n" "$program" "$version" "$PREFIX"
        install -m 755 "$d/$program" "${PREFIX:?}/bin/$program"
    elif [ "$program" = lanro-desktop ]; then
        run_installer "$d/install.sh" "${scope:---system}" || {
            if [ "$scope" != --user ]; then
                echo 'For a current-user installation use lanro-desktop --user / 普通安装（仅当前用户）使用 lanro-desktop --user' >&2
            fi
            exit 1
        }
    else
        [ -n "$json" ] || printf 'Installing %s %s via the service manager\n' "$program" "$version"
        run_installer "$d/$program" install --refresh "$@"
    fi
    # Service installs already print the client's next steps and JSON result.
    if [ "$program/$system" = lanroc/Android ]; then
        case ${LC_ALL:-${LC_MESSAGES:-${LANG-}}} in
            zh*) settings=$settings_zh; change=$change_zh ;;
            *) settings=$settings_en; change=$change_en ;;
        esac
        if [ -n "$json" ]; then
            printf '{"data":{"settings_url":"%s"}}\n' "$settings"
        else
            printf 'Installed. Run %s run --launch LINK\n%s   %s\n' "$program" "$change" "$settings"
        fi
        return
    fi
    [ -z "$json" ] || return 0
    case "$program/$system" in
        lanroc/*) ;;
        */Android) printf 'Installed. Run %s run --launch LINK\n' "$program" ;;
        lanro-desktop/*) printf 'Installed. Open Lanro Desktop.\n' ;;
        *) printf 'Ready. Check %s status.\n' "$program" ;;
    esac
}
main "$@"
