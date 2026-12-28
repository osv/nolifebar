#!/usr/bin/env bash
# Repeat the CI build job in a clean Ubuntu container.
#   ubuntu-check.bash [-n runs] [-t make-target] [-f TEST_FILTER] [-r commit]
# Without -r it tests the tracked files of the working tree. Exit 0 = every run passed.
set -u
runs=1 target=check filter='' ref=''
while getopts n:t:f:r: option; do
    case $option in
        n) runs=$OPTARG ;; t) target=$OPTARG ;; f) filter=$OPTARG ;; r) ref=$OPTARG ;;
        *) sed -n '2,4s/^# *//p' "$0" >&2; exit 2 ;;
    esac
done
[[ $runs =~ ^[1-9][0-9]*$ ]] || { echo 'runs must be a number' >&2; exit 2; }
cd "$(git rev-parse --show-toplevel)" || exit 2
docker info >/dev/null 2>&1 || { echo 'docker is not available' >&2; exit 2; }
packages=$(sed -n 's/^ *packages: *//p' .github/workflows/build-and-test.yml)
[[ -n $packages ]] || { echo 'no package list in the workflow' >&2; exit 2; }

work=$(mktemp -d) || exit 2
trap 'rm -rf -- "${work:?}"' EXIT
if [[ -n $ref ]]; then git archive -o "$work/src.tar" "$ref" || exit 2
else git ls-files -z | tar --null --files-from=- --ignore-failed-read -cf "$work/src.tar" || exit 2; fi

cat > "$work/run.sh" <<'INNER'
export DEBIAN_FRONTEND=noninteractive
{ apt-get update -qq && apt-get install -y -qq $PACKAGES; } > /tmp/apt.log 2>&1 || { tail -n 20 /tmp/apt.log; exit 2; }
useradd -m ci; mkdir /w; tar xf /ci/src.tar -C /w; chown -R ci /w
# Not root, and the locale of GitHub runners: without UTF-8 some tests fail.
exec su ci -c 'cd /w; export LANG=C.UTF-8 NO_COLOR=1
{ autoreconf -vif && ./configure && make; } > /tmp/build.log 2>&1 || { tail -n 30 /tmp/build.log; exit 2; }
failed=0
for ((i = 1; i <= RUNS; i++)); do
    TEST_FILTER=$FILTER make "$TARGET" > /tmp/test.log 2>&1 && continue
    failed=$((failed + 1)); echo "--- run $i failed"
    [ "$failed" -gt 2 ] || { grep -A 4 "^FAIL:" /tmp/test.log; grep -E "FAIL +test_" /tmp/test.log || tail -n 20 /tmp/test.log; }
done
echo "$failed of $RUNS runs failed: make $TARGET ${FILTER:+(TEST_FILTER=$FILTER)}"
[ "$failed" -eq 0 ]' -s /bin/bash
INNER
docker run --rm --cpus 4 -v "$work:/ci:ro" \
    -e PACKAGES="$packages" -e RUNS="$runs" -e TARGET="$target" -e FILTER="$filter" \
    ubuntu:24.04 bash /ci/run.sh
