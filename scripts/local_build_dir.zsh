# Keep generated .app bundles out of Spotlight while preserving the public paths.
# Existing build trees are reused in place. Only create links for new directories.
dysprosium_local_build_dir() {
  local name="$1" public_dir="$ROOT_DIR/$1" storage="$ROOT_DIR/Build.noindex/$1"
  if [[ -L "$public_dir" && ! -e "$public_dir" && "$(readlink "$public_dir")" == "Build.noindex/$name" ]]; then
    # Recreate the backing directory after a manual cache removal.
    mkdir -p "$storage" || return 1
  elif [[ ! -e "$public_dir" && ! -L "$public_dir" ]]; then
    mkdir -p "$storage" || return 1
    ln -sh "Build.noindex/$name" "$public_dir" || return 1
  fi
  if [[ ! -d "$public_dir" ]]; then
    print -u2 -- "Expected a build directory at $public_dir"
    return 1
  fi
  print -r -- "${public_dir:A}"
}
