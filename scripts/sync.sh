#!/bin/sh
# Rebuild templates/ from the Unraid templates in the project repositories.
#
# Each project keeps its own unraid/<app>.xml as the source of truth. The copy
# here differs in two lines only: <TemplateURL> points at the copy in this
# repository (Community Applications expects that), and <Icon> points at the
# icon in icons/. Run it after a project changed its template, then commit.
#
# The template is taken from the project's latest release (the tag the
# published image is built from), so an unreleased change on main never
# reaches Community Applications. Without a release it falls back to main and
# says so; when the GitHub API can't be reached, the app is not synced.
set -eu

OWNER=Tom-Joad
HERE=https://raw.githubusercontent.com/$OWNER/unraid-templates/main

# app  repository  path of the template in that repository
APPS='
documentbutler               documentbutler               unraid/documentbutler.xml
tdld                         TDLD                         unraid/tdld.xml
cf-managed-network-endpoint  cf-managed-network-endpoint  unraid/cf-managed-network-endpoint.xml
ucg-config-backup            ucg-config-backup            unraid/ucg-config-backup.xml
wol-relay-container          wol-relay-container          unraid/wol-relay-container.xml
panacontrol                  PanaControl                  unraid/panacontrol.xml
buybutler                    buybutler                    unraid/buybutler.xml
'

cd "$(dirname "$0")/.."

fetch() { curl -fsSL --max-time 30 --retry 3 --retry-all-errors "$@"; }

# Latest release tag of a repository. Prints nothing when the project has no
# release (404); fails when the API can't be reached or answers without a tag,
# so a transient error never turns into a sync from main.
latest_tag() {
  json=$(mktemp)
  code=$(curl -sSL --max-time 30 --retry 3 --retry-all-errors -o "$json" -w '%{http_code}' \
    ${GH_TOKEN:+-H "Authorization: Bearer $GH_TOKEN"} \
    "https://api.github.com/repos/$OWNER/$1/releases/latest") || code=000
  case $code in
    200)
      tag=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["tag_name"] or "")' "$json" 2>/dev/null) || tag=
      if [ -z "$tag" ]; then
        echo "$1: release lookup returned no tag" >&2
        rm -f "$json"
        return 1
      fi
      echo "$tag"
      ;;
    404) ;;
    *) echo "$1: release lookup failed (HTTP $code)" >&2; rm -f "$json"; return 1 ;;
  esac
  rm -f "$json"
}

# Copy one app. Returns non-zero (and leaves templates/<app>.xml untouched)
# when it can't, so one broken project doesn't stop the others.
sync_app() {
  app=$1 repo=$2 path=$3
  ref=$(latest_tag "$repo") || return 1
  if [ -z "$ref" ]; then
    ref=main
    echo "$app: no release yet, using main" >&2
  fi
  src=https://raw.githubusercontent.com/$OWNER/$repo/$ref/$path
  [ -f "icons/$app.png" ] || { echo "$app: icons/$app.png is missing" >&2; return 1; }
  tmp=$(mktemp)
  err=
  fetch "$src" -o "$tmp" || err="cannot fetch $src"
  # A truncated download must not count as success: it has to parse as XML.
  [ -n "$err" ] || python3 -c 'import sys, xml.etree.ElementTree as ET; ET.parse(sys.argv[1])' "$tmp" 2>/dev/null || err="$src is not well-formed XML"
  [ -n "$err" ] || grep -q '<TemplateURL>' "$tmp" || err="$src has no <TemplateURL>"
  if [ -n "$err" ]; then
    echo "$app: $err" >&2
    rm -f "$tmp"
    return 1
  fi
  # Drop any icon of its own, then put ours right after the TemplateURL.
  # Written to a temporary file first, so a failure keeps the old copy.
  if ! { sed -e '/<Icon>/d' \
      -e "s|<TemplateURL>.*</TemplateURL>|<TemplateURL>$HERE/templates/$app.xml</TemplateURL>\\
  <Icon>$HERE/icons/$app.png</Icon>|" \
      "$tmp" > "$tmp.out" && mv "$tmp.out" "templates/$app.xml"; }; then
    echo "$app: cannot write templates/$app.xml" >&2
    rm -f "$tmp" "$tmp.out"
    return 1
  fi
  rm -f "$tmp" "$tmp.out"
  echo "templates/$app.xml <- $repo/$path@$ref"
}

# Every app is tried; the failures are collected and reported at the end, so
# the workflow can still propose the templates that were copied.
failed=
while read -r app repo path; do
  [ -n "$app" ] || continue
  sync_app "$app" "$repo" "$path" || failed="$failed $app"
done <<EOF
$APPS
EOF

if [ -n "$failed" ]; then
  # For the sync workflow, which keeps these apps as its pull request has them.
  [ -z "${GITHUB_OUTPUT:-}" ] || echo "failed=${failed# }" >> "$GITHUB_OUTPUT"
  echo "Not synced:$failed" >&2
  exit 1
fi
