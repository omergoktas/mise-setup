#!/bin/sh
# mise-setup, https://github.com/omergoktas/mise-setup
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Ömer Göktaş

# Installs mise on macOS and Linux and makes the shell load it. On Windows, in
# Git Bash, it hands the whole job to setup.ps1, with the same environment
# variables, so the two scripts never set Windows up apart.
#
#   curl -fsSL https://raw.githubusercontent.com/omergoktas/mise-setup/master/setup.sh | sh
#
# It downloads mise from its release on GitHub, as the .tar.gz where tar and
# gzip are there to unpack it and as the plain binary elsewhere, checks it
# against that release's SHASUMS256.txt, and puts it in ~/.local/bin/mise,
# with data in ~/.local/share/mise, cache in ~/.cache/mise and shims in
# ~/.local/share/mise/bin (fixed locations; MISE_INSTALL_PATH is not used).
# Then it adds mise's lines to bash's startup files, and on macOS to zsh's
# too. It needs only curl, sha256sum or shasum, grep and coreutils, so it
# runs in a bare Rocky Linux container too. Running it again changes nothing
# that is already in place.
#
# Environment variables:
#   MISE_VERSION       install this release, such as 2026.11.10 or v2026.11.10,
#                      instead of the newest one that is old enough
#   MISE_SETUP_MINIMUM_RELEASE_AGE
#                      how old the newest release must be to be installed,
#                      instead of MISE_VERSION, as a whole number with s, m,
#                      h, d or w, such as 24h, the default
#   MISE_SETUP_CONFIG  a repository on github.com, owner/name or
#                      https://github.com/owner/name, optionally with @ and a
#                      branch, tag or commit, to install into ~/.config/mise
#                      (which must be absent or empty), run `mise bootstrap`
#                      for, and replace with a git checkout if git is available
#   MISE_SETUP_PROJECT a repository on github.com, written the same way, to
#                      download into the current folder (which must be empty)
#                      and run `mise bootstrap` for that project alone
#   GITHUB_TOKEN       a token for a private MISE_SETUP_CONFIG or
#                      MISE_SETUP_PROJECT

set -eu

say() {
  printf 'mise-setup: %s\n' "$*"
}

fail() {
  printf 'mise-setup: error: %s\n' "$*" >&2
  exit 1
}

trim() {
  t="$1"
  while :; do
    case "$t" in
    [[:space:]]*) t="${t#?}" ;;
    *[[:space:]]) t="${t%?}" ;;
    *) break ;;
    esac
  done
  printf '%s' "$t"
}

# The name of option $1 as its user set it: an input of mise-setup's GitHub
# action, or an environment variable.
option() {
  if [ "$in_action" = true ]; then
    case "$1" in
    MISE_VERSION) echo version ;;
    MISE_SETUP_MINIMUM_RELEASE_AGE) echo minimum-release-age ;;
    MISE_SETUP_CONFIG) echo config ;;
    MISE_SETUP_PROJECT) echo project ;;
    GITHUB_TOKEN) echo github-token ;;
    esac
  else
    echo "$1"
  fi
}

get_os() {
  os="$(uname -s)"
  case "$os" in
  Darwin) echo "macos" ;;
  Linux) echo "linux" ;;
  MINGW* | MSYS* | CYGWIN*) echo "windows" ;;
  *) fail "unsupported system: $os (this script is for macOS, Linux and Git Bash on Windows)" ;;
  esac
}

# Also tells musl from glibc on Linux.
get_arch() {
  musl=""
  if type ldd >/dev/null 2>&1 && ldd /bin/ls 2>/dev/null | grep -q musl; then
    musl="-musl"
  fi
  arch="$(uname -m)"
  # A shell that runs through Rosetta on a Mac with Apple's own processor
  # reports x86_64, and then mise's ARM64 program is the one that runs
  # natively. macOS on an Intel processor has no hw.optional.arm64.
  if [ "$arch" = x86_64 ] && [ "$(uname -s)" = Darwin ] &&
    [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ]; then
    arch=arm64
  fi
  case "$arch" in
  x86_64) echo "x64$musl" ;;
  aarch64 | arm64) echo "arm64$musl" ;;
  *) fail "unsupported architecture: $arch (mise-setup supports AMD64 and ARM64)" ;;
  esac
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

# Runs curl with the arguments given and tries again up to three more times
# after any error, 1, 2 and 4 seconds apart, since GitHub now and then answers
# with a passing error, such as status 618. A connection that takes longer
# than 30 seconds to open, and a transfer that receives nothing for 30
# seconds, count as such an error, so a stalled one is tried again instead of
# holding the setup up. A curl older than 7.71 lacks --retry-all-errors, and
# its --retry covers network errors, timeouts and statuses 408, 429 and 5xx
# alone.
fetch() {
  if curl --retry-all-errors --version >/dev/null 2>&1; then
    curl --connect-timeout 30 --speed-limit 1 --speed-time 30 --retry 3 --retry-all-errors "$@"
  else
    curl --connect-timeout 30 --speed-limit 1 --speed-time 30 --retry 3 "$@"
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

# Prints the number of seconds that age $1 stands for: a whole number
# followed by s, m, h, d or w, such as 24h, as mise's own install script
# reads it.
age_seconds() {
  number="${1%?}"
  case "$number" in '' | *[!0-9]*) return 1 ;; esac
  # Shell arithmetic reads a number with a leading 0 as octal.
  while :; do
    case "$number" in
    0?*) number="${number#0}" ;;
    *) break ;;
    esac
  done
  case "$1" in
  *s) echo "$number" ;;
  *m) echo $((number * 60)) ;;
  *h) echo $((number * 3600)) ;;
  *d) echo $((number * 86400)) ;;
  *w) echo $((number * 604800)) ;;
  *) return 1 ;;
  esac
}

# Prints the version to install: MISE_VERSION without its leading "v", or
# else the newest release that came out at least the minimum release age ago,
# 24 hours by default, as mise's own install script picks it, so a release
# that turns out broken in its first day never reaches a new machine. mise's
# site lists every release with the time it came out, one line of
# "v<version><tab><Unix time>" each, in releases.tsv.
resolve_version() {
  if [ -n "${MISE_VERSION:-}" ]; then
    version="${MISE_VERSION#v}"
    is_version "$version" || fail "not a mise version: $version"
    echo "$version"
    return 0
  fi
  age="${MISE_SETUP_MINIMUM_RELEASE_AGE:-24h}"
  seconds="$(age_seconds "$age")" ||
    fail "not a minimum release age: $age (write a whole number with s, m, h, d or w, such as 24h)"
  cutoff=$(($(date +%s) - seconds))
  # A file, since curl clears a file's partial data before it tries again.
  fetch -fsSL -o "$work/releases.tsv" https://mise.jdx.dev/releases.tsv ||
    fail "could not download mise's list of releases, https://mise.jdx.dev/releases.tsv"
  newest=""
  while read -r tag time || [ -n "$tag" ]; do
    [ -n "$tag" ] || continue
    version="${tag#v}"
    if [ "$version" = "$tag" ] || ! is_version "$version"; then
      fail "mise's list of releases holds a line that names no version: $tag"
    fi
    case "$time" in '' | *[!0-9]*) fail "mise's list of releases gives no time for $tag" ;; esac
    if [ "$time" -le "$cutoff" ] && { [ -z "$newest" ] || version_newer "$version" "$newest"; }; then
      newest="$version"
    fi
  done <"$work/releases.tsv"
  [ -n "$newest" ] || fail "no mise release is $age old yet; set $(option MISE_VERSION), or a shorter $(option MISE_SETUP_MINIMUM_RELEASE_AGE)"
  say "mise $newest is the newest release that is at least $age old" >&2
  echo "$newest"
}

installed_version() {
  if [ -x "$1" ]; then
    v="$("$1" version 2>/dev/null | head -n 1 | cut -d ' ' -f 1)" || v=""
    echo "${v#v}"
  fi
}

# Prints the SHA-256 checksum listed for file $2 in SHASUMS256.txt file $1, or
# nothing when it lists none.
listed_checksum() {
  while read -r sum name || [ -n "$sum" ]; do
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

# Installs mise from its .tar.gz, a third of the plain binary's size, where
# tar and gzip are there to unpack it, as on macOS and in every common Linux
# image, and from the plain binary elsewhere. mise's .tar.zst is smaller still,
# but its zstd is missing from most Linux images.
install_mise() {
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' EXIT
  version="$(resolve_version)"
  os="$(get_os)"
  arch="$(get_arch)"

  existing="$(installed_version "$install_path")"
  if [ -n "$existing" ] && [ "$existing" = "$version" ]; then
    say "mise $version is already installed in $install_path"
    rm -rf "$work"
    trap - EXIT
    return 0
  fi
  if [ -z "${MISE_VERSION:-}" ] && is_version "$existing" && version_newer "$existing" "$version"; then
    say "mise $existing in $install_path is newer than $version, keeping it"
    rm -rf "$work"
    trap - EXIT
    return 0
  fi

  asset="mise-v${version}-${os}-${arch}"
  if command -v tar >/dev/null 2>&1 && command -v gzip >/dev/null 2>&1; then
    asset="$asset.tar.gz"
  fi
  base="https://github.com/jdx/mise/releases/download/v${version}"

  say "downloading $asset"
  fetch -fsSL -o "$work/SHASUMS256.txt" "$base/SHASUMS256.txt" ||
    fail "could not download the checksums of mise $version"
  expected="$(listed_checksum "$work/SHASUMS256.txt" "$asset")"
  [ -n "$expected" ] || fail "mise $version lists no checksum for $asset, refusing to install it unchecked"
  fetch -fsSL -o "$work/download" "$base/$asset" || fail "could not download $base/$asset"

  actual="$($(shasum_cmd) "$work/download")"
  actual="${actual%% *}"
  [ "$actual" = "$expected" ] || fail "checksum mismatch for $asset: expected $expected, got $actual"

  program="$work/download"
  case "$asset" in
  *.tar.gz)
    # The archive holds mise/bin/mise. As root, as in a container, tar would
    # give its files the owner of the machine that packed them.
    mkdir "$work/unpacked"
    tar --no-same-owner -xzf "$work/download" -C "$work/unpacked" ||
      fail "could not unpack $asset"
    program="$work/unpacked/mise/bin/mise"
    [ -f "$program" ] || fail "$asset holds no mise/bin/mise"
    ;;
  esac

  mkdir -p "$(dirname "$install_path")"
  chmod 755 "$program"
  mv -f "$program" "$install_path"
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

nl='
'

# Succeeds when file $1 holds block $2, a few lines of text, whole and in a
# row. A block counts as one unit, since the blocks below share lines.
has_block() {
  [ -f "$1" ] || return 1
  case "$nl$(cat "$1")$nl" in
  *"$nl$2$nl"*) return 0 ;;
  esac
  return 1
}

# Adds block $2 at the end of file $1, after an empty line, unless the file
# holds it already; $3 names the block in messages.
add_block() {
  if has_block "$1" "$2"; then
    say "$(show "$1") has $3"
    return 0
  fi
  {
    if [ -s "$1" ]; then
      # Ends the file's last line, then leaves an empty line before the block.
      [ -z "$(tail -c 1 "$1")" ] || printf '\n'
      [ -z "$(tail -n 1 "$1")" ] || printf '\n'
    fi
    printf '%s\n' "$2"
  } >>"$1"
  say "added $3 to $(show "$1")"
}

# Puts block $2 at the top of file $1, with an empty line after it, unless the
# file holds it already; $3 names the block in messages. The file is rewritten
# in place, so it keeps its permissions and stays a link when it is one.
prepend_block() {
  if has_block "$1" "$2"; then
    say "$(show "$1") has $3"
    return 0
  fi
  if [ -s "$1" ]; then
    rest="$(cat "$1")"
    printf '%s\n\n%s\n' "$2" "$rest" >"$1"
  else
    printf '%s\n' "$2" >"$1"
  fi
  say "added $3 at the top of $(show "$1")"
}

# The text this script writes into the shells' startup files. The rule behind
# it: a shell a person types into, interactive with a terminal on its
# standard input, gets mise's activation, which puts the folders of the
# versions the current folder names on PATH, follows every cd, and keeps
# mise's shims behind them; every other shell gets mise's shims alone, which
# start mise at every call, about 23 ms on an ARM64 Linux machine, and run the
# version that the folder of each call names. So a program that reads the
# environment through a shell with no terminal, as VS Code does with
# `$SHELL -i -l -c`, runs each project's own versions. Each block starts with a
# comment that says what it is for.
#
# The three folder variables keep a value set before, such as one of a test,
# and otherwise put mise's tools in ~/.local/share/mise, its cache in
# ~/.cache/mise and its shims in ~/.local/share/mise/bin on every system. mise
# names its shims folder shims; bin matches the standard executable folder name
# expected by tools that look for sibling binaries beside a shim on PATH. A
# shims_dir setting of mise's loses to the variable.
make_blocks() {
  mise='~/.local/bin/mise'
  bash_activate="eval \"\$($mise activate bash)\""
  bash_shims="eval \"\$($mise activate bash --shims)\""
  zsh_activate="eval \"\$($mise activate zsh)\""
  zsh_shims="eval \"\$($mise activate zsh --shims)\""

  vars_block='# mise: the folders of its tools, its cache and its shims
export MISE_DATA_DIR="${MISE_DATA_DIR:-$HOME/.local/share/mise}"
export MISE_CACHE_DIR="${MISE_CACHE_DIR:-$HOME/.cache/mise}"
export MISE_SHIMS_DIR="${MISE_SHIMS_DIR:-$MISE_DATA_DIR/bin}"'

  # The end of the profile file, which sh reads too where it is ~/.profile,
  # so it is plain POSIX shell.
  profile_block="# mise: a terminal gets mise's activation; every other shell, such as one an
# app or an IDE starts, gets mise's shims, in front of the lines above.
"'if [ -t 0 ] && case $-:${BASH_VERSION-} in *i*:?*) true ;; *) false ;; esac; then
  '"$bash_activate
else
  $bash_shims
fi"

  bashrc_top_block="$vars_block

# mise: a command run over SSH gets mise's activation here, before any line
# below can return early. Every other shell gets mise's shims, so the lines
# below find mise's tools before mise's activation runs.
"'if shopt -q login_shell || [[ $- == *i* ]]; then
  '"$bash_shims
else
  $bash_activate
fi"

  bashrc_bottom_block="# mise: a terminal gets mise's activation here, after the distribution's PATH
# lines, and so does a command run over SSH that got this far, a second time.
# A shell with no terminal, such as one a program starts to read your
# environment, gets the shims again, in front of those lines. The profile sets
# up a login shell.
"'if ! shopt -q login_shell; then
  if [[ $- == *i* && ! -t 0 ]]; then
    '"$bash_shims
  else
    $bash_activate
  fi
fi"

  zprofile_block="# mise: its shims, for every login shell but a terminal
[[ -o interactive && -t 0 ]] || $zsh_shims"

  zshrc_block="# mise, added by https://github.com/omergoktas/mise-setup: a terminal gets
# mise's activation; a shell with no terminal that skipped ~/.zprofile gets
# mise's shims.
if [[ -t 0 ]]; then
  $zsh_activate
elif [[ ! -o login ]]; then
  $zsh_shims
fi"
}

# macOS: the folder variables in ~/.zshenv, which every zsh reads first; mise's
# shims in ~/.zprofile, for a login shell with no terminal, such as the one VS
# Code starts; and in ~/.zshrc mise's activation for a terminal, or the shims
# for a shell with no terminal that read no ~/.zprofile. A program started
# from the Dock reads none of these files, and a command run over SSH reads
# ~/.zshenv alone.
#
# ZDOTDIR moves zsh's files: zsh reads ~/.zshenv first and, when that file
# sets ZDOTDIR, as is usual, .zprofile and .zshrc from that folder. So those
# two follow ZDOTDIR here, as a shell this script runs from has it, and
# .zshenv stays in the home folder. A ZDOTDIR set but empty makes zsh read no
# file of the user's at all, so then the home folder takes them all.
setup_zsh() {
  zdot="${ZDOTDIR:-$HOME}"
  add_block "$HOME/.zshenv" "$vars_block" "mise's folder variables"
  add_block "$zdot/.zprofile" "$zprofile_block" "mise's shims line"
  add_block "$zdot/.zshrc" "$zshrc_block" "mise's activation"
}

# Linux, and macOS beside zsh's files, since a program there may still run
# bash, as Claude Code does: in ~/.bashrc a block at the top and one at the
# end; in the profile file a login bash reads, the first of ~/.bash_profile,
# ~/.bash_login and ~/.profile that exists, the folder variables at the top
# and a block at the end. When none of the three exists, a new ~/.bash_profile
# that also loads ~/.bashrc.
#
# A command run over SSH starts a bash that is neither interactive nor a
# login shell and reads ~/.bashrc alone, where the distribution builds bash
# so, as Debian, Ubuntu, Fedora and Rocky do; Arch's bash reads no file for
# it. The top block of ~/.bashrc activates mise there, before Debian's and
# Ubuntu's ~/.bashrc stop early in a shell that is not interactive, and puts
# the shims on PATH in every other shell, so the rest of ~/.bashrc finds
# mise's tools. The bottom block activates mise in a terminal after the
# distribution's own PATH lines, such as Rocky's, and a login shell gets the
# activation or the shims at the end of the profile file, after the
# distribution's lines there.
setup_bash() {
  prepend_block "$HOME/.bashrc" "$bashrc_top_block" "mise's folder variables and its lines for commands run over SSH"
  add_block "$HOME/.bashrc" "$bashrc_bottom_block" "mise's lines for terminals"
  profile=""
  for p in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
    if [ -f "$p" ]; then
      profile="$p"
      break
    fi
  done
  if [ -z "$profile" ]; then
    printf '%s\n\n%s\n\n%s\n' "$vars_block" '[ -f ~/.bashrc ] && . ~/.bashrc' "$profile_block" >"$HOME/.bash_profile"
    say "created ~/.bash_profile with mise's folder variables, a line that loads ~/.bashrc and mise's lines for login shells"
  else
    prepend_block "$profile" "$vars_block" "mise's folder variables"
    add_block "$profile" "$profile_block" "mise's lines for login shells"
  fi
}

# GitHub Actions starts each step of a job anew and reads no shell's startup
# files, but between steps it reads two files that GITHUB_PATH and GITHUB_ENV
# name: each line of the first goes in front of PATH, and each NAME=value line
# of the second into the environment. So in a GitHub Actions job mise's folder
# and its shims folder, and the three folder variables, also go there, for the
# job's later steps. Anywhere else this does nothing.
setup_github_actions() {
  [ "${GITHUB_ACTIONS:-}" = true ] || return 0
  if [ -n "${GITHUB_PATH:-}" ]; then
    add_line "$GITHUB_PATH" "$(dirname "$install_path")"
    add_line "$GITHUB_PATH" "$MISE_SHIMS_DIR"
  fi
  if [ -n "${GITHUB_ENV:-}" ]; then
    add_line "$GITHUB_ENV" "MISE_DATA_DIR=$MISE_DATA_DIR"
    add_line "$GITHUB_ENV" "MISE_CACHE_DIR=$MISE_CACHE_DIR"
    add_line "$GITHUB_ENV" "MISE_SHIMS_DIR=$MISE_SHIMS_DIR"
  fi
}

# Installs archive $2, a tool of mise's http backend, in throwaway folder $1,
# with token $3 alone, so no other token variable of mise's wins over it, or
# with none when $3 is empty. Locked mode, which a caller may set for the
# bootstrap, would refuse the archive, since no lock file lists it.
archive_install() {
  tool="$2"
  (
    unset GITHUB_TOKEN GH_TOKEN GITHUB_API_TOKEN MISE_GITHUB_TOKEN
    [ -z "$3" ] || export GITHUB_TOKEN="$3"
    MISE_LOCKED=0 MISE_DATA_DIR="$1/data" MISE_CACHE_DIR="$1/cache" MISE_STATE_DIR="$1/state" \
      MISE_SHIMS_DIR="$1/shims" MISE_CONFIG_DIR="$1/config" \
      MISE_GLOBAL_CONFIG_FILE="$1/config/config.toml" MISE_CEILING_PATHS="$1" \
      "$install_path" -C "$1" install -q "$tool"
  )
}

# Parses the repository $2 that option $1 names into parsed_repo and
# parsed_ref, then downloads GitHub's archive into folder $3 using mise's own
# http backend so no git or tar is needed. It runs in throwaway folders (data,
# cache, state, shims, config and ceiling path), so nothing of it stays among
# mise's tools, a later run downloads it anew, and no existing global or parent
# mise.toml can interfere with the download. A throwaway shims folder is among
# them: an install makes the shims folder hold the shims of the data folder's
# tools alone and deletes every other shim, so with the real shims folder,
# which MISE_SHIMS_DIR or a shims_dir setting of mise's names whatever the data
# folder, it would delete every real shim.
download_repo() {
  var_name="$1"
  spec="$2"
  dest="$3"
  usage="$(option "$var_name") must be owner/name or https://github.com/owner/name, optionally with @ and a branch, tag or commit: $spec"
  rest="$spec"
  case "$rest" in
  https://github.com/*) rest="${rest#https://github.com/}" ;;
  *://*) fail "$(option "$var_name") names a repository outside github.com, and mise-setup downloads from github.com alone: $spec" ;;
  esac
  parsed_repo="${rest%%@*}"
  parsed_repo="${parsed_repo%.git}"
  parsed_ref=""
  case "$rest" in
  *@) fail "$usage" ;;
  *@*) parsed_ref="${rest#*@}" ;;
  esac
  case "$parsed_repo" in */*) ;; *) fail "$usage" ;; esac
  case "${parsed_repo%%/*}" in '' | *[!A-Za-z0-9-]*) fail "$usage" ;; esac
  case "${parsed_repo#*/}" in '' | *[!A-Za-z0-9._-]*) fail "$usage" ;; esac
  case "$parsed_ref" in
  *[!A-Za-z0-9._/+@-]*) fail "$(option "$var_name") names a branch, tag or commit with a character that cannot go into a download address: $parsed_ref" ;;
  esac
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  say "downloading $parsed_repo${parsed_ref:+ at $parsed_ref} into $(show "$dest")"
  # With a token, GitHub's API, which serves private repositories too; without
  # one, or when the token cannot read the repository, the website's archive,
  # since the API allows only 60 requests an hour without a token, counted per
  # address, which a shared network or a CI runner uses up quickly.
  if [ -n "${GITHUB_TOKEN:-}" ] && archive_install "$tmp" \
    "http:mise-setup-api[url=https://api.github.com/repos/$parsed_repo/tarball${parsed_ref:+/$parsed_ref},format=tar.gz]@archive" \
    "$GITHUB_TOKEN"; then
    :
  elif { [ -z "${GITHUB_TOKEN:-}" ] || say "the token could not download $parsed_repo; trying GitHub's public archive"; } &&
    archive_install "$tmp" \
      "http:mise-setup-archive[url=https://github.com/$parsed_repo/archive/${parsed_ref:-HEAD}.tar.gz,format=tar.gz]@archive" ""; then
    :
  elif [ -n "${GITHUB_TOKEN:-}" ]; then
    hint="and that the token in $(option GITHUB_TOKEN) can read it"
    [ "$in_action" != true ] || hint="$hint, as the job's own token can with contents: read"
    fail "could not download $parsed_repo${parsed_ref:+ at $parsed_ref}; check that it exists $hint"
  else
    fail "could not download $parsed_repo${parsed_ref:+ at $parsed_ref}; check that it exists, or, for a private repository, set $(option GITHUB_TOKEN) to a token that can read it"
  fi
  source_dir="$(MISE_DATA_DIR="$tmp/data" MISE_SHIMS_DIR="$tmp/shims" \
    MISE_CONFIG_DIR="$tmp/config" MISE_GLOBAL_CONFIG_FILE="$tmp/config/config.toml" \
    MISE_CEILING_PATHS="$tmp" "$install_path" -C "$tmp" where "$tool")" ||
    fail "mise did not say where it put $parsed_repo"
  cp -R "$source_dir/." "$dest"
  rm -rf "$tmp"
  trap - EXIT
}

# Runs git through mise's global config environment (so a git installed by
# global bootstrap is found before any system git) with GITHUB_TOKEN supplied
# in memory via a credential helper when set, never written into .git/config.
# The helper reads the token from the environment and holds no double quote,
# as setup.ps1's must, which Windows PowerShell 5.1 would break.
run_config_git() {
  config_dir="$1"
  run_dir="$2"
  shift 2
  if [ -n "${GITHUB_TOKEN:-}" ]; then
    (
      unset MISE_GLOBAL_CONFIG_FILE
      GIT_TERMINAL_PROMPT=0 MISE_CONFIG_DIR="$config_dir" MISE_CEILING_PATHS="$run_dir" \
        "$install_path" -C "$run_dir" exec -- git \
        -c credential.helper= \
        -c 'credential.https://github.com.helper=!f() { test $1 = get && echo username=x-access-token && echo password=$GITHUB_TOKEN; }; f' \
        "$@"
    )
  else
    (
      unset MISE_GLOBAL_CONFIG_FILE
      GIT_TERMINAL_PROMPT=0 MISE_CONFIG_DIR="$config_dir" MISE_CEILING_PATHS="$run_dir" \
        "$install_path" -C "$run_dir" exec -- git "$@"
    )
  fi
}

# Succeeds when a usable git is available in mise's global environment, skipping
# macOS's /usr/bin/git stub when Xcode Command Line Tools are not installed.
has_config_git() {
  config_dir="$1"
  run_dir="$2"
  git_bin="$(
    unset MISE_GLOBAL_CONFIG_FILE
    MISE_CONFIG_DIR="$config_dir" MISE_CEILING_PATHS="$run_dir" \
      "$install_path" -C "$run_dir" exec -- sh -c 'command -v git' 2>/dev/null || true
  )"
  [ -n "$git_bin" ] || return 1
  if [ "$(get_os)" = macos ] && [ "$git_bin" = "/usr/bin/git" ] && ! xcode-select -p >/dev/null 2>&1; then
    return 1
  fi
  (
    unset MISE_GLOBAL_CONFIG_FILE
    MISE_CONFIG_DIR="$config_dir" MISE_CEILING_PATHS="$run_dir" \
      "$install_path" -C "$run_dir" exec -- git --version >/dev/null 2>&1
  )
}

# Installs the global mise config MISE_SETUP_CONFIG names into ~/.config/mise,
# runs `mise bootstrap` for that global config alone, and replaces it with a
# real git checkout when git is available (from the bootstrapped config or the
# system).
fetch_config() {
  config_dir="$HOME/.config/mise"
  if [ -e "$config_dir" ] && [ ! -d "$config_dir" ]; then
    fail "$(show "$config_dir") exists and is not a folder"
  fi
  if [ -d "$config_dir" ] && [ -n "$(ls -A "$config_dir")" ]; then
    fail "$(show "$config_dir") already exists and is not empty; remove it first to set up $MISE_SETUP_CONFIG there"
  fi
  mkdir -p "$config_dir"
  download_repo MISE_SETUP_CONFIG "$MISE_SETUP_CONFIG" "$config_dir"

  work="$(mktemp -d)"
  trap 'rm -rf "$work"' EXIT
  mkdir -p "$work/run"
  say "running mise bootstrap for $(show "$config_dir")"
  (
    unset MISE_GLOBAL_CONFIG_FILE
    MISE_CONFIG_DIR="$config_dir" MISE_CEILING_PATHS="$work/run" \
      "$install_path" -C "$work/run" bootstrap --yes
  ) || fail "mise bootstrap failed for $(show "$config_dir")"

  if has_config_git "$config_dir" "$work/run"; then
    clone_url="https://github.com/$parsed_repo.git"
    clone_dir="$work/clone"
    # git writes the repository straight into the folder, so every file mise
    # bootstrap added stays, and the checkout then makes the tracked files the
    # commit's. A clone's .git folder could not be moved there on GitHub's
    # windows-2022 runners.
    git_dir="--separate-git-dir=$config_dir/.git"
    mode=""
    say "converting $(show "$config_dir") to a git checkout of $parsed_repo${parsed_ref:+ at $parsed_ref}"
    if [ -z "$parsed_ref" ]; then
      if run_config_git "$config_dir" "$work/run" clone -q --no-checkout "$git_dir" "$clone_url" "$clone_dir"; then mode=reset; fi
    elif run_config_git "$config_dir" "$work/run" clone -q --no-checkout "$git_dir" --branch "$parsed_ref" "$clone_url" "$clone_dir" 2>/dev/null; then
      mode=reset
    else
      rm -rf "$clone_dir" "$config_dir/.git"
      if run_config_git "$config_dir" "$work/run" clone -q --no-checkout "$git_dir" "$clone_url" "$clone_dir"; then mode=detach; fi
    fi
    if [ -n "$mode" ]; then
      if [ "$mode" = reset ]; then
        run_config_git "$config_dir" "$work/run" -C "$config_dir" reset -q --hard && mode=done
      else
        run_config_git "$config_dir" "$work/run" -C "$config_dir" checkout -q -f --detach "$parsed_ref" && mode=done
      fi
      [ "$mode" = done ] || rm -rf "$config_dir/.git"
    fi
    [ "$mode" = done ] || say "warning: could not make $(show "$config_dir") a git checkout of $clone_url; keeping it as a plain copy"
  else
    say "keeping $(show "$config_dir") as a plain copy (git is not installed)"
  fi
  rm -rf "$work"
  trap - EXIT
}

# Downloads the project MISE_SETUP_PROJECT names into the current folder, which
# must be empty, and runs `mise bootstrap` for that project alone, isolated
# from any global or parent mise.toml.
fetch_project() {
  here="$(pwd)"
  if [ -n "$(ls -A .)" ]; then
    [ "$in_action" != true ] ||
      fail "the job's workspace, $here, is not empty, so $MISE_SETUP_PROJECT cannot be downloaded into it; set project: '' when the job checks the repository out itself"
    fail "$here is not empty; run this in an empty folder to download $MISE_SETUP_PROJECT into it"
  fi
  download_repo MISE_SETUP_PROJECT "$MISE_SETUP_PROJECT" "$here"

  tmp_cfg="$(mktemp -d)"
  trap 'rm -rf "$tmp_cfg"' EXIT
  say "running mise bootstrap in $here"
  # mise reads no file in the ceiling folder itself, so the ceiling is the
  # project's parent, which keeps every parent's mise.toml out.
  ceiling="$(dirname "$here")"
  [ "$ceiling" != "$here" ] || ceiling=""
  MISE_CONFIG_DIR="$tmp_cfg" MISE_GLOBAL_CONFIG_FILE="$tmp_cfg/config.toml" \
    MISE_CEILING_PATHS="$ceiling" MISE_TRUSTED_CONFIG_PATHS="$here" \
    "$install_path" bootstrap --yes || fail "mise bootstrap failed in $here"
  rm -rf "$tmp_cfg"
  trap - EXIT
}

# Windows: setup.ps1 does the whole job there, mise, the user environment and
# Path, the profiles and MISE_SETUP_PROJECT, with the environment variables
# this script got. This runs the copy beside this script when this is a file,
# else the repository's, and ends with its exit code.
setup_windows() {
  powershell="$(command -v powershell.exe || true)"
  [ -n "$powershell" ] || fail "setting up Windows needs powershell.exe, and it is not on PATH"
  # Piped in, as by `curl ... | sh`, $0 is the shell, so the copy beside it
  # counts only when this script is itself a file named setup.sh.
  ps1=""
  case "$0" in */setup.sh | setup.sh) [ ! -f "$0" ] || ps1="$(dirname "$0")/setup.ps1" ;; esac
  if [ -n "$ps1" ] && [ -f "$ps1" ]; then
    say "running $(cygpath -w "$ps1")"
    exec "$powershell" -NoProfile -ExecutionPolicy Bypass -File "$(cygpath -w "$ps1")"
  fi
  say "running setup.ps1 from https://github.com/omergoktas/mise-setup"
  # Downloads it as fetch() does, trying again up to three more times, 1, 2
  # and 4 seconds apart, and runs it once it has it. TLS 1.2 (3072) goes on
  # first, since Windows PowerShell 5.1 leaves it off on older systems.
  exec "$powershell" -NoProfile -ExecutionPolicy Bypass -Command \
    '[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072; for ($i = 1; ; $i++) { try { $s = irm https://raw.githubusercontent.com/omergoktas/mise-setup/master/setup.ps1 -TimeoutSec 30; break } catch { if ($i -ge 4) { throw }; Start-Sleep (1 -shl ($i - 1)) } }; $s | iex'
}

# The whole setup, called on the script's last line alone, so a download that
# breaks off partway, as one piped into sh may, runs nothing at all.
main() {
  # Run by mise-setup's GitHub action, which starts the copy in its own folder.
  in_action=false
  [ -z "${GITHUB_ACTION_PATH:-}" ] || [ "$0" != "$GITHUB_ACTION_PATH/setup.sh" ] || in_action=true
  for name in MISE_VERSION MISE_SETUP_MINIMUM_RELEASE_AGE MISE_SETUP_CONFIG MISE_SETUP_PROJECT GITHUB_TOKEN; do
    eval "value=\$(trim \"\${$name:-}\")"
    if [ -n "$value" ]; then eval "$name=\$value"; else unset "$name"; fi
  done
  if [ -n "${MISE_VERSION:-}" ] && [ -n "${MISE_SETUP_MINIMUM_RELEASE_AGE:-}" ]; then
    fail "set $(option MISE_VERSION) or $(option MISE_SETUP_MINIMUM_RELEASE_AGE), not both: the age picks a release only when no version is set"
  fi
  [ -n "${HOME:-}" ] || fail "HOME is not set"
  [ "$(get_os)" != windows ] || setup_windows
  { mkdir -p "$HOME" 2>/dev/null && [ -w "$HOME" ]; } || fail "cannot write to the home folder, $HOME"
  install_path="$HOME/.local/bin/mise"
  install_mise
  make_blocks
  # The fixed folders this script sets up, for this run's own mise calls and
  # GITHUB_ENV too. Without them, the project's `mise bootstrap` would put
  # its shims in mise's default folder, ~/.local/share/mise/shims, where no
  # PATH looks, and on macOS its cache in ~/Library/Caches/mise.
  export MISE_DATA_DIR="$HOME/.local/share/mise"
  export MISE_CACHE_DIR="$HOME/.cache/mise"
  export MISE_SHIMS_DIR="$MISE_DATA_DIR/bin"
  # For the hooks and tasks of mise bootstrap, which call mise themselves.
  PATH="$(dirname "$install_path"):$MISE_SHIMS_DIR:$PATH"
  export PATH
  if [ "$(get_os)" = macos ]; then
    setup_zsh
    setup_bash
  else
    setup_bash
  fi
  setup_github_actions
  [ -z "${MISE_SETUP_CONFIG:-}" ] || fetch_config
  [ -z "${MISE_SETUP_PROJECT:-}" ] || fetch_project
  if [ "${GITHUB_ACTIONS:-}" = true ]; then
    say "done; the job's later steps find mise"
  else
    say "done; open a new terminal to use mise"
  fi
}

main
