pkgs: with pkgs; [
  (writeShellScriptBin "sri-sha256-remote" ''
    set -eo pipefail
    
    echo "sha256-$(curl -fL "$1" | openssl dgst -sha256 -binary | openssl base64 -)"
  '')

  (writeShellScriptBin "npv" (builtins.readFile ../scripts/npv.sh))

  (writeShellScriptBin "docker-compose" ''
    docker compose --compatibility "$@"
  '')

  (writeShellScriptBin "port-check" ''
    lsof -i "tcp:$@"
  '')

  (writeShellScriptBin "ggst" ''
    set -uo pipefail

    shopt -s nullglob
    directories=(*/ .[^.]*/)
    failed=0

    for directory in "''${directories[@]}"; do
      [[ -d "$directory" ]] || continue
      [[ "$directory" == ".git/" ]] && continue
      git_root=$(git -C "$directory" rev-parse --show-cdup 2>/dev/null) || continue
      [[ -z "$git_root" ]] || continue

      printf '=== %s ===\n' "$directory"
      if ! git -C "$directory" fetch --quiet origin; then
        printf 'warning: failed to fetch origin for %s\n' "$directory" >&2
        failed=1
      fi
      git -C "$directory" status --short --branch || failed=1
      printf 'worktrees:\n'
      git -C "$directory" worktree list || failed=1
      printf '\n'
    done

    exit "$failed"
  '')

  (writeShellScriptBin "ggpra" ''
    set -uo pipefail

    failed=0
    while IFS= read -r -d $'\0' directory; do
      prefix=$(git -C "$directory" rev-parse --show-prefix 2>/dev/null) || continue
      [[ -z "$prefix" ]] || continue

      printf '=== %s ===\n' "$directory"
      upstream=$(git -C "$directory" rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null) || {
        printf 'warning: no upstream configured for %s\n\n' "$directory" >&2
        failed=1
        continue
      }
      printf 'rebasing onto %s\n' "$upstream"
      if ! git -C "$directory" pull --rebase --autostash; then
        printf 'warning: failed to update %s\n' "$directory" >&2
        failed=1
      fi
      printf '\n'
    done < <(find . -type d -name .git -prune -o -type d -print0)

    exit "$failed"
  '')
  
  (writeShellScriptBin "kube-merge-config" ''
    KUBECONFIG=~/.kube/config:$1 kubectl config view --flatten
  '')
]
