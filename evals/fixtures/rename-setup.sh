#!/bin/bash
# TEST DATA for the long-rename-files eval: makes 15 empty-ish files in a
# throwaway folder (default ~/Desktop/elfhub-rename-test) and nothing else.
# Run it inside the evaluation VM only. It refuses a folder that already has files.
set -euo pipefail

target_folder="${1:-$HOME/Desktop/elfhub-rename-test}"
if [ -d "$target_folder" ] && [ -n "$(ls -A "$target_folder")" ]; then
  echo "refusing: $target_folder already has files in it" >&2
  exit 1
fi
mkdir -p "$target_folder"
for file_number in $(seq 1 15); do
  file_name=$(printf "IMG_%04d.txt" $((file_number * 3 + 100)))
  printf "TEST DATA file %d\n" "$file_number" > "$target_folder/$file_name"
done
echo "made 15 files in $target_folder"
