#!/bin/sh
# Prints the version after checking VERSION and the newest changelog entry agree (and the tag, for a tag).
set -e
V=$(cat VERSION)
C=$(sed -n '1s/^[^ ]* (\([^)]*\)).*/\1/p' changelog)
if [ -z "$V" ] || [ "$V" != "$C" ]; then
  echo "::error::VERSION ($V) and the newest changelog entry ($C) differ" >&2
  exit 1
fi
if [ "${GITHUB_REF_TYPE:-}" = tag ] && [ "$GITHUB_REF_NAME" != "v$V" ]; then
  echo "::error::tag $GITHUB_REF_NAME does not match version v$V" >&2; exit 1
fi
echo "$V"
