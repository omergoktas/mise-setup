#!/bin/sh
# mise-setup, https://github.com/omergoktas/mise-setup
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Ömer Göktaş

# Installs mise on macOS, Linux or Windows, in Git Bash there, and makes the
# shell load it. On Windows it then runs setup.ps1 for Windows' own part, the
# user environment, Path and profiles, so it sets a machine up as setup.ps1
# alone does.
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
#   MISE_INSTALL_PATH  path of the mise program (default: ~/.local/bin/mise,
#                      ~/.local/bin/mise.exe on Windows)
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
  case "$os" in
  Darwin) echo "macos" ;;
  Linux) echo "linux" ;;
  MINGW* | MSYS* | CYGWIN*) echo "windows" ;;
  *) fail "unsupported system: $os (this script is for macOS, Linux and Git Bash on Windows)" ;;
  esac
}

# Windows' processor, x64 or arm64. Git Bash may run emulated on an ARM64
# Windows, where `uname -m` says x86_64 and PROCESSOR_ARCHITECTURE says AMD64,
# as on GitHub's windows-11-arm runner, so the system's own name, such as
# MINGW64_NT-10.0-26200-ARM64, and the processor's identifier, such as
# "ARMv8 (64-bit) Family 8", decide first.
get_windows_arch() {
  case "$(uname -s) ${PROCESSOR_IDENTIFIER:-} ${PROCESSOR_ARCHITEW6432:-} ${PROCESSOR_ARCHITECTURE:-} $(uname -m)" in
  *ARM64* | *ARMv8* | *aarch64* | *arm64*) echo "arm64" ;;
  *AMD64* | *Intel64* | *EM64T* | *x86_64*) echo "x64" ;;
  *) fail "unsupported Windows processor: ${PROCESSOR_IDENTIFIER:-unknown} (mise publishes no program for it)" ;;
  esac
}

# A path as Windows programs, mise.exe among them, take it, C:/Users/me, on
# Windows, where Git Bash writes /c/Users/me; the path itself elsewhere.
native_path() {
  if [ "$(get_os)" = windows ]; then
    cygpath -m "$1"
  else
    printf '%s\n' "$1"
  fi
}

# A path that mise.exe printed, C:\Users\me, as Git Bash's own commands take
# it, on Windows; the path itself elsewhere.
shell_path() {
  if [ "$(get_os)" = windows ]; then
    cygpath -u "$1"
  else
    printf '%s\n' "$1"
  fi
}

# Also tells musl from glibc on Linux.
get_arch() {
  if [ "$(get_os)" = windows ]; then
    get_windows_arch
    return
  fi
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

  # Windows has no plain program file with mise-shim.exe beside it, so there
  # it is the release's zip.
  asset="mise-v${version}-${os}-${arch}"
  [ "$os" != windows ] || asset="$asset.zip"
  base="https://github.com/jdx/mise/releases/download/v${version}"
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' EXIT

  say "downloading $asset"
  curl -fsSL -o "$work/SHASUMS256.txt" "$base/SHASUMS256.txt" ||
    fail "could not download the checksums of mise $version"
  expected="$(listed_checksum "$work/SHASUMS256.txt" "$asset")"
  [ -n "$expected" ] || fail "mise $version lists no checksum for $asset, refusing to install it unchecked"
  curl -fsSL -o "$work/download" "$base/$asset" || fail "could not download $base/$asset"

  actual="$($(shasum_cmd) "$work/download")"
  actual="${actual%% *}"
  [ "$actual" = "$expected" ] || fail "checksum mismatch for $asset: expected $expected, got $actual"

  mkdir -p "$(dirname "$install_path")"
  if [ "$os" = windows ]; then
    install_windows_programs "$work"
  else
    chmod 755 "$work/download"
    mv -f "$work/download" "$install_path"
  fi
  rm -rf "$work"
  trap - EXIT
  say "installed mise $version in $install_path"
}

# Unpacks the Windows zip in folder $1 and puts mise.exe at install_path with
# the zip's other programs, mise-shim.exe, beside it, since mise copies
# mise-shim.exe from there to make its shims. Windows' own tar.exe unpacks
# zips, from Windows 10 1803 on; unzip serves a Windows without it.
install_windows_programs() {
  tar_exe="$(cygpath -u "${SYSTEMROOT:-C:\\Windows}")/System32/tar.exe"
  mkdir -p "$1/x"
  if [ -x "$tar_exe" ]; then
    "$tar_exe" -xf "$(cygpath -w "$1/download")" -C "$(cygpath -w "$1/x")" ||
      fail "Windows' tar.exe could not unpack the mise zip"
  elif command -v unzip >/dev/null 2>&1; then
    unzip -q "$1/download" -d "$1/x" || fail "unzip could not unpack the mise zip"
  else
    fail "unpacking the mise zip needs Windows' tar.exe or unzip, and neither is there"
  fi
  [ -f "$1/x/mise/bin/mise.exe" ] || fail "the mise zip holds no mise/bin/mise.exe"
  for program in "$1"/x/mise/bin/*.exe; do
    name="$(basename "$program")"
    if [ "$name" = mise.exe ]; then
      dest="$install_path"
    else
      dest="$(dirname "$install_path")/$name"
    fi
    # A running program cannot be overwritten but can be renamed, so the old
    # one moves aside until the new one is in place.
    if [ -e "$dest" ]; then
      mv -f "$dest" "$dest.old-$$" || fail "could not move the old $dest aside"
    fi
    if ! cp -f "$program" "$dest"; then
      [ ! -e "$dest.old-$$" ] || mv -f "$dest.old-$$" "$dest"
      fail "could not copy $name to $dest"
    fi
    rm -f "$dest.old-$$" 2>/dev/null || true
  done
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
  # With a token, GitHub's API, which serves private repositories too; without
  # one, the website's archive, since the API allows only 60 requests an hour
  # without a token, counted per address, which a shared network or a CI
  # runner uses up quickly.
  if [ -n "${GITHUB_TOKEN:-}" ]; then
    url="https://api.github.com/repos/$repo/tarball${ref:+/$ref}"
  else
    url="https://github.com/$repo/archive/${ref:-HEAD}.tar.gz"
  fi
  tool="http:mise-setup-project[url=$url,format=tar.gz]@$(printf '%s' "${ref:-default}" | tr '/' '-')"
  tmp="$(mktemp -d)"
  # mise.exe takes and prints Windows paths, so they are converted both ways
  # on Windows.
  data="$(native_path "$tmp")/data"
  say "downloading $repo${ref:+ at $ref} into $(pwd)"
  MISE_DATA_DIR="$data" MISE_CACHE_DIR="$(native_path "$tmp")/cache" MISE_STATE_DIR="$(native_path "$tmp")/state" \
    "$install_path" install -q "$tool" || fail "could not download $repo${ref:+ at $ref}; for a private repository, set GITHUB_TOKEN"
  source_dir="$(MISE_DATA_DIR="$data" "$install_path" where "$tool")" || fail "mise did not say where it put $repo"
  cp -R "$(shell_path "$source_dir")/." .
  rm -rf "$tmp"
  say "running mise bootstrap in $(pwd)"
  MISE_TRUSTED_CONFIG_PATHS="$(native_path "$(pwd)")" "$install_path" bootstrap --yes
}

# Windows: the two folder variables and the user Path, mise's folder and its
# shims folder first, the execution policy, PowerShell's profile and niubash's
# ~/.niubashrc and ~/.bash_profile, which setup.ps1 writes. This hands that
# part to setup.ps1 itself, the copy beside this script when this is a file,
# else the repository's, so the two scripts never set Windows up apart. It
# runs it with the mise installed above, which setup.ps1 then leaves as it is,
# and without MISE_SETUP_PROJECT, which this script does itself.
setup_windows() {
  powershell="$(command -v powershell.exe || true)"
  [ -n "$powershell" ] || fail "setting up Windows needs powershell.exe, and it is not on PATH"
  # Piped in, as by `curl ... | sh`, $0 is the shell, so the copy beside it
  # counts only when this script is itself a file named setup.sh.
  ps1=""
  case "$0" in */setup.sh | setup.sh) [ ! -f "$0" ] || ps1="$(dirname "$0")/setup.ps1" ;; esac
  say "setting up Windows' user environment, Path and profiles with setup.ps1"
  if [ -n "$ps1" ] && [ -f "$ps1" ]; then
    MISE_VERSION="$version" MISE_INSTALL_PATH="$(cygpath -w "$install_path")" MISE_SETUP_PROJECT="" \
      "$powershell" -NoProfile -ExecutionPolicy Bypass -File "$(cygpath -w "$ps1")" || fail "setup.ps1 failed; see its output above"
  else
    MISE_VERSION="$version" MISE_INSTALL_PATH="$(cygpath -w "$install_path")" MISE_SETUP_PROJECT="" \
      "$powershell" -NoProfile -ExecutionPolicy Bypass -Command \
      "irm https://raw.githubusercontent.com/omergoktas/mise-setup/main/setup.ps1 | iex" || fail "setup.ps1 failed; see its output above"
  fi
}

[ -n "${HOME:-}" ] || fail "HOME is not set"
if [ "$(get_os)" = windows ]; then
  install_path="${MISE_INSTALL_PATH:-$HOME/.local/bin/mise.exe}"
  case "$install_path" in *.exe | *.EXE) ;; *) install_path="$install_path.exe" ;; esac
else
  install_path="${MISE_INSTALL_PATH:-$HOME/.local/bin/mise}"
fi
install_mise
if [ "$(get_os)" = windows ]; then
  setup_windows
elif [ ! -d "$HOME" ]; then
  say "skipped the shell's startup files: $HOME is not a folder"
elif [ "$(get_os)" = macos ]; then
  setup_zsh
else
  setup_bash
fi
[ -z "${MISE_SETUP_PROJECT:-}" ] || fetch_project
say "done; open a new terminal to use mise"
