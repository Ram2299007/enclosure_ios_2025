#!/bin/sh
# Xcode Cloud runs this right after cloning. Pods/ is not in git, so install it here.
set -e

export LANG=en_US.UTF-8
export HOMEBREW_NO_AUTO_UPDATE=1
export HOMEBREW_NO_INSTALL_CLEANUP=1

command -v pod >/dev/null 2>&1 || brew install cocoapods

cd "$CI_PRIMARY_REPOSITORY_PATH"
pod install --deployment
