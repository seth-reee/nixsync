# Loaded by nixos-sync.nix with the packaged PATH and declarative settings.
readonly state=/var/lib/nixos-sync
readonly checkout=$state/checkout
readonly snapshots=/var/lib/nixos-sync-deployments
readonly managed=/etc/nixos/managed
readonly marker=$state/last-deployed
readonly status_dir=/var/lib/nixos-sync-status
readonly failed_marker=$status_dir/last-failed-activation
readonly local_ref=refs/heads/nixsync

die() { printf 'nixsync: %s\n' "$*" >&2; exit 1; }

umask 077
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0
g() { git -c core.hooksPath=/dev/null -C "$checkout" "$@"; }

if [[ ${1:-} == status ]]; then
  printf 'Source: %s (%s)\n' "$repository" "$branch"
  current=$(g rev-parse --verify HEAD 2>/dev/null) || current='not fetched'
  deployed='not deployed'
  if [[ -f $marker ]]; then read -r deployed < "$marker"; fi
  printf 'Local Git commit: %s\nLast successfully deployed commit: %s\n' "$current" "$deployed"
  if [[ -f $failed_marker ]]; then
    read -r failed_commit failed_status failed_at < "$failed_marker"
    printf 'Failed activation: %s (exit %s at %s)\n' "$failed_commit" "$failed_status" "$failed_at"
  fi
  exit
fi

exec 9>/run/nixos-sync.lock
flock --nonblock 9 || die "another synchronization, deployment or coordinated rebuild is running"

scratch=$(mktemp -d /run/nixos-sync.XXXXXX)
stage=$scratch/config
mkdir -- "$stage"
pending=
etc_tmp=
prepared=
cleanup() {
  rm -rf -- "$scratch"
  if [[ -n $pending ]]; then rm -f -- "$pending"; fi
  if [[ -n $etc_tmp ]]; then rm -rf -- "$etc_tmp"; fi
  if [[ -n $prepared && $(readlink -- "$managed" 2>/dev/null || true) != "$prepared" ]]; then
    rm -rf -- "$prepared"
  fi
}
trap cleanup EXIT

stage_config() {
  local revision=$1
  cp -a -- /etc/nixos/. "$stage/"
  if "$atomic_layout"; then
    [[ ! -e $managed || -L $managed ]] || die "$managed must be a deployment symlink"
    if [[ -n $revision ]]; then
      install -d -m 0755 "$snapshots"
      prepared=$(mktemp -d "$snapshots/deployment.XXXXXXXX")
      g archive "$revision" -- "${managed_paths[@]}" | tar -xf - -C "$prepared"
      printf '%s\n' "$revision" > "$prepared/.revision"
      chmod -R u=rwX,go=rX -- "$prepared"
      rm -f -- "$stage/managed"
      ln -s -- "$prepared" "$stage/managed"
    fi
  elif [[ -n $revision ]]; then
    # The machine still supplies its entry point, hardware and local modules.
    local path
    for path in "${managed_paths[@]}"; do
      rm -rf -- "${stage:?}/${path:?}"
    done
    g archive "$revision" -- "${managed_paths[@]}" | tar -xf - -C "$stage"
  fi
}

sync_etc_nixos() {
  local target=/etc/nixos
  etc_tmp=$(mktemp -d "$target/.nixsync-stage.XXXXXX")
  local path
  for path in "${managed_paths[@]}"; do
    cp -a -- "$stage/$path" "$etc_tmp/"
    chmod -R u=rwX,go=rX -- "$etc_tmp/$path"
  done
  mkdir -- "$etc_tmp/old"
  for path in "${managed_paths[@]}"; do
    if [[ -e $target/$path || -L $target/$path ]]; then
      mv -T -- "$target/$path" "$etc_tmp/old/$path"
    fi
    if ! mv -T -- "$etc_tmp/$path" "$target/$path"; then
      if [[ -e $etc_tmp/old/$path || -L $etc_tmp/old/$path ]]; then
        mv -T -- "$etc_tmp/old/$path" "$target/$path" || true
      fi
      die "failed to update $target/$path"
    fi
  done
  rm -rf -- "$etc_tmp"
  etc_tmp=
}

publish_atomic_deployment() {
  local previous
  previous=$(readlink -- "$managed" 2>/dev/null || true)
  etc_tmp=$(mktemp -d /etc/nixos/.nixsync-stage.XXXXXX)
  ln -s -- "$prepared" "$etc_tmp/managed"
  mv -Tf -- "$etc_tmp/managed" "$managed"
  if [[ ${previous%/*} == "$snapshots" && ${previous##*/} == deployment.* &&
        $previous != "$prepared" && -d $previous && ! -L $previous ]]; then
    rm -rf -- "$previous"
  fi
}

resolve_nixpkgs() {
  nixpkgs=$(realpath -e -- "$nixpkgs_path") || die "Nixpkgs is unavailable at $nixpkgs_path"
  [[ -f $nixpkgs/nixos/default.nix ]] || die "invalid Nixpkgs tree: $nixpkgs"
}

case ${1:-} in
  rebuild)
    [[ $# == 2 ]] || die "usage: nixsync-rebuild {build|dry-build|test|switch|boot|rollback}"
    cd -- "$stage"
    case $2 in
      rollback) nixos-rebuild switch --rollback --no-flake --no-reexec; exit ;;
      build|dry-build|test|switch|boot) ;;
      *) die "usage: nixsync-rebuild {build|dry-build|test|switch|boot|rollback}" ;;
    esac
    revision=
    if ! "$atomic_layout" && [[ -f $marker ]]; then read -r revision < "$marker"; fi
    stage_config "$revision"
    resolve_nixpkgs
    nixos-rebuild "$2" --no-flake --no-reexec -I "nixpkgs=$nixpkgs" -I "nixos-config=$stage/configuration.nix"
    ;;
  upgrade)
    [[ $# == 1 ]] || die "usage: nixsync-upgrade"
    before=$(readlink -e /run/current-system || true)
    printf 'Updating root Nix channels...\n'
    (
      umask 022
      HOME=/root nix-channel --update
    )
    revision=
    if ! "$atomic_layout" && [[ -f $marker ]]; then read -r revision < "$marker"; fi
    stage_config "$revision"
    resolve_nixpkgs
    cd -- "$stage"
    printf 'Building system with %s\n' "$nixpkgs"
    nixos-rebuild build --no-flake --no-reexec -I "nixpkgs=$nixpkgs" -I "nixos-config=$stage/configuration.nix"
    after=$(readlink -e -- result)
    if [[ -n $before && $before != "$after" ]]; then
      printf '\nPackage changes:\n'
      nix store diff-closures "$before" "$after" || true
      printf '\n'
    fi
    printf 'Activating new system generation...\n'
    nixos-rebuild switch --no-flake --no-reexec --store-path "$after"
    ;;
  sync)
    [[ $# == 1 || ( $# == 2 && $2 == --retry ) ]] || die "usage: nixsync [--retry]"
    git check-ref-format "refs/heads/$branch" || die "invalid Git branch: $branch"
    if [[ ! -e $checkout ]]; then
      git init --template= --initial-branch=nixsync -- "$checkout"
    fi
    [[ -d $checkout/.git ]] || die "managed checkout is missing its Git directory"
    [[ $(g symbolic-ref HEAD) == "$local_ref" ]] || die "managed checkout is on an unexpected branch"
    dirty=$(g status --porcelain=v1 --untracked-files=all --ignored)
    [[ -z $dirty ]] || die "managed checkout has local changes; inspect $checkout"

    # Supply the token only through Git's credential protocol, never in a URL.
    auth=(-c credential.helper=)
    if "$use_token"; then
      [[ -s ${CREDENTIALS_DIRECTORY:?}/git-token ]] || die "Git token is missing or empty"
      # Git expands the credential helper when it invokes the shell.
      # shellcheck disable=SC2016
      credential_helper='!f() {
        if [ "$1" = get ]; then
          printf "password=%s\n" "$(cat "$CREDENTIALS_DIRECTORY/git-token")"
        fi
      }; f'
      auth+=(-c "credential.$repository.username=$username"
        -c "credential.$repository.helper=$credential_helper")
    fi
    printf 'Checking %s (%s)\n' "$repository" "$branch"
    timeout 90s git -c core.hooksPath=/dev/null -C "$checkout" \
      "${auth[@]}" \
      -c http.sslVerify=true -c http.followRedirects=false fetch \
      --no-tags --no-recurse-submodules --refmap= -- "$repository" "refs/heads/$branch" \
      || die "Git fetch failed; will retry on the next check"

    upstream=$(g rev-parse --verify "FETCH_HEAD^{commit}")
    if current=$(g rev-parse --verify HEAD 2>/dev/null); then
      g merge-base --is-ancestor "$current" "$upstream" \
        || die "Git branch moved backwards or diverged; resolve the history manually"
    fi
    g merge --ff-only -- "$upstream"

    if [[ -f $marker && $(cat -- "$marker") == "$upstream" ]] &&
        { ! "$atomic_layout" || [[ -L $managed && -f $managed/.revision &&
          $(cat -- "$managed/.revision") == "$upstream" ]]; }; then
      printf 'Already deployed %s\n' "$upstream"
      exit
    fi

    if [[ ${2:-} != --retry && -f $failed_marker ]]; then
      read -r failed_commit _ < "$failed_marker"
      if [[ $failed_commit == "$upstream" ]]; then
        printf 'Skipping %s after a failed activation; run nixsync --retry to try again\n' "$upstream"
        exit
      fi
    fi

    printf 'Building %s\n' "$upstream"
    stage_config "$upstream"
    resolve_nixpkgs
    cd -- "$stage"
    nixos-rebuild build --no-flake --no-reexec -I "nixpkgs=$nixpkgs" -I "nixos-config=$stage/configuration.nix"
    printf 'Activating %s\n' "$upstream"
    candidate=$(readlink -e -- result)
    if nixos-rebuild switch --no-flake --no-reexec --store-path "$candidate"; then
      :
    else
      activation_status=$?
      install -d -m 0755 -- "$status_dir"
      pending=$(mktemp "$status_dir/.last-failed-activation.XXXXXX")
      printf '%s %s %s\n' "$upstream" "$activation_status" "$(date -u +%FT%T.%NZ)" > "$pending"
      chmod 0644 -- "$pending"
      mv -fT -- "$pending" "$failed_marker"
      printf 'Activation of %s failed (exit %s); inspect the live system before retrying\n' "$upstream" "$activation_status" >&2
      exit "$activation_status"
    fi

    printf 'Updating /etc/nixos shared files to %s\n' "$upstream"
    if "$atomic_layout"; then
      publish_atomic_deployment
    else
      sync_etc_nixos
    fi

    pending=$(mktemp "$state/.last-deployed.XXXXXX")
    printf '%s\n' "$upstream" > "$pending"
    mv -fT -- "$pending" "$marker"
    rm -f -- "$failed_marker"
    printf 'Successfully deployed %s\n' "$upstream"
    ;;
  *) die "expected sync, status, rebuild or upgrade" ;;
esac
