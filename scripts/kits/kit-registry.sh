#!/bin/sh
# Runs the registry tool with elfhub's own automatic checks and index reading compiled in, so the tool and the app
# can't drift apart.
set -eu
repository_root="$(cd "$(dirname "$0")/../.." && pwd)"
build_directory="$(mktemp -d)"
trap 'rm -rf "$build_directory"' EXIT
cp "$repository_root/scripts/kits/kit-registry.swift" "$build_directory/main.swift"
xcrun swiftc -O -o "$build_directory/kit-registry" "$build_directory/main.swift" "$repository_root/elfhub/KitStaticChecks.swift" "$repository_root/elfhub/KitRegistryIndexReading.swift"
"$build_directory/kit-registry" "$@"
