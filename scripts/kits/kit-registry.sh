#!/bin/sh
# Runs the registry tool with elfhub's own automatic checks, index reading and .kit limits compiled in, so the tool and the app
# can't drift apart.
set -eu
repository_root="$(cd "$(dirname "$0")/../.." && pwd)"
build_directory="$(mktemp -d)"
trap 'rm -rf "$build_directory"' EXIT
cp "$repository_root/scripts/kits/kit-registry.swift" "$build_directory/main.swift"
xcrun swiftc -O -o "$build_directory/kit-registry" "$build_directory/main.swift" "$repository_root/elfhub/KitStaticChecks.swift" "$repository_root/elfhub/KitRegistryIndexReading.swift" \
  "$repository_root/elfhub/KitPackageLayout.swift" "$repository_root/elfhub/ElfPackage.swift" "$repository_root/elfhub/ElfArchive.swift"
"$build_directory/kit-registry" "$@"
