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

now_microseconds() {
  if [[ -n ${EPOCHREALTIME:-} ]]; then
    printf '%s\n' "${EPOCHREALTIME/./}"
  else
    printf '%s\n' "$((SECONDS * 1000000))"
  fi
}

fetch_file() {
  local api_url="https://api.github.com/repos/NixOS/nixpkgs/contents/$1"
  local raw_url="https://raw.githubusercontent.com/NixOS/nixpkgs/$branch/$1"
  local url=$raw_url use_api=0 started_at ended_at curl_status response

  if [[ $branch == */* ]]; then
    url=$api_url
    use_api=1
  fi

  if [[ ${NPV_TIMING:-0} == 1 ]]; then
    started_at=$(now_microseconds)
  fi

  if (( use_api )); then
    if response=$(curl -fsSL --get --data-urlencode "ref=$branch" "$url" 2>/dev/null); then
      curl_status=0
    else
      curl_status=$?
    fi
  elif response=$(curl -fsSL "$url" 2>/dev/null); then
    curl_status=0
  else
    curl_status=$?
  fi

  if [[ ${NPV_TIMING:-0} == 1 ]]; then
    ended_at=$(now_microseconds)
    printf 'npv timing: curl %s took %d ms (exit %d)\n' \
      "$1" "$(((ended_at - started_at) / 1000))" "$curl_status" >&2
  fi

  if (( curl_status != 0 )); then
    return "$curl_status"
  fi

  if (( use_api )); then
    jq -er '.content' <<< "$response" | base64 -d
  else
    printf '%s\n' "$response"
  fi
}

extract_version() {
  sed -nE '/^[[:space:]]*version[[:space:]]*=[[:space:]]*"[^"]+"/ { s/^[[:space:]]*version[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/; p; q; }' <<< "$1"
}

extract_sources_version() {
  local sources

  sources=$(fetch_file "$1") || return 1
  jq -er '.version' <<< "$sources" 2>/dev/null
}

extract_manifest_version() {
  local api_url="https://api.github.com/repos/NixOS/nixpkgs/contents/$1"
  local started_at ended_at curl_status version_from_manifest

  if [[ ${NPV_TIMING:-0} == 1 ]]; then
    started_at=$(now_microseconds)
  fi

  if version_from_manifest=$(
    curl -fsSL --get --data-urlencode "ref=$branch" "$api_url" 2>/dev/null |
      jq -er '.content' |
      base64 -d |
      zstd -dc |
      jq -er '.version'
  ); then
    curl_status=0
  else
    curl_status=$?
  fi

  if [[ ${NPV_TIMING:-0} == 1 ]]; then
    ended_at=$(now_microseconds)
    printf 'npv timing: fetch/decode %s took %d ms (exit %d)\n' \
      "$1" "$(((ended_at - started_at) / 1000))" "$curl_status" >&2
  fi

  (( curl_status == 0 )) || return "$curl_status"
  printf '%s\n' "$version_from_manifest"
}

resolve_legacy_package_path() {
  local all_packages package_binding package_file_path

  all_packages=$(fetch_file pkgs/top-level/all-packages.nix) || return 1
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

  [[ -n $package_file_path ]] || return 1
  printf 'pkgs/%s\n' "${package_file_path#../}"
}

package_definition=$(fetch_file "$package_path") || package_definition=''

if [[ -z $package_definition ]]; then
  legacy_package_path=$(resolve_legacy_package_path) || legacy_package_path=''
  if [[ -n $legacy_package_path ]]; then
    package_path=$legacy_package_path
    package_definition=$(fetch_file "$package_path") || package_definition=''
  fi
fi

version=$(extract_version "$package_definition")

if [[ -z $version ]]; then
  version=$(extract_sources_version "${package_path%/*}/sources.json") || version=''
fi

if [[ -z $version ]]; then
  version=$(extract_manifest_version "${package_path%/*}/manifest.zst.json") || version=''
fi

if [[ -z $version ]]; then
  nix_reference="github:NixOS/nixpkgs/$branch#$package.version"
  printf 'npv: Bash resolver could not determine %s; using the slower nix eval fallback.\n' "$package" >&2
  if [[ ${NPV_TIMING:-0} == 1 ]]; then
    started_at=$(now_microseconds)
  fi

  if version=$(nix eval --extra-experimental-features 'nix-command flakes' --raw "$nix_reference" 2>/dev/null); then
    eval_status=0
  else
    eval_status=$?
  fi

  if [[ ${NPV_TIMING:-0} == 1 ]]; then
    ended_at=$(now_microseconds)
    printf 'npv timing: nix eval %s took %d ms (exit %d)\n' \
      "$package" "$(((ended_at - started_at) / 1000))" "$eval_status" >&2
  fi

  if (( eval_status != 0 )); then
    printf 'Could not resolve a version for %s on Nixpkgs branch %s.\n' "$package" "$branch" >&2
    exit 1
  fi
fi

printf '%s\n' "$version"
