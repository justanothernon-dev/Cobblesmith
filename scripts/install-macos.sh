#!/bin/bash
set -euo pipefail

usage() {
    cat <<'HELP'
Usage: scripts/install-macos.sh [--no-link-skills] [--no-ml] [--with-tts] [--install-listener]
                                [--sign-identity <identity>]

Build and install cobble, its signed macOS Permission Host, and the cobble-ml local ML runtime.
  --no-link-skills            Leave agent skill directories alone.
  --no-ml                     Skip cobble-ml; cobble transcribe --engine fluid then reports capability_not_built.
  --with-tts                  Build cobble-ml with the MLAudioTTS trait (links copyleft text-to-speech resources).
  --install-listener          Run cobble ml listener install after installing.
  --sign-identity <identity>  Override COBBLE_SIGN_IDENTITY (use - for ad-hoc).
  --help                      Show this help.

The default identity is Cobblesmith Local Code Signing.
cobble-ml installs beside cobble, outside Cobblesmith.app, so the Permission Host links no ML code.
COBBLE_PREBUILT_BIN_DIR uses existing build artifacts, with cobble-ml when that directory holds one.
COBBLE_KEYCHAIN_PATH selects a signing keychain.
COBBLE_SKIP_LAUNCHSERVICES_SMOKE=1 skips the Permission Host smoke check.
HELP
}

fail() {
    printf 'Installer error: %s\n' "$*" >&2
    exit 1
}

default_identity='Cobblesmith Local Code Signing'
sign_identity=${COBBLE_SIGN_IDENTITY:-$default_identity}
link_skills=1
install_ml=1
with_tts=0
install_listener=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --no-link-skills) link_skills=0; shift ;;
        --no-ml) install_ml=0; shift ;;
        --with-tts) with_tts=1; shift ;;
        --install-listener) install_listener=1; shift ;;
        --sign-identity)
            [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || fail '--sign-identity requires an identity. See --help.'
            sign_identity=$2
            shift 2
            ;;
        --help) usage; exit 0 ;;
        *) fail "Unknown option: $1. See --help." ;;
    esac
done
if [[ $install_ml == 0 && ($with_tts == 1 || $install_listener == 1) ]]; then
    fail '--with-tts and --install-listener need cobble-ml. Remove --no-ml and retry.'
fi

at_least() {
    local major minor rest
    IFS=. read -r major minor rest <<< "$1"
    [[ $major =~ ^[0-9]+$ && ${minor:-0} =~ ^[0-9]+$ ]] || return 1
    (( 10#$major > $2 || (10#$major == $2 && 10#${minor:-0} >= $3) ))
}

[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] ||
    fail 'Run this installer on Apple silicon macOS in a native arm64 shell.'
if ! macos_version=$(sw_vers -productVersion) || ! at_least "$macos_version" 27 0; then
    fail 'macOS 27 or later is required. Update macOS and retry.'
fi
if ! sdk_version=$(xcrun --sdk macosx --show-sdk-version 2>/dev/null) || ! at_least "$sdk_version" 27 0; then
    fail 'The macOS 27 SDK is required. Install or update Command Line Tools with xcode-select --install or select Xcode 27 with DEVELOPER_DIR.'
fi
if ! swift_version=$(swift --version 2>/dev/null) ||
    ! [[ $swift_version =~ Swift\ version\ ([0-9]+\.[0-9]+) ]] ||
    ! at_least "${BASH_REMATCH[1]}" 6 4; then
    fail 'Swift 6.4 or later is required. Update Command Line Tools or select a newer Xcode with DEVELOPER_DIR.'
fi
if [[ -z ${COBBLE_PREBUILT_BIN_DIR:-} ]] && ! { swift build --version; } >/dev/null 2>&1; then
    fail 'swift build --version failed. If Command Line Tools has a swift-package dyld linkage error, update or reinstall Command Line Tools, or retry with DEVELOPER_DIR pointing to a working Xcode Contents/Developer directory.'
fi

source_root=$(cd "$(dirname "$0")/.." && pwd -P)
app="$HOME/Applications/Cobblesmith.app"
cli_parent="$HOME/.local/opt/cobble"
cli_dir="$cli_parent/current"
launcher="$HOME/.local/bin/cobble"
ml_launcher="$HOME/.local/bin/cobble-ml"
listener_label=dev.cobblesmith.model-listener
phone_bundle=PhoneNumberKit_PhoneNumberKit.bundle
launcher_bundle="$HOME/.local/bin/$phone_bundle"
bundle_id=dev.cobblesmith.Cobblesmith

refuse_downgrade() {
    local signature
    if [[ $sign_identity == - ]] &&
        signature=$(/usr/bin/codesign -dv "$app" 2>&1) &&
        [[ $signature != *Signature=adhoc* && $signature != *'flags=0x2(adhoc)'* ]]; then
        fail 'Refusing ad-hoc signing because the installed Cobblesmith.app is certificate-signed. Reuse its signing identity to preserve macOS privacy permissions.'
    fi
}
refuse_downgrade

work_dir=$(mktemp -d "$HOME/.cobble-install.XXXXXXXX")
lock_dir=
publishing=0
ml_launcher_changed=0
cleanup() {
    local keep_work_dir=0
    if [[ $publishing == 1 ]]; then
        if [[ $ml_launcher_changed == 1 ]]; then
            restore "$staged_ml_launcher" "$ml_launcher" "$work_dir/previous-ml-launcher" || keep_work_dir=1
        fi
        restore "$staged_launcher_bundle" "$launcher_bundle" "$work_dir/previous-launcher-bundle" || keep_work_dir=1
        restore "$staged_launcher" "$launcher" "$work_dir/previous-launcher" || keep_work_dir=1
        restore "$staged_cli" "$cli_dir" "$work_dir/previous-cli" || keep_work_dir=1
        restore "$staged_app" "$app" "$work_dir/previous-app" || keep_work_dir=1
    fi
    if [[ $keep_work_dir == 0 ]]; then
        rm -rf "$work_dir"
    else
        printf 'Could not restore the previous installation. Backups are in %s.\n' "$work_dir" >&2
    fi
    if [[ -n $lock_dir ]]; then
        rmdir "$lock_dir"
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

mkdir -p "$cli_parent"
mkdir "$cli_parent/.install-lock" 2>/dev/null ||
    fail "Could not lock $cli_parent. Wait for the other installer to finish, or remove .install-lock if no installer is running."
lock_dir="$cli_parent/.install-lock"
refuse_downgrade
if [[ -e $launcher_bundle || -L $launcher_bundle ]] &&
    ! [[ -L $launcher_bundle && $(readlink "$launcher_bundle") == "$cli_dir/$phone_bundle" ]]; then
    fail "Move $launcher_bundle out of the way before installing Cobblesmith's PhoneNumberKit resource link."
fi

show_trust_steps() {
    cat >&2 <<'STEPS'
1. Open Keychain Access and select the keychain containing Cobblesmith Local Code Signing.
2. Open the certificate, expand Trust, and set Code Signing to Always Trust.
3. Close the certificate window, confirm the change, and re-run scripts/install-macos.sh.
STEPS
    exit 1
}

create_local_identity() (
    umask 077
    local keychain=$1 password
    password=$(/usr/bin/openssl rand -hex 32) || return 1
    cat > "$work_dir/certificate.conf" <<'CERT'
[req]
prompt = no
distinguished_name = name
x509_extensions = extensions
[name]
CN = Cobblesmith Local Code Signing
[extensions]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CERT
    /usr/bin/openssl req -new -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
        -config "$work_dir/certificate.conf" -keyout "$work_dir/key.pem" -out "$work_dir/cert.pem" &&
        /usr/bin/openssl pkcs12 -export -inkey "$work_dir/key.pem" -in "$work_dir/cert.pem" \
            -name "$default_identity" -out "$work_dir/identity.p12" -passout "pass:$password" &&
        /usr/bin/security import "$work_dir/identity.p12" -k "$keychain" -f pkcs12 -P "$password" -T /usr/bin/codesign
)

find_signing_identity() {
    local identities keychain
    if [[ -n ${COBBLE_KEYCHAIN_PATH:-} ]]; then
        identities=$(/usr/bin/security find-identity -v -p codesigning "$COBBLE_KEYCHAIN_PATH")
    else
        identities=$(/usr/bin/security find-identity -v -p codesigning)
    fi
    [[ $identities == *\""$sign_identity"\"* ]] && return 0
    [[ $sign_identity == "$default_identity" ]] ||
        fail "No trusted code signing identity named '$sign_identity'. Check that its certificate and private key are installed and trusted."

    keychain=${COBBLE_KEYCHAIN_PATH:-$HOME/Library/Keychains/login.keychain-db}
    [[ -f $keychain ]] || fail "Keychain not found at $keychain. Unlock your login keychain or set COBBLE_KEYCHAIN_PATH to an existing keychain."
    if ! /usr/bin/security find-certificate -c "$default_identity" "$keychain" >/dev/null 2>&1; then
        create_local_identity "$keychain" ||
            fail "Could not create the signing identity in $keychain. Unlock that keychain and retry."
        printf 'Created %s in %s.\n' "$default_identity" "$keychain"
    fi
    show_trust_steps
}

case "$sign_identity" in
    - | 'Developer ID Application'*) ;;
    *) find_signing_identity ;;
esac

build_bin_dir() {
    local commit build_source metadata
    commit=$(git -C "$source_root" rev-parse --short=12 HEAD 2>/dev/null || echo dev)
    build_source="$work_dir/src"
    mkdir "$build_source"
    cp -R "$source_root/Package.swift" "$source_root/Package.resolved" "$source_root/.swiftlint.yml" \
        "$source_root/Sources" "$source_root/Tests" "$build_source/"
    metadata="$build_source/Sources/SmithCore/SmithCore.swift"
    sed -i '' "s/static let embeddedCommit: String? = nil/static let embeddedCommit: String? = \"$commit\"/" "$metadata"
    if ! grep -Fq "static let embeddedCommit: String? = \"$commit\"" "$metadata"; then
        fail 'Could not embed the git revision in the release build.'
    fi
    printf 'Building cobble %s in release mode.\n' "$commit"
    (
        cd "$build_source"
        # cobble always builds with default traits, so the Permission Host never sees MLAudioTTS.
        swift build -c release --product cobble
        if [[ $install_ml == 1 ]]; then
            ml_traits=()
            if [[ $with_tts == 1 ]]; then
                ml_traits=(--traits MLAudioTTS)
            fi
            printf 'Building cobble-ml %s in release mode.\n' "$commit"
            swift build -c release --product cobble-ml ${ml_traits[@]+"${ml_traits[@]}"}
        fi
        swift build -c release --show-bin-path > "$work_dir/bin-path"
    )
}

bin_dir=${COBBLE_PREBUILT_BIN_DIR:-}
if [[ -z $bin_dir ]]; then
    build_bin_dir
    bin_dir=$(cat "$work_dir/bin-path")
fi
[[ -x "$bin_dir/cobble" && -d "$bin_dir/$phone_bundle" ]] ||
    fail "Expected cobble and $phone_bundle in $bin_dir."
if [[ $install_ml == 1 && ! -x "$bin_dir/cobble-ml" ]]; then
    if [[ -z ${COBBLE_PREBUILT_BIN_DIR:-} || $with_tts == 1 || $install_listener == 1 ]]; then
        fail "Expected cobble-ml in $bin_dir. Build it with: swift build -c release --product cobble-ml"
    fi
    printf 'No cobble-ml in %s. Installing cobble without the local ML runtime.\n' "$bin_dir"
    install_ml=0
fi
if [[ $with_tts == 1 && $("$bin_dir/cobble-ml" status) != *'"MLAudioTTS"'* ]]; then
    fail "cobble-ml in $bin_dir was built without text-to-speech. Rebuild it with --traits MLAudioTTS."
fi

staged_app="$work_dir/Cobblesmith.app"
staged_cli="$work_dir/current"
staged_launcher="$work_dir/cobble"
staged_ml_launcher="$work_dir/cobble-ml"
staged_launcher_bundle="$work_dir/$phone_bundle"
resources="$staged_app/Contents/Resources"
mkdir -p "$staged_app/Contents/MacOS" "$resources/skills" "$staged_cli"
cp "$source_root/Packaging/Info.plist" "$staged_app/Contents/Info.plist"
cp "$bin_dir/cobble" "$staged_app/Contents/MacOS/cobble"
cp "$bin_dir/cobble" "$staged_cli/cobble"
cp -R "$bin_dir/$phone_bundle" "$resources/"
cp -R "$bin_dir/$phone_bundle" "$staged_cli/"
if [[ $install_ml == 1 ]]; then
    # cobble-ml lives beside the CLI copy, never in Cobblesmith.app/Contents/MacOS, so rebuilding it cannot
    # change the Permission Host's signature or its macOS privacy approvals.
    cp "$bin_dir/cobble-ml" "$staged_cli/cobble-ml"
    if [[ $with_tts == 1 ]]; then
        for ml_bundle in "$bin_dir"/FluidAudio_*.bundle; do
            [[ -d $ml_bundle ]] || continue
            cp -R "$ml_bundle" "$staged_cli/"
        done
    fi
fi
if [[ -f "$source_root/THIRD_PARTY_NOTICES.md" ]]; then
    cp "$source_root/THIRD_PARTY_NOTICES.md" "$resources/THIRD_PARTY_NOTICES.md"
    cp "$source_root/THIRD_PARTY_NOTICES.md" "$staged_cli/THIRD_PARTY_NOTICES.md"
fi
for skill in "$source_root"/skills/*; do
    [[ -d $skill ]] || continue
    cp -R "$skill" "$resources/skills/"
done

keychain_args=()
if [[ $sign_identity != - && -n ${COBBLE_KEYCHAIN_PATH:-} ]]; then
    keychain_args=(--keychain "$COBBLE_KEYCHAIN_PATH")
fi
case "$sign_identity" in
    -)
        codesign --force --deep --sign - --identifier "$bundle_id" "$staged_app"
        app_signing_args=(--force --sign - --identifier "$bundle_id")
        ml_signing_args=(--force --sign - --identifier "$bundle_id")
        ;;
    'Developer ID Application'*)
        app_signing_args=(--force --options runtime --timestamp --identifier "$bundle_id" --entitlements
            "$source_root/Packaging/Cobblesmith.entitlements" --sign "$sign_identity")
        ml_signing_args=(--force --options runtime --timestamp --identifier "$bundle_id" --sign "$sign_identity")
        codesign "${app_signing_args[@]}" ${keychain_args[@]+"${keychain_args[@]}"} "$staged_app"
        ;;
    *)
        app_signing_args=(--force --options runtime --identifier "$bundle_id" --entitlements
            "$source_root/Packaging/Cobblesmith.entitlements" --sign "$sign_identity")
        ml_signing_args=(--force --options runtime --identifier "$bundle_id" --sign "$sign_identity")
        codesign "${app_signing_args[@]}" ${keychain_args[@]+"${keychain_args[@]}"} "$staged_app"
        ;;
esac
codesign "${app_signing_args[@]}" ${keychain_args[@]+"${keychain_args[@]}"} "$staged_cli/cobble"
if [[ $install_ml == 1 ]]; then
    codesign "${ml_signing_args[@]}" ${keychain_args[@]+"${keychain_args[@]}"} "$staged_cli/cobble-ml"
fi

publish() {
    local staged=$1 destination=$2 saved=$3
    if [[ -e $destination || -L $destination ]]; then
        mv -fh "$destination" "$saved"
    fi
    mv -fh "$staged" "$destination"
}

restore() {
    local staged=$1 destination=$2 saved=$3
    if [[ ! -e $staged && ! -L $staged ]]; then
        rm -rf "$destination" || return 1
    fi
    if [[ -e $saved || -L $saved ]]; then
        mv -fh "$saved" "$destination" || return 1
    fi
}

stop_existing_hosts() {
    local status=0
    "$launcher" stop-host >/dev/null 2>&1 || status=$?
    if [[ $status -ne 0 && $status -ne 2 ]]; then
        fail "Could not stop running Permission Host before upgrade (exit $status); retry after active work finishes or run cobble stop-host --force."
    fi
    # When upgrading from an older binary that still supports the prior Messages subcommand, stop it cleanly too.
    status=0
    "$launcher" messages stop-host >/dev/null 2>&1 || status=$?
    if [[ $status -ne 0 && $status -ne 2 ]]; then
        fail "Could not stop existing legacy Messages host before upgrade (exit $status)."
    fi
}

# Migrate the previous job once, including loaded jobs which have no running process.
refresh_model_listener() {
    local plist="$HOME/Library/LaunchAgents/$listener_label.plist" target loaded=0
    target="gui/$(id -u)/$listener_label"
    local account_home
    account_home="$(dscl . -read "/Users/$(id -un)" NFSHomeDirectory 2>/dev/null | awk '{print $2}' || true)"
    if [[ -f $plist || -n ${COBBLE_PROBE_LOADED_LISTENER:-} || ( -n $account_home && $HOME == "$account_home" ) ]]; then
        if launchctl print "$target" >/dev/null 2>&1; then loaded=1; fi
    fi
    if [[ $install_ml == 0 || $sign_identity == - ]]; then
        if [[ $loaded == 1 ]]; then
            launchctl bootout "$target" ||
                fail "Could not unload $cli_dir/cobble-ml (installed plist $plist). Run: launchctl bootout $target"
        fi
        if [[ -f $plist ]]; then
            rm -- "$plist"
            if [[ $install_ml == 1 ]]; then
                printf 'Removed %s. Ad-hoc installs run models one-shot.\n' "$plist"
            fi
        fi
        if [[ $install_listener == 1 ]]; then "$launcher" ml listener install; fi
    elif [[ $install_listener == 1 || $loaded == 1 ]]; then
        "$launcher" ml listener install
    elif [[ -f $plist ]]; then
        "$launcher" ml listener install --plist-only
    fi
}

mkdir -p "$HOME/Applications" "$HOME/.local/bin"
if [[ -x $launcher ]]; then
    stop_existing_hosts
fi
ln -s "$cli_dir/cobble" "$staged_launcher"
# On macOS, Bundle.main can use the launcher directory when the CLI is invoked through a symlink.
ln -s "$cli_dir/$phone_bundle" "$staged_launcher_bundle"
publishing=1
publish "$staged_app" "$app" "$work_dir/previous-app"
publish "$staged_cli" "$cli_dir" "$work_dir/previous-cli"
publish "$staged_launcher" "$launcher" "$work_dir/previous-launcher"
publish "$staged_launcher_bundle" "$launcher_bundle" "$work_dir/previous-launcher-bundle"
if [[ $install_ml == 1 ]]; then
    ln -s "$cli_dir/cobble-ml" "$staged_ml_launcher"
    ml_launcher_changed=1
    publish "$staged_ml_launcher" "$ml_launcher" "$work_dir/previous-ml-launcher"
elif [[ -L $ml_launcher && $(readlink "$ml_launcher") == "$cli_dir/cobble-ml" ]]; then
    # This install carries no cobble-ml, so the previous install's launcher would dangle.
    ml_launcher_changed=1
    mv -fh "$ml_launcher" "$work_dir/previous-ml-launcher"
fi
for stale_ml_bundle in "$HOME/.local/bin"/FluidAudio_*.bundle; do
    [[ -L $stale_ml_bundle ]] || continue
    rm -f "$stale_ml_bundle"
done
if [[ $install_ml == 1 && $with_tts == 1 ]]; then
    for installed_ml_bundle in "$cli_dir"/FluidAudio_*.bundle; do
        [[ -d $installed_ml_bundle ]] || continue
        ln -sf "$installed_ml_bundle" "$HOME/.local/bin/$(basename "$installed_ml_bundle")"
    done
fi

"$launcher" --version
"$launcher" doctor --direct
if [[ ${COBBLE_SKIP_LAUNCHSERVICES_SMOKE:-} != 1 ]]; then
    "$launcher" doctor
    (
        smoke_home=$(mktemp -d /tmp/cph-smoke-XXXXXX)
        # Called by the subshell EXIT trap.
        # shellcheck disable=SC2329
        cleanup_smoke() {
            HOME="$smoke_home" "$launcher" stop-host --force >/dev/null 2>&1 || true
            rm -rf "$smoke_home"
        }
        trap cleanup_smoke EXIT
        trap 'exit 1' HUP INT TERM
        HOME="$smoke_home" COBBLE_APP_BUNDLE="$app" "$launcher" doctor >/dev/null ||
            fail 'Installed Permission Host failed doctor smoke check.'
        socket="$smoke_home/.local/state/cobble/permission-host.sock"
        [[ -S $socket ]] || fail 'Installed Permission Host failed to create permission-host.sock.'
        HOME="$smoke_home" "$launcher" stop-host > "$smoke_home/stop.json" ||
            fail 'Installed Permission Host failed stop-host.'
        [[ $(/usr/bin/plutil -extract wasRunning raw "$smoke_home/stop.json") == true ]] ||
            fail 'Installed Permission Host did not acknowledge stop-host.'
    )
fi
publishing=0
if [[ ${COBBLE_SKIP_LAUNCHSERVICES_SMOKE:-} != 1 ]]; then
    "$launcher" stop-host >/dev/null 2>&1 || true
fi
refresh_model_listener

owns_skill_link() {
    local link=$1 target=$2 source=$3 canonical_target=$4 existing=${5:-} resolved parent
    [[ -L $link ]] || return 1
    if [[ -z $existing ]]; then
        existing=$(readlink -n "$link" && printf '.') || return 1
        existing=${existing%.}
    fi
    resolved=$existing
    [[ $resolved == /* ]] || resolved="$(dirname "$link")/$resolved"
    if parent=$(cd -P "$(dirname "$resolved")" 2>/dev/null && pwd -P); then
        resolved="$parent/$(basename "$resolved")"
    fi
    [[ $existing == "$target" || $resolved == "$target" ||
       $existing == "$source" || $resolved == "$source" ||
       $existing == "$canonical_target" || $resolved == "$canonical_target" ]]
}

link_skill() {
    local link=$1 target=$2 source=$3 canonical_target=$4 existing
    if [[ -L $link ]]; then
        existing=$(readlink -n "$link" && printf '.') || return 1
        existing=${existing%.}
        [[ $existing == "$target" ]] && return 0
        if ! owns_skill_link "$link" "$target" "$source" "$canonical_target" "$existing"; then
            printf 'Skipped %s (points to %s).\n' "$link" "$existing"
            return 0
        fi
        ln -shf "$target" "$link"
    elif [[ -e $link ]]; then
        printf 'Skipped %s (already exists).\n' "$link"
    else
        ln -s "$target" "$link"
    fi
}

if [[ $link_skills == 1 ]]; then
    skill_root="$app/Contents/Resources/skills"
    canonical_skill_root=$(cd "$skill_root" && pwd -P)
    for agent_skills in "$HOME/.agents/skills" "$HOME/.claude/skills"; do
        mkdir -p "$agent_skills"
        for retired in mail texting; do
            link="$agent_skills/$retired"
            if owns_skill_link "$link" "$skill_root/$retired" "$source_root/skills/$retired" "$canonical_skill_root/$retired"; then
                rm -f "$link"
            fi
        done
        for skill in "$skill_root"/*; do
            [[ -d $skill ]] || continue
            name=${skill##*/}
            link_skill "$agent_skills/$name" "$skill" "$source_root/skills/$name" "$canonical_skill_root/$name"
        done
    done
fi

printf 'Installed %s and %s.\n' "$app" "$launcher"
if [[ $install_ml == 1 ]]; then
    printf 'Installed %s.\n' "$ml_launcher"
fi
case ":${PATH:-}:" in
    *":$HOME/.local/bin:"*) ;;
    *)
        # shellcheck disable=SC2016
        printf 'Add this line to ~/.zshrc, then open a new shell: export PATH="$HOME/.local/bin:$PATH"\n'
        ;;
esac
