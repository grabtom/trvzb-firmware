# Stock firmware this repository's analysis is based on, pinned to the
# zigbee-OTA commit that added it so the bytes can never drift.
stock_ota_url := "https://raw.githubusercontent.com/Koenkk/zigbee-OTA/b8d50733ddbd0dcf3c9c0cb483e9362a5e2313cc/images/Sonoff/trvzb_v1.4.4.ota"
stock_ota_sha512 := "c7640e2a238ab9807b77d36abc4b9e58d64c99a8fe8ac8d6246f48760bc85a2aec5c446630c94dd2e85fe3fe088011eccc992e543183b74ede7e061ae6f324b3"

default:
    @just --list

# Download the stock 1.4.4 OTA into work/ unless a verified copy is already there
fetch:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p work
    verify() { python3 -I -c 'import hashlib, sys; sys.exit(hashlib.sha512(open(sys.argv[1], "rb").read()).hexdigest() != sys.argv[2])' "$1" "{{stock_ota_sha512}}"; }
    if [ -f work/trvzb_v1.4.4.ota ] && verify work/trvzb_v1.4.4.ota; then
        echo "work/trvzb_v1.4.4.ota: present, SHA-512 verified"
        exit 0
    fi
    curl -sSfL -o work/trvzb_v1.4.4.ota.partial "{{stock_ota_url}}"
    if ! verify work/trvzb_v1.4.4.ota.partial; then
        echo "downloaded file does not match the pinned SHA-512; keeping it at work/trvzb_v1.4.4.ota.partial for inspection" >&2
        exit 1
    fi
    mv work/trvzb_v1.4.4.ota.partial work/trvzb_v1.4.4.ota
    echo "work/trvzb_v1.4.4.ota: downloaded, SHA-512 verified"

# Split the application-MCU slots out of the stock OTA
extract: fetch
    python3 -I tools/extract_mcu_image.py work/trvzb_v1.4.4.ota work

# Function count, vector table and peripheral registers of slot A
summary:
    python3 -I tools/firmware_map.py summary

# Disassemble the function at an image offset, e.g. `just dis 0x648c`
dis address:
    python3 -I tools/firmware_map.py dis {{address}}

# Call sites of one or more image offsets, e.g. `just calls 0x6c18`
calls +addresses:
    python3 -I tools/calls.py {{addresses}}

# Run the test suite (the golden-hash test needs `just fetch` first)
test:
    python3 -I -m pytest -q -p no:cacheprovider tests

# Build a release from releases/<id>.toml and check it reproduces the recorded hash
build release: fetch
    python3 -I tools/build_release.py releases/{{release}}.toml

# Verify a built release against stock: changed bytes, slot relocation, calls, versions
verify release:
    #!/usr/bin/env bash
    set -euo pipefail
    patch_arguments=()
    if [ -f work/releases/{{release}}.patch.json ]; then
        patch_arguments=(--patch-set work/releases/{{release}}.patch.json)
    fi
    python3 -I tools/verify_ota.py work/releases/{{release}}.ota --manifest releases/{{release}}.toml "${patch_arguments[@]}"

# Zigbee2MQTT local OTA index entry for a built, verified release
index release:
    python3 -I tools/ota_index_entry.py releases/{{release}}.toml

# The notes are for whoever has the valve: a summary of one or two sentences, the steps by hand in an alert block
# (`> [!IMPORTANT]`), the rest in `<details>`. A person or a coding agent always writes them, into a file that git
# ignores, such as `.scratch/notes.md`. They become the message of a public tag: name nothing private in them.
# Tag a release whose hash is recorded and make the forge's release, e.g. `just release 1.4.8-knob .scratch/notes.md`
release id notes: _tea
    #!/usr/bin/env bash
    set -euo pipefail
    id={{quote(id)}}
    notes={{quote(notes)}}
    fail() { echo "error: $1" >&2; exit 1; }
    tag="release/${id}"
    [ "$(git branch --show-current)" = "master" ] || fail "releases are tagged on master"
    [ -z "$(git status --porcelain)" ] || { git status --short >&2; fail "working tree is dirty; commit or stash before releasing"; }
    grep -qsE '^sha512 = "[0-9a-f]{128}"$' "releases/${id}.toml" || fail "releases/${id}.toml records no hash"
    ! git rev-parse --verify --quiet "refs/tags/${tag}" >/dev/null || fail "tag ${tag} already exists"
    grep -qs '[^[:space:]]' "${notes}" || fail "no release notes in '${notes}': write into that file what the image changes"
    git tag --cleanup=verbatim --file "${notes}" "${tag}"
    if ! git push --atomic origin master "${tag}"; then
        git tag --delete "${tag}"
        fail "the push failed, so nothing is published: pull, then run the same command again"
    fi
    just publish "${id}" || fail "${tag} is pushed, but it has no release yet: run 'just publish ${id}' again"

# Make the forge's release of a pushed tag from the tag's notes, without the image: it contains the vendor's code
publish id: _tea
    #!/usr/bin/env bash
    set -euo pipefail
    id={{quote(id)}}
    tag="release/${id}"
    if [ "$(git cat-file -t "refs/tags/${tag}")" != "tag" ]; then
        echo "error: ${tag} has no message of its own, so there are no notes" >&2
        exit 1
    fi
    release_text() {
        printf '%s\n\n' "$(git for-each-ref --format='%(contents)' "refs/tags/${tag}")"
        echo "The image is not attached, because it contains the vendor's code. \`just build ${id}\` rebuilds it from the stock image and checks its hash."
        # Indented, the subjects are code: nothing in them is read as markdown or as a mention.
        if previous_tag="$(git describe --tags --abbrev=0 --match 'release/*' "${tag}^" 2>/dev/null)"; then
            printf '\n<details>\n<summary>Commits since %s</summary>\n\n' "${previous_tag}"
            git log --no-merges --format='    %h %s' "${previous_tag}..${tag}"
            printf '\n</details>\n'
        fi
    }
    tea releases create --tag "${tag}" --title "${tag}" --note-file <(release_text)

# The recipes above need tea, logged in to the forge that the git remote names
_tea:
    @command -v tea >/dev/null || { echo "error: tea is not installed; it makes the forge's release" >&2; exit 1; }
    @tea releases list --limit 1 >/dev/null || { echo "error: tea cannot read this repository's releases: log in with 'tea login add'" >&2; exit 1; }
