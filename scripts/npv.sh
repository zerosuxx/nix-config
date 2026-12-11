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

fetch_file() {
  local api_url="https://api.github.com/repos/NixOS/nixpkgs/contents/$1"

  curl -fsSL --get --data-urlencode "ref=$branch" "$api_url" |
    jq -er '.content | gsub("\\n"; "")' |
    base64 -d
}

package_definition=$(fetch_file "$package_path" 2>/dev/null) || package_definition=''

if [[ -z $package_definition ]]; then
  all_packages=$(fetch_file pkgs/top-level/all-packages.nix) || {
    printf 'Could not read all-packages.nix from Nixpkgs branch %s.\n' "$branch" >&2
    exit 1
  }

  package_binding=$(awk -v package="$package" '
    /^  [^ ]/ && $1 == package && $2 == "=" {
      value = $3
      sub(/;$/, "", value)
      print value
      exit
    }
  ' <<< "$all_packages")

  if [[ $package_binding == callPackage ]]; then
    package_file_path=$(awk -v package="$package" '
      /^  [^ ]/ && $1 == package && $2 == "=" && $3 == "callPackage" {
        print $4
        exit
      }
    ' <<< "$all_packages")
  elif [[ $package_binding =~ ^[a-zA-Z0-9_]+$ ]]; then
    package_file_path=$(awk -v attribute="$package_binding" '
      index($0, attribute " = callPackage ") {
        sub(/^.*callPackage /, "")
        sub(/[[:space:]].*$/, "")
        print
        exit
      }
    ' <<< "$all_packages")
  fi

  if [[ -z ${package_file_path:-} ]]; then
    printf 'Could not resolve %s to a package file on Nixpkgs branch %s.\n' "$package" "$branch" >&2
    exit 1
  fi

  package_path="pkgs/${package_file_path#../}"
  package_definition=$(fetch_file "$package_path") || {
    printf 'Could not read %s for %s on Nixpkgs branch %s.\n' "$package_path" "$package" "$branch" >&2
    exit 1
  }
fi

version=$(sed -nE '/^[[:space:]]*version[[:space:]]*=[[:space:]]*"[^"]+"/ { s/^[[:space:]]*version[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/; p; q; }' <<< "$package_definition")

if [[ -z $version ]]; then
  sources_path="${package_path%/*}/sources.json"
  version=$(fetch_file "$sources_path" | jq -er '.version') || {
    printf 'Could not read a version from %s on branch %s.\n' "$package" "$branch" >&2
    exit 1
  }
fi

printf '%s\n' "$version"
