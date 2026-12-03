# mise-setup

Installs [mise](https://mise.jdx.dev) on a new machine, sets up the shell to use it, and can download a project and bootstrap it too.

## Use

macOS, Linux, and Windows in Git Bash:

```sh
curl -fsSL https://raw.githubusercontent.com/omergoktas/mise-setup/master/setup.sh | sh
```

Windows, in PowerShell:

```powershell
irm https://raw.githubusercontent.com/omergoktas/mise-setup/master/setup.ps1 | iex
```

On Windows, `setup.sh` in Git Bash runs `setup.ps1` with the same options, so both set the machine up the same way. No sudo or administrator rights are needed. Running it again changes nothing that is already in place. Open a new terminal afterwards.

## Options

Set any of these before the command, such as `MISE_VERSION=2026.11.10 sh` in place of `sh`, or `$env:MISE_VERSION = '2026.11.10'` first on Windows:

- `MISE_VERSION`: the mise release to install. The newest one by default.
- `MISE_SETUP_PROJECT`: a GitHub repository to download into the current folder, which must be empty, and to run `mise bootstrap` in, written `owner/name`, or `owner/name@<branch or commit>`.
- `GITHUB_TOKEN`: a GitHub token, for a private `MISE_SETUP_PROJECT`. With it the project comes through GitHub's API; without it, from the website's archive, which has no limit on requests without a token.

For example, to install a fixed mise and download and bootstrap a repository into a new empty folder (omit `GITHUB_TOKEN` for a public repository like `omergoktas/mise-config`):

macOS, Linux, and Windows in Git Bash:

```sh
mkdir mise-config && cd mise-config
curl -fsSL https://raw.githubusercontent.com/omergoktas/mise-setup/master/setup.sh | \
  MISE_VERSION=2026.11.10 MISE_SETUP_PROJECT=omergoktas/mise-config@master GITHUB_TOKEN=ghp_... sh
```

Windows, in PowerShell:

```powershell
mkdir mise-config; cd mise-config
$env:MISE_VERSION = '2026.11.10'
$env:MISE_SETUP_PROJECT = 'omergoktas/mise-config@master'
$env:GITHUB_TOKEN = 'ghp_...'
irm https://raw.githubusercontent.com/omergoktas/mise-setup/master/setup.ps1 | iex
```

A GitHub Actions workflow, for example, installs a fixed mise and downloads the commit it builds, with the same command as a computer:

```yaml
env:
  MISE_VERSION: '2026.11.10'
  MISE_SETUP_PROJECT: ${{ github.repository }}@${{ github.sha }}

jobs:
  build:
    runs-on: ubuntu-24.04
    steps:
      - run: curl -fsSL https://raw.githubusercontent.com/omergoktas/mise-setup/master/setup.sh | sh
        env:
          GITHUB_TOKEN: ${{ github.token }}
      - run: mise run build
```

The job's later steps then find mise on their own.

## Locations

Unlike mise's own install scripts and per-OS defaults, `mise-setup` installs into one fixed layout on macOS, Linux, and Windows so every machine uses the same paths (so `MISE_INSTALL_PATH` and install-time overrides for the folders below are not supported):

| What | mise-setup (all platforms) | Upstream mise default |
| --- | --- | --- |
| `mise` binary (`mise.exe` + `mise-shim.exe` on Windows) | `~/.local/bin/mise` (`~\.local\bin\mise.exe`) | `~/.local/bin/mise` via `mise.run` (configurable with `MISE_INSTALL_PATH`); varies by Windows installer |
| Data / installed tools (`MISE_DATA_DIR`) | `~/.local/share/mise` (`~\.local\share\mise`) | `~/.local/share/mise` on macOS/Linux; `%LOCALAPPDATA%\mise` on Windows |
| Cache (`MISE_CACHE_DIR`) | `~/.cache/mise` (`~\.cache\mise`) | `~/Library/Caches/mise` on macOS; `~/.cache/mise` on Linux; `%TEMP%\mise` on Windows |
| Shims (`MISE_SHIMS_DIR`) | `~/.local/share/mise/bin` (`~\.local\share\mise\bin`) | `<MISE_DATA_DIR>/shims` |
| State (left at default) | `~/.local/state/mise` (`~\.local\state\mise`) | `~/.local/state/mise` on all platforms |
| Config (left at default) | `~/.config/mise` (`~\.config\mise`) | `~/.config/mise` on all platforms |

Why `bin` instead of `shims`: programs that look for `bin/bash` beside the `git` they find (such as Claude Code on Windows) find mise's `bash` shim there. Because `MISE_SHIMS_DIR` is set in the environment, it outranks any `shims_dir` setting in a mise config file. On macOS and Linux, the shell startup files write `${VAR:-default}`, so a one-off runtime override (such as in a test) still works.

## What it does

1. Downloads mise from its GitHub release and checks it against the release's checksums. It needs only `curl` and the basic commands every system has, so it also runs in a bare container.
2. Sets `MISE_DATA_DIR`, `MISE_CACHE_DIR`, and `MISE_SHIMS_DIR` to the fixed folders in [Locations](#locations).
3. Makes the shell load mise. A terminal you type in gets mise's activation, which puts the tools of the folder you are in on `PATH` and follows every `cd`. Every other shell, such as one an app starts, or the one VS Code starts to read your environment, gets mise's shims, which run the version that the folder of each call names:
   - macOS: the variables in `~/.zshenv`, the shims in `~/.zprofile` and the activation in `~/.zshrc`. A program started from the Dock reads none of these files, and a command run over SSH reads `~/.zshenv` alone.
   - Linux: the variables and a block at the top of `~/.bashrc`, which activates mise in a command run over SSH and puts the shims on `PATH` for the rest of the file in every other shell; a block at its end, which activates mise in a terminal; and the variables at the top and a block at the end of the profile file a login bash reads, the first of `~/.bash_profile`, `~/.bash_login` and `~/.profile`, or a new `~/.bash_profile`. On Arch, and on distributions that keep its bash, a command run over SSH reads no startup file at all, since Arch builds bash without `SSH_SOURCE_BASHRC`, so name mise by its path there, as in `ssh host '~/.local/bin/mise run build'`.
   - Windows: the variables and the front of the user `Path` in the user environment, which every program gets, the PowerShell profile, and `~\.bashrc`. niubash reads `~\.bashrc` directly (in interactive and login shells from 1.5.1 on) only with `NIU_RC_POLICY=bashrc-fallback` in its environment, such as from a mise file's `[env]`, and no `~\.niubashrc`; by default it reads `~\.niubashrc` alone. Git for Windows creates its own `~\.bash_profile` loading `~\.bashrc` if no profile file exists. Programs that do not start from a shell find the system `Path`'s folders, such as `System32`'s, before the user's.
4. In a GitHub Actions job, also puts the same folders and variables into the files GitHub reads between steps, `GITHUB_PATH` and `GITHUB_ENV`, so the job's later steps find mise. Nowhere else.
5. With `MISE_SETUP_PROJECT`, downloads the project with mise itself, so no git is needed, and runs `mise bootstrap` in it.

## What each shell gets

A quick summary of which shells and programs get full activation, shims only, or no mise at all. **Activation** runs `mise activate`, putting the active folder's tool directories first on `PATH` (with the shims directory right behind them), loading `[env]` into the shell, and updating on every `cd`. **Shims** puts only the shims directory on `PATH`; the calling shell or app does not get `[env]` itself, while each tool started through a shim does.

### Linux

| Use case | Gets |
| --- | --- |
| Terminal tab, interactive SSH login (`ssh host`) | **Activation** (`~/.bashrc.d` gets shims first) |
| Non-interactive SSH command on Debian, Ubuntu, Fedora, Rocky (`ssh host 'cd repo && cmd'`) | **Activation** (runs twice on distros whose `~/.bashrc` does not return early, ~40 ms) |
| Non-interactive SSH command on Arch and Arch-based distros (`ssh host 'cmd'`) | **No mise** (bash skips `~/.bashrc`; call `~/.local/bin/mise` or wrap in `bash -lc`) |
| GNOME desktop apps, `bash -lc`, IDE environment checks (`bash -ilc` without a terminal), `bash -ic` without a terminal, `dash -l` | **Shims** |
| Non-GNOME Wayland desktops (KDE, Sway, Hyprland) and `systemd --user` services | **No mise** (they do not read login shell profiles) |

### macOS

| Use case | Gets |
| --- | --- |
| Terminal tab, interactive SSH login (`ssh mac`), interactive `zsh -i` with a terminal | **Activation** |
| IDE environment checks (`zsh -ilc` without a terminal, such as VS Code started from the Dock), `zsh -lc`, `zsh -ic` without a terminal | **Shims** |
| Apps started from the Dock (unless they spawn a login shell themselves) | **No mise** |
| Non-interactive SSH command (`ssh mac 'cmd'`), plain `zsh -c` script | **No mise** (folder variables from `~/.zshenv` only) |

### Windows

| Use case | Gets |
| --- | --- |
| PowerShell window, interactive niubash (`bash -i`, `bash -l -i`, with `NIU_RC_POLICY=bashrc-fallback` and no `~\.niubashrc`) | **Activation** (mise ahead of `System32`) |
| Git Bash window (`bash -l -i`) | **Activation** (Git for Windows creates `~\.bash_profile` if no profile file exists; a pre-existing `~\.profile` that does not load `~\.bashrc` skips it) |
| GUI apps, `cmd.exe`, non-interactive bash (`bash -c`, `bash -l -c`), non-interactive SSH commands | **Shims** (from the user `Path`, behind the system `Path` such as `System32`) |

## License

MIT; see [LICENSE](LICENSE).
