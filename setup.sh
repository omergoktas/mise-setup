#!/bin/sh
# mise-setup, https://github.com/omergoktas/mise-setup
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Ömer Göktaş

# Installs mise on macOS or Linux and makes the shell load it.
#
#   curl -fsSL https://raw.githubusercontent.com/omergoktas/mise-setup/main/setup.sh | sh
#
# It downloads mise's plain binary from the release on GitHub, checks it
# against that release's SHASUMS256.txt, and puts it in ~/.local/bin/mise.
# Then it adds mise's lines to zsh's startup files on macOS and to bash's on
# Linux. It needs only curl, sha256sum or shasum, grep, sed and coreutils, so
# it runs in a bare Rocky Linux container too. Running it again changes
# nothing that is already in place.
#
# Environment variables:
#   MISE_VERSION       install this release, such as 2026.11.10 or v2026.11.10,
#                      instead of the newest one
#   MISE_INSTALL_PATH  path of the mise program (default: ~/.local/bin/mise)
#   MISE_SETUP_PROJECT a GitHub repository, owner/name, optionally with
#                      @branch or @commit, to download into the current folder,
#                      which must be empty, and to run `mise bootstrap` in
#   GITHUB_TOKEN       a token for a private MISE_SETUP_PROJECT

set -eu

say() {
  printf 'mise-setup: %s\n' "$*"
}

fail() {
  printf 'mise-setup: error: %s\n' "$*" >&2
  exit 1
}

get_os() {
  os="$(uname -s)"
  if [ "$os" = Darwin ]; then
    echo "macos"
  elif [ "$os" = Linux ]; then
    echo "linux"
  else
    fail "unsupported system: $os (this script is for macOS and Linux; use setup.ps1 on Windows)"
  fi
}

# Also tells musl from glibc on Linux.
get_arch() {
  musl=""
  if type ldd >/dev/null 2>&1; then
    if [ "${MISE_INSTALL_MUSL-}" = "1" ] || [ "${MISE_INSTALL_MUSL-}" = "true" ]; then
      musl="-musl"
    elif [ "$(uname -o 2>/dev/null)" = "Android" ]; then
      # Android (Termux) always uses musl.
      musl="-musl"
    elif ldd /bin/ls 2>/dev/null | grep -q 'musl'; then
      musl="-musl"
    fi
  fi
  arch="$(uname -m)"
  if [ "$arch" = x86_64 ]; then
    echo "x64$musl"
  elif [ "$arch" = aarch64 ] || [ "$arch" = arm64 ]; then
    echo "arm64$musl"
  elif [ "$arch" = armv7l ]; then
    echo "armv7$musl"
  else
    fail "unsupported architecture: $arch (mise publishes no program for it)"
  fi
}

shasum_cmd() {
  if command -v shasum >/dev/null 2>&1; then
    echo "shasum -a 256"
  elif command -v sha256sum >/dev/null 2>&1; then
    echo "sha256sum"
  else
    fail "installing mise needs shasum or sha256sum, and neither is installed"
  fi
}

# Succeeds when $1 looks like a release version, such as 2026.11.10.
is_version() {
  case "$1" in
  '' | *[!0-9.]* | .* | *. | *..*) return 1 ;;
  *.*.*.*) return 1 ;;
  *.*.*) return 0 ;;
  *) return 1 ;;
  esac
}

# Succeeds when version $1 is newer than version $2; both are checked with
# is_version() first.
version_newer() {
  old_ifs=$IFS
  IFS=.
  # shellcheck disable=SC2086
  set -- $1 $2
  IFS=$old_ifs
  [ "$1" -ne "$4" ] && { [ "$1" -gt "$4" ]; return; }
  [ "$2" -ne "$5" ] && { [ "$2" -gt "$5" ]; return; }
  [ "$3" -gt "$6" ]
}

# Prints the version to install: MISE_VERSION without its leading "v", or
# else the newest release, read from where GitHub's "latest" page redirects.
# The newest release is GitHub's newest.
resolve_version() {
  if [ -n "${MISE_VERSION:-}" ]; then
    version="${MISE_VERSION#v}"
  else
    url="$(curl -fsSLI -o /dev/null -w '%{url_effective}' https://github.com/jdx/mise/releases/latest)" ||
      fail "could not find mise's newest release on GitHub"
    version="${url##*/tag/v}"
  fi
  is_version "$version" || fail "not a mise version: $version"
  echo "$version"
}

installed_version() {
  if [ -x "$1" ]; then
    v="$("$1" version 2>/dev/null | head -n 1 | cut -d ' ' -f 1)" || v=""
    v="${v#v}"
    echo "${v%-DEBUG}"
  fi
}

# Prints the SHA-256 checksum listed for file $2 in SHASUMS256.txt file $1, or
# nothing when it lists none.
listed_checksum() {
  while read -r sum name || [ -n "$sum" ]; do
    name="${name#\*}"
    if [ "$name" != "$2" ] && [ "$name" != "./$2" ]; then
      continue
    fi
    case "$sum" in
    *[!0-9a-f]*) continue ;;
    esac
    if [ "${#sum}" -eq 64 ]; then
      echo "$sum"
      return 0
    fi
  done <"$1"
  return 0
}

# Installs mise's plain binary, not an archive, so no tar, gzip or zstd is
# needed.
install_mise() {
  version="$(resolve_version)"
  os="$(get_os)"
  arch="$(get_arch)"

  if [ -d "$install_path" ]; then
    fail "MISE_INSTALL_PATH '$install_path' is a folder; set it to a file path, such as '$install_path/mise'"
  fi

  existing="$(installed_version "$install_path")"
  if [ -n "$existing" ] && [ "$existing" = "$version" ]; then
    say "mise $version is already installed in $install_path"
    return 0
  fi
  if [ -z "${MISE_VERSION:-}" ] && is_version "$existing" && version_newer "$existing" "$version"; then
    say "mise $existing in $install_path is newer than $version, keeping it"
    return 0
  fi

  asset="mise-v${version}-${os}-${arch}"
  base="https://github.com/jdx/mise/releases/download/v${version}"
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' EXIT

  say "downloading $asset"
  curl -fsSL -o "$work/SHASUMS256.txt" "$base/SHASUMS256.txt" ||
    fail "could not download the checksums of mise $version"
  expected="$(listed_checksum "$work/SHASUMS256.txt" "$asset")"
  [ -n "$expected" ] || fail "mise $version lists no checksum for $asset, refusing to install it unchecked"
  curl -fsSL -o "$work/mise" "$base/$asset" || fail "could not download $base/$asset"

  actual="$($(shasum_cmd) "$work/mise")"
  actual="${actual%% *}"
  [ "$actual" = "$expected" ] || fail "checksum mismatch for $asset: expected $expected, got $actual"

  chmod 755 "$work/mise"
  mkdir -p "$(dirname "$install_path")"
  mv -f "$work/mise" "$install_path"
  rm -rf "$work"
  trap - EXIT
  say "installed mise $version in $install_path"
}

# Prints path $1 with $HOME written as ~, for messages.
show() {
  case "$1" in
  "$HOME"/*) echo "~/${1#"$HOME"/}" ;;
  *) echo "$1" ;;
  esac
}

# Adds line $2 to file $1 unless the file has it already as a whole line. The
# line goes in on a line of its own, even when the file lacks a final newline.
add_line() {
  if grep -qxF -- "$2" "$1" 2>/dev/null; then
    say "$(show "$1") has: $2"
    return 0
  fi
  {
    if [ -s "$1" ] && [ -n "$(tail -c 1 "$1")" ]; then printf '\n'; fi
    printf '%s\n' "$2"
  } >>"$1"
  say "added to $(show "$1"): $2"
}

# Prints the mise program as the shell lines name it: ~/.local/bin/mise in
# the default place, else the path itself, in single quotes when it holds
# anything but letters, digits and ./_-.
mise_word() {
  if [ "$install_path" = "$HOME/.local/bin/mise" ] && [ "$1" = tilde ]; then
    echo '~/.local/bin/mise'
    return 0
  fi
  case "$install_path" in
  *[!A-Za-z0-9./_-]*) printf "'%s'\n" "$(printf '%s' "$install_path" | sed "s/'/'\\\\''/g")" ;;
  *) echo "$install_path" ;;
  esac
}

data_line='export MISE_DATA_DIR="$HOME/.local/share/mise"'
cache_line='export MISE_CACHE_DIR="$HOME/.cache/mise"'

# macOS: mise's own line in ~/.zshrc, as https://mise.run/zsh writes it, the
# two folder variables in ~/.zshenv, which every zsh reads first, and the
# shims line in ~/.zprofile, which programs started from the Dock read.
setup_zsh() {
  zshrc="${ZDOTDIR-$HOME}/.zshrc"
  if grep -qF -e '# added by https://mise.run/zsh' -e '# added by https://github.com/omergoktas/mise-setup' "$zshrc" 2>/dev/null; then
    say "$(show "$zshrc") has mise's activation"
  else
    # As https://mise.run/zsh does: an empty line, then the activation.
    line="eval \"\$($(mise_word absolute) activate zsh)\" # added by https://github.com/omergoktas/mise-setup"
    printf '\n%s\n' "$line" >>"$zshrc"
    say "added to $(show "$zshrc"): $line"
  fi
  add_line "$HOME/.zshenv" "$data_line"
  add_line "$HOME/.zshenv" "$cache_line"
  add_line "$HOME/.zprofile" "eval \"\$($(mise_word tilde) activate zsh --shims)\""
}

# Linux: the activation at the end of ~/.bashrc, for interactive shells
# alone, and the two folder variables and the shims line in the profile file
# a login bash reads, the first of ~/.bash_profile, ~/.bash_login and
# ~/.profile that exists; when none does, a new ~/.bash_profile that also
# loads ~/.bashrc.
setup_bash() {
  mise="$(mise_word tilde)"
  add_line "$HOME/.bashrc" "if [[ \$- == *i* ]]; then eval \"\$($mise activate bash)\"; fi"
  shims_line="eval \"\$($mise activate bash --shims)\""
  profile=""
  for p in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
    if [ -f "$p" ]; then
      profile="$p"
      break
    fi
  done
  if [ -z "$profile" ]; then
    printf '%s\n' "$data_line" "$cache_line" "$shims_line" '[ -f ~/.bashrc ] && . ~/.bashrc' >"$HOME/.bash_profile"
    say "created ~/.bash_profile with the folder variables, the shims line and a line that loads ~/.bashrc"
  else
    add_line "$profile" "$data_line"
    add_line "$profile" "$cache_line"
    add_line "$profile" "$shims_line"
  fi
}

# Downloads the project MISE_SETUP_PROJECT names, owner/name with an optional
# @branch or @commit, into the current folder, which must be empty, and runs
# `mise bootstrap` there. mise downloads and unpacks GitHub's archive of it
# itself, as a tool of its http backend, with GITHUB_TOKEN for a private
# repository, so no git or tar is needed. It does so in throwaway folders, so
# nothing of it stays among mise's tools and a later run downloads it anew.
fetch_project() {
  repo="${MISE_SETUP_PROJECT%%@*}"
  ref=""
  case "$MISE_SETUP_PROJECT" in *@*) ref="${MISE_SETUP_PROJECT#*@}" ;; esac
  case "$repo" in
    */*) ;;
    *) fail "MISE_SETUP_PROJECT must be owner/name, optionally with @branch or @commit: $MISE_SETUP_PROJECT" ;;
  esac
  [ -z "$(ls -A .)" ] || fail "$(pwd) is not empty; run this in an empty folder to download $repo into it"
  url="https://api.github.com/repos/$repo/tarball${ref:+/$ref}"
  tool="http:mise-setup-project[url=$url,format=tar.gz]@$(printf '%s' "${ref:-default}" | tr '/' '-')"
  tmp="$(mktemp -d)"
  say "downloading $repo${ref:+ at $ref} into $(pwd)"
  MISE_DATA_DIR="$tmp/data" MISE_CACHE_DIR="$tmp/cache" MISE_STATE_DIR="$tmp/state" "$install_path" install -q "$tool" ||
    fail "could not download $repo; for a private repository, set GITHUB_TOKEN"
  cp -R "$(MISE_DATA_DIR="$tmp/data" "$install_path" where "$tool")/." .
  rm -rf "$tmp"
  say "running mise bootstrap in $(pwd)"
  MISE_TRUSTED_CONFIG_PATHS="$(pwd)" "$install_path" bootstrap --yes
}

[ -n "${HOME:-}" ] || fail "HOME is not set"
install_path="${MISE_INSTALL_PATH:-$HOME/.local/bin/mise}"
install_mise
if [ ! -d "$HOME" ]; then
  say "skipped the shell's startup files: $HOME is not a folder"
elif [ "$(get_os)" = macos ]; then
  setup_zsh
else
  setup_bash
fi
[ -z "${MISE_SETUP_PROJECT:-}" ] || fetch_project
say "done; open a new terminal to use mise"
