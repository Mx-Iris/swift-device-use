#!/bin/zsh -f
# Double-click to build device-use in release mode and link it into ~/.local/bin.
# Safe to run again: it rebuilds and replaces the link.

repositoryRoot=${0:A:h}
binDirectory=$HOME/.local/bin

finish() {
  print
  read -rsk 1 "?Press any key to close this window."
  exit $1
}

print "Building device-use in $repositoryRoot ..."
buildCommand=(/usr/bin/swift build -c release --package-path "$repositoryRoot")
# On machines that queue agent builds, wait in the same queue instead of competing for every core.
if [[ -x $binDirectory/queued-build ]]; then
  buildCommand=("$binDirectory/queued-build" "${buildCommand[@]}")
fi
if ! "${buildCommand[@]}"; then
  print -u2 "The build failed; nothing was installed."
  finish 1
fi

builtExecutable=$repositoryRoot/.build/release/device-use
mkdir -p "$binDirectory"
ln -sf "$builtExecutable" "$binDirectory/device-use"
print "Linked $binDirectory/device-use -> $builtExecutable"

if [[ ":$PATH:" != *":$binDirectory:"* ]]; then
  print "Note: $binDirectory is not on your PATH; add it to use device-use from any directory."
fi
"$binDirectory/device-use" --version >/dev/null && print "device-use $("$binDirectory/device-use" --version) is ready."
finish 0
