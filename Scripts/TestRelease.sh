#!/bin/zsh
# Runs Scripts/Release.sh against local stand-ins and checks what it publishes, the reruns after a failure
# included. Nothing reaches GitHub: the repository and the tap are local bare repositories, and gh and curl
# are stand-ins that keep releases in a folder.
#
#   Scripts/TestRelease.sh [--scratch-path <path>]
#
# It tests the Release.sh in this working tree, and builds device-use (through queued-build when present)
# in the scratch path, <repository>/.build by default. Exit status: 0 when every check passes, 1 otherwise.
set -euo pipefail

repositoryRoot=${0:A:h:h}
scratchPath=$repositoryRoot/.build
if [[ ${1:-} == --scratch-path ]]; then
  scratchPath=${2:?usage: ${0:t} [--scratch-path <path>]}
fi
version=$(sed -nE 's/^ *version: "([^"]+)",$/\1/p' "$repositoryRoot/Sources/DeviceUseCommand/DeviceUseCommandLine.swift")
assetName=device-use-$version-macos-arm64.tar.gz

harness=$(mktemp -d /tmp/device-use-release-test.XXXXXX)
trap 'rm -rf "$harness"' EXIT
export FAKE_GITHUB=$harness/github
mkdir -p "$FAKE_GITHUB/releases" "$harness/bin"

# --- Stand-ins for gh and curl: a release is $FAKE_GITHUB/releases/<tag>/ with assets/, notes.md and,
# while it is a draft, a draft marker.

cat > "$harness/bin/gh" <<'EOF'
#!/bin/zsh
set -euo pipefail
print -r -- "gh $*" >> "$FAKE_GITHUB/calls.log"
releases=$FAKE_GITHUB/releases
case "$1 $2" in
  "auth status") exit 0 ;;
  "release view")
    [[ -d $releases/$3 ]] || exit 1
    if [[ " $* " == *" --json assets "* ]]; then
      ls "$releases/$3/assets"
    elif [[ " $* " == *" --json isDraft "* ]]; then
      [[ -e $releases/$3/draft ]] && print true || print false
    fi
    exit 0 ;;
  "release create")
    tag=$3 asset=$4 notesFile=""
    arguments=("$@")
    for (( index = 1; index < $#arguments; index++ )); do
      [[ ${arguments[index]} == --notes-file ]] && notesFile=${arguments[index + 1]}
    done
    mkdir -p "$releases/$tag/assets"
    cp "$notesFile" "$releases/$tag/notes.md"
    case ${FAKE_GH_CREATE:-} in
      leaves-draft) cp "$asset" "$releases/$tag/assets/"; touch "$releases/$tag/draft"; exit 1 ;;
      leaves-no-asset) exit 1 ;;
    esac
    cp "$asset" "$releases/$tag/assets/"
    exit 0 ;;
  "release upload") cp "$4" "$releases/$3/assets/"; exit 0 ;;
  "release edit") rm -f "$releases/$3/draft"; exit 0 ;;
  *) print -u2 "The stand-in gh does not know: gh $*"; exit 3 ;;
esac
EOF

cat > "$harness/bin/curl" <<'EOF'
#!/bin/zsh
set -euo pipefail
output="" url=""
while (( $# > 0 )); do
  case $1 in
    --output) output=$2; shift 2 ;;
    -*) shift ;;
    *) url=$1; shift ;;
  esac
done
print -r -- "curl $url" >> "$FAKE_GITHUB/calls.log"
# https://github.com/<owner>/<repository>/releases/download/<tag>/<name>
tag=${${url%/*}##*/} name=${url##*/}
release=$FAKE_GITHUB/releases/$tag
# A draft's files cannot be downloaded by anyone else.
[[ -f $release/assets/$name && ! -e $release/draft ]] || exit 22
cp "$release/assets/$name" "$output"
EOF
chmod +x "$harness/bin/gh" "$harness/bin/curl"

# --- The repository, with this working tree's Release.sh, and its origin; the tap and its origin.

git clone --quiet --no-local "$repositoryRoot" "$harness/source"
git -C "$harness/source" checkout --quiet -B main
cp "$repositoryRoot/Scripts/Release.sh" "$harness/source/Scripts/Release.sh"
git -C "$harness/source" commit --quiet --allow-empty -am "Release.sh under test"
for existingTag in ${(f)"$(git -C "$harness/source" tag)"}; do
  git -C "$harness/source" tag -d "$existingTag" >/dev/null
done
git clone --quiet --bare "$harness/source" "$harness/origin.git"
git -C "$harness/source" remote set-url origin "$harness/origin.git"
git -C "$harness/source" fetch --quiet origin
git -C "$harness/source" branch --quiet --set-upstream-to=origin/main main

git init --quiet --bare -b main "$harness/tap.git"
# Rejects pushes while the marker exists, as a lost connection would.
cat > "$harness/tap.git/hooks/pre-receive" <<EOF
#!/bin/sh
[ ! -e "$harness/reject-tap-push" ]
EOF
chmod +x "$harness/tap.git/hooks/pre-receive"
git clone --quiet "$harness/tap.git" "$harness/tap" 2>/dev/null
git -C "$harness/tap" commit --quiet --allow-empty -m "Describe the tap"
git -C "$harness/tap" push --quiet origin main
tapStart=$(git -C "$harness/tap" rev-parse HEAD)
print "Notes for $version." > "$harness/notes.md"

# --- Helpers.

failures=0
check() {
  local description=$1
  shift
  if "$@" >/dev/null 2>&1; then
    print "  ok    $description"
  else
    print "  FAIL  $description"
    failures=$((failures + 1))
  fi
}

reset() {
  rm -rf "$FAKE_GITHUB/releases" "$harness/reject-tap-push"
  mkdir -p "$FAKE_GITHUB/releases"
  : > "$FAKE_GITHUB/calls.log"
  git -C "$harness/source" tag -d "$version" >/dev/null 2>&1 || true
  git --git-dir="$harness/origin.git" tag -d "$version" >/dev/null 2>&1 || true
  git -C "$harness/tap" checkout --quiet main
  git -C "$harness/tap" reset --quiet --hard "$tapStart"
  git -C "$harness/tap" push --quiet --force origin main
}

lastStatus=0
lastOutput=$harness/last-output.log
# Runs Release.sh from the given checkout (the repository by default).
release() {
  local checkout=$harness/source
  if [[ ${1:-} == --at ]]; then
    checkout=$2
    shift 2
  fi
  lastStatus=0
  PATH=$harness/bin:$PATH FAKE_GH_CREATE=${FAKE_GH_CREATE:-} "$checkout/Scripts/Release.sh" "$version" --notes "$harness/notes.md" \
    --tap "$harness/tap" --scratch-path "$scratchPath" "$@" > "$lastOutput" 2>&1 || lastStatus=$?
}

exitedWith() { (( lastStatus == $1 )); }
outputSays() { grep -qF -- "$1" "$lastOutput"; }
called() { grep -qF -- "$1" "$FAKE_GITHUB/calls.log"; }
publishedFormula() { git --git-dir="$harness/tap.git" show main:Formula/device-use.rb; }
formulaMatchesTheRelease() {
  local publishedChecksum=$(shasum -a 256 "$FAKE_GITHUB/releases/$version/assets/$assetName" | cut -d ' ' -f 1)
  publishedFormula | grep -qF "sha256 \"$publishedChecksum\""
}
originTagIs() { [[ $(git --git-dir="$harness/origin.git" rev-parse --verify --quiet "refs/tags/$version^{commit}") == "$1" ]]; }
tapCommitCount() { git --git-dir="$harness/tap.git" rev-list --count main; }

# --- Scenarios.

print "A dry run publishes nothing"
reset
release --dry-run
check "exits 0" exitedWith 0
check "prints the formula" outputSays "--- Formula/device-use.rb"
check "calls no gh and downloads nothing" test ! -s "$FAKE_GITHUB/calls.log"
check "pushes no tag" eval '! git --git-dir="$harness/origin.git" rev-parse --verify --quiet "refs/tags/$version"'

print "A release publishes the tag, the release with an Install section, and the formula"
reset
release
mainCommit=$(git -C "$harness/source" rev-parse HEAD)
check "exits 0" exitedWith 0
check "pushes the tag at main" originTagIs "$mainCommit"
check "the release holds $assetName" test -f "$FAKE_GITHUB/releases/$version/assets/$assetName"
check "the notes recommend Homebrew" grep -qF "brew install mx-iris/tap/device-use" "$FAKE_GITHUB/releases/$version/notes.md"
check "the notes keep what was written" grep -qF "Notes for $version." "$FAKE_GITHUB/releases/$version/notes.md"
check "the formula is pushed with the release file's checksum" formulaMatchesTheRelease
check "the formula points at the release" eval 'publishedFormula | grep -qF "releases/download/$version/$assetName"'

print "Running it again changes nothing"
commitsBefore=$(tapCommitCount)
: > "$FAKE_GITHUB/calls.log"
release
check "exits 0" exitedWith 0
check "creates no release" eval '! called "release create"'
check "uploads nothing" eval '! called "release upload"'
check "commits no formula" test "$(tapCommitCount)" = "$commitsBefore"

print "A release left as a draft is published on the rerun"
reset
FAKE_GH_CREATE=leaves-draft release
check "the first run exits 1" exitedWith 1
check "the first run pushes no formula" eval '! publishedFormula'
release
check "the rerun exits 0" exitedWith 0
check "the rerun publishes the draft" test ! -e "$FAKE_GITHUB/releases/$version/draft"
check "the formula has the release file's checksum" formulaMatchesTheRelease

print "A release created without its file gets it on the rerun"
reset
FAKE_GH_CREATE=leaves-no-asset release
check "the first run exits 1" exitedWith 1
release
check "the rerun exits 0" exitedWith 0
check "the rerun uploads the file" called "release upload"
check "the formula has the release file's checksum" formulaMatchesTheRelease

print "A formula push that failed is pushed on the rerun"
reset
touch "$harness/reject-tap-push"
release
check "the first run exits 1" exitedWith 1
check "the formula commit waits in the tap checkout" eval '[[ $(git -C "$harness/tap" log --format=%s -1) == "device-use $version" ]]'
rm "$harness/reject-tap-push"
release
check "the rerun exits 0" exitedWith 0
check "the formula is pushed" formulaMatchesTheRelease

print "After main moved on, the release is finished at the tag"
reset
touch "$harness/reject-tap-push"
release
taggedCommit=$(git -C "$harness/source" rev-parse HEAD)
rm "$harness/reject-tap-push"
git -C "$harness/source" commit --quiet --allow-empty -m "Later work"
git -C "$harness/source" push --quiet origin main
release
check "a rerun on main exits 2" exitedWith 2
check "it says to finish at the tag" outputSays "git worktree add"
check "it says an earlier run already published part of the release" outputSays "already published part of this release"
git -C "$harness/source" worktree add --quiet --detach "$harness/at-tag" "$version"
release --at "$harness/at-tag"
check "the run at the tag exits 0" exitedWith 0
check "the tag still marks the first commit" originTagIs "$taggedCommit"
check "the formula is pushed" formulaMatchesTheRelease
git -C "$harness/source" worktree remove --force "$harness/at-tag"
git -C "$harness/source" reset --quiet --hard origin/main~1
git -C "$harness/source" push --quiet --force origin main

print "A version other than the command line's is refused"
reset
lastStatus=0
PATH=$harness/bin:$PATH "$harness/source/Scripts/Release.sh" 9.9.9 --notes "$harness/notes.md" --tap "$harness/tap" \
  --scratch-path "$scratchPath" > "$lastOutput" 2>&1 || lastStatus=$?
check "exits 2" exitedWith 2
check "names the command line's version" outputSays "not the command line's version, $version"

print "A dry run works off main"
reset
git -C "$harness/source" checkout --quiet -b feature/elsewhere
release --dry-run
check "exits 0" exitedWith 0
git -C "$harness/source" checkout --quiet main
git -C "$harness/source" branch --quiet -D feature/elsewhere

print "A tap ahead by something else than this version's formula is refused"
reset
git -C "$harness/tap" commit --quiet --allow-empty -m "Something else"
release
check "exits 2" exitedWith 2
check "names the commit" outputSays "unpushed commit other than this version's formula: Something else"
check "says this run did nothing" outputSays "This run built and published nothing."
check "publishes nothing" test ! -d "$FAKE_GITHUB/releases/$version"

print "A tap whose origin cannot be reached is refused before anything is built"
reset
git -C "$harness/tap" remote set-url origin "$harness/missing-tap.git"
release
check "exits 2" exitedWith 2
check "says fetching failed" outputSays "Fetching origin/main into"
check "builds nothing" eval '! outputSays "Building device-use"'
git -C "$harness/tap" remote set-url origin "$harness/tap.git"

print "A tap checkout on another branch is refused"
reset
git -C "$harness/tap" checkout --quiet -b side
git -C "$harness/tap" push --quiet origin side
release
check "exits 2" exitedWith 2
check "names the branch Homebrew reads" outputSays "Homebrew reads main"
check "publishes nothing" test ! -d "$FAKE_GITHUB/releases/$version"
git -C "$harness/tap" checkout --quiet main

if (( failures > 0 )); then
  print "$failures check(s) failed. The last Release.sh output:"
  cat "$lastOutput"
  exit 1
fi
print "All checks passed."
