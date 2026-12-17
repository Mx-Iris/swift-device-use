#!/bin/zsh
# Publishes a release of device-use: builds the Apple silicon binary, tags the commit, creates the GitHub
# release with the binary and the notes, and points the Homebrew formula in Mx-Iris/homebrew-tap at it.
#
#   Scripts/Release.sh <version> --notes <file> [--tap <path>] [--scratch-path <path>] [--dry-run]
#
#   <version>              must equal `version` in Sources/DeviceUseCommand/DeviceUseCommandLine.swift
#   --notes <file>         the release notes for this version; an Install section is appended to them
#   --tap <path>           the Mx-Iris/homebrew-tap checkout (default below)
#   --scratch-path <path>  the SwiftPM build folder (default <repository>/.build)
#   --dry-run              check, build, verify and package only, and print the formula; publishes nothing
#
# Run it on main, clean and pushed, on an Apple silicon Mac with Xcode 27. When a step fails, run the
# same command again: a tag already on this commit, a release already published and a formula commit not
# yet pushed are kept, and the formula always takes the checksum of the file the release serves. If main
# has moved on since, finish the release at the tagged commit (git worktree add <path> <version>).
# Scripts/TestRelease.sh runs this script against local repositories and a stand-in gh.
#
# Exit status: 0 released (or the dry run passed), 1 a step failed (rerun), 2 a usage or preflight error
# (this run built and published nothing).
set -euo pipefail

scriptName=${0:t}
repositoryRoot=${0:A:h:h}
repositorySlug=Mx-Iris/swift-device-use
tapSlug=Mx-Iris/homebrew-tap
defaultTapPath=/Volumes/Repositories/Private/Personal/Other/homebrew-tap
coreDeviceBinary=/Library/Developer/PrivateFrameworks/CoreDevice.framework/Versions/A/CoreDevice

usage() {
  print -u2 "usage: $scriptName <version> --notes <file> [--tap <path>] [--scratch-path <path>] [--dry-run]"
  exit 2
}

preflightFailure() {
  print -u2 "Error: $*"
  exit 2
}

stepFailure() {
  print -u2 "Error: $*"
  exit 1
}

step() {
  print "==> $*"
}

workDirectory=""
# preflight, then build (nothing published yet), then publish.
phase=preflight
finish() {
  local exitStatus=$?
  [[ -n $workDirectory ]] && rm -rf "$workDirectory"
  (( exitStatus == 0 )) && return
  case $phase in
    preflight)
      print -u2 "This run built and published nothing."
      if [[ -n $version ]] && git -C "$repositoryRoot" rev-parse --verify --quiet "refs/tags/$version" >/dev/null 2>&1; then
        print -u2 "The tag $version exists: an earlier run already published part of this release. Documentations/Internal/Releasing.md says how to finish it."
      fi
      exit 2 ;;
    build) print -u2 "Nothing was published. Fix the cause and run the same command again."; exit 1 ;;
    *) print -u2 "The release stopped. Fix the cause and run the same command again: it keeps what is already done."; exit 1 ;;
  esac
}
trap finish EXIT

version=""
notesPath=""
tapPath=$defaultTapPath
scratchPath=$repositoryRoot/.build
dryRun=false
while (( $# > 0 )); do
  case $1 in
    --notes) (( $# >= 2 )) || usage; notesPath=$2; shift 2 ;;
    --tap) (( $# >= 2 )) || usage; tapPath=$2; shift 2 ;;
    --scratch-path) (( $# >= 2 )) || usage; scratchPath=$2; shift 2 ;;
    --dry-run) dryRun=true; shift ;;
    -*) print -u2 "Unknown option $1"; usage ;;
    *) [[ -z $version ]] || usage; version=$1; shift ;;
  esac
done
[[ -n $version && -n $notesPath ]] || usage

# --- Preflight: nothing is built or published before every check passes.

[[ $version =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || preflightFailure "$version is not a version such as 0.11.0."
sourceVersion=$(sed -nE 's/^ *version: "([^"]+)",$/\1/p' "$repositoryRoot/Sources/DeviceUseCommand/DeviceUseCommandLine.swift")
[[ $sourceVersion == "$version" ]] \
  || preflightFailure "$version is not the command line's version, $sourceVersion (Sources/DeviceUseCommand/DeviceUseCommandLine.swift)."
[[ -s $notesPath ]] || preflightFailure "The notes file $notesPath is missing or empty."
notesPath=${notesPath:A}
[[ $(uname -m) == arm64 ]] || preflightFailure "Release on an Apple silicon Mac: the binary is built for this one."
[[ -f $coreDeviceBinary ]] || preflightFailure "CoreDevice is not installed; install Xcode 27 and open it once."

if ! $dryRun; then
  command -v gh >/dev/null || preflightFailure "gh, the GitHub command line, is not installed."
  gh auth status --hostname github.com >/dev/null 2>&1 || preflightFailure "gh is not logged in to github.com."
  [[ -z $(git -C "$repositoryRoot" status --porcelain) ]] || preflightFailure "The working tree has uncommitted changes."
  git -C "$repositoryRoot" fetch --quiet origin main --tags \
    || preflightFailure "Fetching origin main and its tags failed. If a local tag differs from origin's (another Mac released it), delete the local one with git tag -d."
  head=$(git -C "$repositoryRoot" rev-parse HEAD)
  if taggedCommit=$(git -C "$repositoryRoot" rev-parse --verify --quiet "refs/tags/$version^{commit}"); then
    # An earlier run tagged this version: finish it at that commit, even after main moved on.
    [[ $taggedCommit == "$head" ]] \
      || preflightFailure "The tag $version marks $taggedCommit, not this commit. To finish that release, run this script at the tag: git worktree add <path> $version."
    git -C "$repositoryRoot" merge-base --is-ancestor "$taggedCommit" origin/main \
      || preflightFailure "The tag $version marks a commit that is not in origin/main."
  else
    [[ $(git -C "$repositoryRoot" branch --show-current) == main ]] || preflightFailure "Release from main."
    [[ $head == $(git -C "$repositoryRoot" rev-parse origin/main) ]] \
      || preflightFailure "main is not the same as origin/main; push or pull first."
  fi
fi

# The tap is checked in a dry run too: it is where the formula goes.
[[ -d $tapPath/.git ]] || preflightFailure "No checkout of $tapSlug at $tapPath; clone it there or pass --tap."
[[ -z $(git -C "$tapPath" status --porcelain) ]] || preflightFailure "The tap checkout $tapPath has uncommitted changes."
tapBranch=$(git -C "$tapPath" branch --show-current)
[[ -n $tapBranch ]] || preflightFailure "The tap checkout $tapPath is not on a branch."
git -C "$tapPath" fetch --quiet origin "$tapBranch" || preflightFailure "Fetching origin/$tapBranch into $tapPath failed."
# Homebrew reads the tap's default branch only.
tapDefaultBranch=$(git -C "$tapPath" ls-remote --symref origin HEAD | sed -nE 's#^ref: refs/heads/([^[:space:]]+)[[:space:]]+HEAD$#\1#p')
[[ $tapBranch == "$tapDefaultBranch" ]] \
  || preflightFailure "The tap checkout is on $tapBranch, but Homebrew reads ${tapDefaultBranch:-its default branch}; switch to it."
git -C "$tapPath" merge-base --is-ancestor "origin/$tapBranch" HEAD \
  || preflightFailure "The tap checkout is behind or apart from origin/$tapBranch; pull first."
# Ahead only by this version's formula commit, which an earlier run committed but could not push.
for unpushedSubject in ${(f)"$(git -C "$tapPath" log --format=%s "origin/$tapBranch..HEAD")"}; do
  [[ $unpushedSubject == "device-use $version" ]] \
    || preflightFailure "The tap checkout has an unpushed commit other than this version's formula: $unpushedSubject"
done

phase=build

# --- Build, check and package.

step "Building device-use $version"
buildCommand=(/usr/bin/swift build -c release --package-path "$repositoryRoot" --scratch-path "$scratchPath")
# On machines that queue builds, wait in the same queue instead of competing for every core.
if [[ -x $HOME/.local/bin/queued-build ]]; then
  buildCommand=("$HOME/.local/bin/queued-build" "${buildCommand[@]}")
fi
"${buildCommand[@]}" || stepFailure "The build failed."
binaryPath=$(/usr/bin/swift build -c release --package-path "$repositoryRoot" --scratch-path "$scratchPath" --show-bin-path)/device-use

step "Checking the binary"
builtVersion=$("$binaryPath" --version)
[[ $builtVersion == "$version" ]] || stepFailure "The binary says it is $builtVersion, not $version."
[[ $(lipo -archs "$binaryPath") == arm64 ]] || stepFailure "The binary is not arm64 only: $(lipo -archs "$binaryPath")."
linkedLibraries=$(otool -L "$binaryPath")
[[ $linkedLibraries == *"$coreDeviceBinary"* ]] || stepFailure "The binary does not link $coreDeviceBinary."

assetName=device-use-$version-macos-arm64.tar.gz
artifactsDirectory=$scratchPath/release-artifacts/$version
step "Packaging $assetName"
rm -rf "$artifactsDirectory"
mkdir -p "$artifactsDirectory/package"
cp "$binaryPath" "$artifactsDirectory/package/device-use"
cp "$repositoryRoot/LICENSE" "$artifactsDirectory/package/LICENSE"
tar -czf "$artifactsDirectory/$assetName" -C "$artifactsDirectory/package" device-use LICENSE
assetPath=$artifactsDirectory/$assetName
assetChecksum=$(shasum -a 256 "$assetPath" | cut -d ' ' -f 1)
assetURL=https://github.com/$repositorySlug/releases/download/$version/$assetName

# The formula, from the checksum of the file the release holds.
formulaText() {
  cat <<EOF
class DeviceUse < Formula
  desc "Drive a physical iPhone or iPad from a Mac: touches, keys, buttons, screenshots"
  homepage "https://github.com/$repositorySlug"
  url "$assetURL"
  sha256 "$1"
  license "MIT"

  depends_on arch: :arm64
  depends_on xcode: "27.0"

  def install
    bin.install "device-use"
  end

  test do
    assert_equal version.to_s, shell_output("#{bin}/device-use --version").strip
  end
end
EOF
}

if $dryRun; then
  print "Dry run: built and packaged $assetPath"
  print "sha256 $assetChecksum"
  print -- "--- Formula/device-use.rb"
  formulaText "$assetChecksum"
  exit 0
fi

# --- Publish. Each step keeps what an earlier run already did.

phase=publish
workDirectory=$(mktemp -d)

step "Tagging $head as $version"
if ! git -C "$repositoryRoot" rev-parse --verify --quiet "refs/tags/$version" >/dev/null; then
  git -C "$repositoryRoot" tag -a "$version" -m "device-use $version"
fi
if [[ -z $(git -C "$repositoryRoot" ls-remote --tags origin "refs/tags/$version") ]]; then
  git -C "$repositoryRoot" push --quiet origin "refs/tags/$version" || stepFailure "Pushing the tag failed."
fi

step "Publishing the GitHub release"
if gh release view "$version" --repo "$repositorySlug" >/dev/null 2>&1; then
  # Created by an earlier run: keep its file, so the formula matches what people download.
  releaseAssets=$(gh release view "$version" --repo "$repositorySlug" --json assets --jq '.assets[].name')
  if [[ ${(f)releaseAssets} != *"$assetName"* ]]; then
    gh release upload "$version" "$assetPath" --repo "$repositorySlug" || stepFailure "Uploading $assetName failed."
  fi
  # A run that stopped while publishing can leave a draft, which nobody else can download.
  if [[ $(gh release view "$version" --repo "$repositorySlug" --json isDraft --jq .isDraft) == true ]]; then
    gh release edit "$version" --repo "$repositorySlug" --draft=false >/dev/null || stepFailure "Publishing the draft release failed."
  fi
else
  notesWithInstall=$workDirectory/notes.md
  {
    cat "$notesPath"
    cat <<EOF

## Install

\`\`\`sh
brew install mx-iris/tap/device-use
\`\`\`

Already installed with Homebrew: \`brew upgrade device-use\`. It needs an Apple silicon Mac with Xcode 27 installed and opened once. To build from source instead, see the [README](https://github.com/$repositorySlug#install).
EOF
  } > "$notesWithInstall"
  gh release create "$version" "$assetPath" --repo "$repositorySlug" --verify-tag \
    --title "device-use $version" --notes-file "$notesWithInstall" || stepFailure "Creating the release failed."
fi

# The formula takes the checksum of the file anyone downloads: a rebuilt package would differ.
step "Downloading the published file"
publishedPath=$workDirectory/published.tar.gz
for attempt in 1 2 3 4 5; do
  curl --fail --silent --show-error --location --output "$publishedPath" "$assetURL" && break
  (( attempt < 5 )) || stepFailure "Downloading $assetURL failed. If the release holds a broken $assetName, delete it (gh release delete-asset $version $assetName --repo $repositorySlug) and run again."
  sleep 3
done
assetChecksum=$(shasum -a 256 "$publishedPath" | cut -d ' ' -f 1)

step "Updating Formula/device-use.rb in $tapSlug"
mkdir -p "$tapPath/Formula"
formulaText "$assetChecksum" > "$tapPath/Formula/device-use.rb"
if [[ -n $(git -C "$tapPath" status --porcelain) ]]; then
  git -C "$tapPath" add Formula/device-use.rb
  git -C "$tapPath" commit --quiet -m "device-use $version"
fi
if [[ -n $(git -C "$tapPath" log --oneline "origin/$tapBranch..HEAD") ]]; then
  git -C "$tapPath" push --quiet origin "$tapBranch" || stepFailure "Pushing the formula failed."
fi

print "Released device-use $version: https://github.com/$repositorySlug/releases/tag/$version"
print "Install: brew install mx-iris/tap/device-use"
