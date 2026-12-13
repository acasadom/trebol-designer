#!/bin/sh
# Copies the designer's app (../app, without its tests) into trebol_designer/app, where the wheel ships it,
# and checks that pyproject.toml has the version of package.json: one version for both packages.
#   python/sync-app.sh
set -e
here=$(cd "$(dirname "$0")" && pwd)
want=$(sed -n 's/^  "version": "\(.*\)",$/\1/p' "$here/../package.json")
have=$(sed -n 's/^version = "\(.*\)"$/\1/p' "$here/pyproject.toml")
if [ "$want" != "$have" ]; then
  echo "pyproject.toml has version $have, package.json $want" >&2
  exit 1
fi
rm -rf "$here/trebol_designer/app"
mkdir -p "$here/trebol_designer/app"
(cd "$here/../app" && find . -type f ! -name '*.test.trb' ! -name '.*' | while read -r f; do
  mkdir -p "$here/trebol_designer/app/$(dirname "$f")"
  cp "$f" "$here/trebol_designer/app/$f"
done)
echo "designer app synced ($(ls "$here/trebol_designer/app" | wc -l | tr -d ' ') files), version $want"
