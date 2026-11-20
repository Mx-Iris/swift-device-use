#!/bin/zsh
# Keeps the CoreDevice stub in Frameworks/CoreDevice.xcframework in step with the CoreDevice framework
# that Xcode installs at /Library/Developer/PrivateFrameworks/CoreDevice.framework.
#
#   Scripts/GenerateCoreDeviceStub.sh verify     Check that every symbol in
#                                                Frameworks/CoreDeviceRequiredSymbols.txt is still exported
#                                                by the installed CoreDevice. Changes no files.
#   Scripts/GenerateCoreDeviceStub.sh generate   Regenerate CoreDevice.tbd from the installed framework,
#                                                then run the same check.
#
# Exit status: 0 when every required symbol is present, 1 when any is missing, 2 on usage or setup errors.
set -euo pipefail

repositoryRoot=${0:A:h:h}
installedFramework=/Library/Developer/PrivateFrameworks/CoreDevice.framework
installedBinary=$installedFramework/Versions/A/CoreDevice
installedUtilitiesBinary=/Library/Developer/PrivateFrameworks/CoreDeviceUtilities.framework/Versions/A/CoreDeviceUtilities
stubFramework=$repositoryRoot/Frameworks/CoreDevice.xcframework/macos-arm64/CoreDevice.framework
requiredSymbolsFile=$repositoryRoot/Frameworks/CoreDeviceRequiredSymbols.txt

mode=${1:-verify}
if [[ $mode != verify && $mode != generate ]]; then
  print -u2 "usage: ${0:t} [verify|generate]"
  exit 2
fi

if [[ ! -f $installedBinary || ! -f $installedUtilitiesBinary ]]; then
  print -u2 "CoreDevice is not installed at $installedFramework. Install Xcode 27 and run it once."
  exit 2
fi

installedVersion=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$installedFramework/Versions/A/Resources/Info.plist")
print "Installed CoreDevice: $installedVersion"

if [[ $mode == generate ]]; then
  temporaryDirectory=$(mktemp -d -t CoreDeviceStub)
  trap 'rm -rf "$temporaryDirectory"' EXIT
  xcrun tapi stubify --filetype=tbd-v4 "$installedBinary" -o "$temporaryDirectory/CoreDevice.tbd"
  # tapi records only the arm64e slice; arm64 clients must be allowed to link against it too.
  sed 's/\[ arm64e-macos \]/[ arm64-macos, arm64e-macos ]/g' "$temporaryDirectory/CoreDevice.tbd" > "$stubFramework/CoreDevice.tbd"
  print "Regenerated $stubFramework/CoreDevice.tbd"
fi

exportedSymbolsFile=$(mktemp -t CoreDeviceExportedSymbols)
{
  xcrun nm -gUj "$installedBinary"
  xcrun nm -gUj "$installedUtilitiesBinary"
} | sort -u > "$exportedSymbolsFile"

missingCount=0
checkedCount=0
while IFS= read -r line; do
  symbol=${line%%#*}
  symbol=${symbol//[[:space:]]/}
  [[ -z $symbol ]] && continue
  checkedCount=$((checkedCount + 1))
  if ! grep -qxF -- "$symbol" "$exportedSymbolsFile"; then
    missingCount=$((missingCount + 1))
    print -u2 "missing: $symbol  # $(print -r -- "$symbol" | xcrun swift-demangle --simplified)"
  fi
done < "$requiredSymbolsFile"
rm -f "$exportedSymbolsFile"

if (( missingCount > 0 )); then
  print -u2 "$missingCount of $checkedCount required symbols are missing from CoreDevice $installedVersion."
  print -u2 "Update the hand-written interface in $stubFramework/Modules before building."
  exit 1
fi
print "All $checkedCount required symbols are exported by CoreDevice $installedVersion."
