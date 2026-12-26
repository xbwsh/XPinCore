#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/../build-output.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
mkdir dist
touch dist/history.zip
xpin_prepare_dist
xpin_prepare_dist
[[ -L dist && -f dist.noindex/history.zip && -f dist/history.zip ]]
mkdir dist/Example.app
cat > mock <<'MOCK'
#!/bin/bash
case "$1" in
    -dump)
        echo "path: /Applications/Example.app (0x1)"
        if [[ ! -f first ]]; then touch first
        elif [[ ! -f removed ]]; then echo "path: $(pwd -P)/dist.noindex/Example.app (0x2)"
        fi ;;
    -u) [[ "$2" == "$(pwd -P)/dist.noindex/Example.app" ]] && touch removed ;;
esac
MOCK
chmod +x mock
# Drive the polling loop with a virtual clock.
sleep() { SECONDS=$((SECONDS + 5)); }
xpin_check_registration Example.app registry ./mock
test -f removed
if xpin_check_registration Example.app registry /usr/bin/true 2>/dev/null; then exit 1; fi
mkdir conflict
cd conflict
mkdir dist dist.noindex
touch dist/keep dist.noindex/keep
if xpin_prepare_dist 2>/dev/null; then exit 1; fi
[[ -f dist/keep && -f dist.noindex/keep ]]
echo "PASS dist migration, conflict protection, delayed registration and verification"
