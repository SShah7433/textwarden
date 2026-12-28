#!/bin/bash
# Exercise the release CLI's failure handling without credentials or network access.
set -e

if [[ ${1:-} == scenario ]]; then
    source "$(dirname "$0")/release.sh"
    PROJECT_ROOT="$2"
    RELEASE_DIR="$PROJECT_ROOT/releases"
    APPLE_ID=""
    fail="$3"
    step() {
        echo "$1" >> "$PROJECT_ROOT/steps"
        [[ "$1" != "$fail" ]]
    }

    validate_environment() { :; }
    find_sparkle_tools() { echo "$PROJECT_ROOT"; }
    generate_release_notes() { :; }
    set_version() { :; }
    get_build() { echo 54; }
    set_build() { :; }
    build_archive() { step archive; }
    sign_firefox_extension() { :; }
    export_app() { echo "$PROJECT_ROOT/TextWarden.app"; }
    python3() {
        if [[ "$1" == -c ]]; then command python3 "$@"; fi
    }
    create_github_release() { step publish; }
    git() {
        case "$1" in
            rev-list) echo 0 ;;
            show)
                case "$2" in
                    v0.9.1:appcast.xml) cat "$PROJECT_ROOT/feed" ;;
                    v0.9.1:BrowserExtension/manifest.json) echo '{"version":"0.9.1.55"}' ;;
                    *) exit 1 ;;
                esac ;;
            commit) step commit ;;
            push) exit 1 ;;
        esac
    }
    ditto() { step copy; }
    hdiutil() { step "$1"; }
    codesign() {
        case "$*" in
            *"--sign $DEVELOPER_ID --identifier $BUNDLE_ID.dmg "*) step sign ;;
            *"--verify --strict "*) step check-image ;;
            *"--verify --deep --strict "*) step check-app ;;
            *) exit 1 ;;
        esac
    }
    xcrun() {
        step "$2" || return 1
        if [[ "$2" == submit ]]; then
            if [[ "$fail" == rejected ]]; then echo 'status: Invalid'; else echo 'status: Accepted'; fi
        fi
    }
    spctl() { step "$3"; }
    update_appcast() { step appcast; }

    export fail PROJECT_ROOT
    if [[ "$5" == upload ]]; then
        do_upload "$4"
    else
        do_release "$4" --yes
    fi
    exit 0
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/sign_update" <<'SIGN'
#!/bin/bash
action=sparkle
if [[ "$1" == --verify ]]; then
    [[ "$3" == example ]] || exit 1
    action=verify-sparkle
fi
echo "$action" >> "$PROJECT_ROOT/steps"
[[ "$action" != "$fail" ]] || exit 1
echo 'sparkle:edSignature="example" length="10"'
SIGN
chmod +x "$tmp/sign_update"

# An independent shell keeps errexit active even when the caller expects failure.
run_case() {
    local failure="$1" version="${2:-0.9.1}" result=0 steps
    : > "$tmp/steps"
    bash "$0" scenario "$tmp" "$failure" "$version" "$4" > "$tmp/log" 2>&1 || result=$?
    steps=$(paste -sd ' ' "$tmp/steps")
    if [[ -n "$3" ]]; then
        [[ $result == 0 && "$steps" == "$3" ]] && return 0
    elif [[ $result != 0 && "$steps" != *appcast* && "$steps" != *commit* && "$steps" != *publish* ]]; then
        case "$failure" in
            rejected) [[ "$steps" == *submit ]] && return 0 ;;
            check-app|execute) [[ "$steps" == *"$failure detach" ]] && return 0 ;;
            *) [[ "$steps" == *"$failure" ]] && return 0 ;;
        esac
    fi
    cat "$tmp/log" >&2
    echo "Unexpected release result for $failure ($version): $result, $steps" >&2
    exit 1
}

prefix='archive copy create sign check-image history'
suffix='sparkle verify-sparkle appcast commit'
run_case none 0.9.1 "$prefix submit staple validate open attach check-app execute detach $suffix"
run_case history 0.9.1-beta.1 "$prefix $suffix"
for failure in archive copy create sign check-image history submit rejected staple validate open attach check-app execute detach sparkle verify-sparkle; do
    run_case "$failure"
done
cat > "$tmp/feed" <<'XML'
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
<sparkle:shortVersionString>0.9.1</sparkle:shortVersionString>
<enclosure length="10" sparkle:edSignature="example"/>
</item></channel></rss>
XML
printf 0123456789 > "$tmp/releases/TextWarden-0.9.1-Universal.dmg"
run_case none 0.9.1 'verify-sparkle check-image validate open attach check-app execute detach publish' upload
run_case verify-sparkle 0.9.1 '' upload
run_case execute 0.9.1 '' upload

# Exercise both real Python stages with literal metadata from a disposable Git history.
(
    source "$(dirname "$0")/release.sh"
    PROJECT_ROOT="$tmp/"'notes "fixture"'
    mkdir "$PROJECT_ROOT"
    cd "$PROJECT_ROOT"
    git init -q
    subject=$(cat <<'TEXT'
fix: preserve ''' and "quotes", \n and \u0027 café
TEXT
)
    author=$(cat <<'TEXT'
O'''Reilly \n \x27
TEXT
)
    GIT_AUTHOR_NAME="$author" GIT_AUTHOR_EMAIL=test@example.invalid \
        GIT_COMMITTER_NAME=Tester GIT_COMMITTER_EMAIL=test@example.invalid \
        git -c commit.gpgSign=false commit -q --allow-empty -m "$subject"
    gh() { return 1; } # Exercise the local author fallback without network access.
    stat() {
        [[ "$1" == -f%z ]] || return 1
        wc -c < "$2" | tr -d '[:space:]'
    }

    printf '%s\n' '<rss><channel><title>TextWarden</title></channel></rss>' > appcast.xml
    printf 0123456789 > release.dmg
    notes=$(generate_release_notes "")
    update_appcast 0.9.2-beta.1 56 release.dmg example "$notes" true beta

    python3 - "$subject" "$author" "$(git rev-parse --short HEAD)" <<'PY'
import sys
import xml.etree.ElementTree as ET

subject, author, commit = sys.argv[1:]
item = ET.parse('appcast.xml').find('./channel/item')
link = f'<a href="https://github.com/PhilipSchmid/textwarden/commit/{commit}"><code>{commit}</code></a>'
assert item.findtext('description') == (
    f"<h3>What&#x27;s Changed</h3>\n<ul>\n<li>{subject} ({link}) by {author}</li>\n</ul>"
)
sparkle = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'
assert item.findtext(sparkle + 'shortVersionString') == '0.9.2-beta.1'
assert item.findtext(sparkle + 'channel') == 'experimental'
assert item.find('enclosure').get('length') == '10'
assert item.find('enclosure').get(sparkle + 'edSignature') == 'example'
PY
)
echo "Release packaging checks passed"
