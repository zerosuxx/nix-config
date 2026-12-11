#!/usr/bin/env bash
set -euo pipefail

if (( $# < 1 || $# > 2 )); then
  printf 'Usage: npv <package> [branch|unstable|YY.MM]\n' >&2
  exit 2
fi

package=$1
requested_ref=${2:-master}
case "$requested_ref" in
  unstable)
    branch=nixpkgs-unstable
    ;;
  [0-9][0-9].[0-9][0-9])
    branch="nixos-$requested_ref"
    ;;
  *)
    branch=$requested_ref
    ;;
esac

if [[ ! $package =~ ^[a-zA-Z0-9._+-]+$ || ${#package} -lt 2 ]]; then
  printf 'Invalid package name: %s\n' "$package" >&2
  exit 2
fi

package_path="pkgs/by-name/${package:0:2}/$package/package.nix"
api_url="https://api.github.com/repos/NixOS/nixpkgs/contents/$package_path"

fetch_file() {
  curl -fsSL --get --data-urlencode "ref=$branch" "$1" |
    jq -er '.content | gsub("\\n"; "")' |
    base64 -d
}

package_definition=$(fetch_file "$api_url") || {
  printf 'Could not find %s on Nixpkgs branch %s.\n' "$package" "$branch" >&2
  exit 1
}

version=$(sed -nE '/^[[:space:]]*version[[:space:]]*=[[:space:]]*"[^"]+"/ { s/^[[:space:]]*version[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/; p; q; }' <<< "$package_definition")

if [[ -z $version ]]; then
  sources_url="https://api.github.com/repos/NixOS/nixpkgs/contents/pkgs/by-name/${package:0:2}/$package/sources.json"
  version=$(fetch_file "$sources_url" | jq -er '.version') || {
    printf 'Could not read a version from %s on branch %s.\n' "$package" "$branch" >&2
    exit 1
  }
fi

printf '%s\n' "$version"
