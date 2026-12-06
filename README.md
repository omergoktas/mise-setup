# mise-setup

Installs [mise](https://mise.jdx.dev) on a new machine, configures shell startup files to use it, and can optionally bootstrap a global mise config, a project repository, or both.

## Use

macOS, Linux, and Windows in Git Bash:

```sh
curl -fsSL https://raw.githubusercontent.com/omergoktas/mise-setup/master/setup.sh | sh
```

Windows, in PowerShell:

```powershell
irm https://raw.githubusercontent.com/omergoktas/mise-setup/master/setup.ps1 | iex
```

A GitHub Actions job, on every runner, job containers included, with the [Options](#options) as the step's or the workflow's `env`:

```yaml
- uses: omergoktas/mise-setup@v1.0.0
```

On Windows, `setup.sh` in Git Bash hands off to `setup.ps1` with the same environment variables, so both set the machine up the same way, and the action runs `setup.sh`, or `setup.ps1` on Windows. No sudo or administrator rights are needed. Running it again leaves existing setup untouched. Open a new terminal afterward.

## Options

Set any of these environment variables before `sh` or `iex`, or in the action's `env`:

- `MISE_VERSION`: the mise release to install (such as `2026.11.10` or `v2026.11.10`). By default, the newest release that is at least `MISE_MINIMUM_RELEASE_AGE` old.
- `MISE_MINIMUM_RELEASE_AGE`: how old a release must be before it is installed when `MISE_VERSION` is not set, as a whole number with `s`, `m`, `h`, `d` or `w`; `24h` by default, as in mise's own install script, so a release that turns out broken in its first day never reaches a new machine. `MISE_SELF_UPDATE_MINIMUM_RELEASE_AGE` comes first when set, as it does for mise's install script and `mise self-update`. The release times come from mise's own list, `https://mise.jdx.dev/releases.tsv`.
- `MISE_SETUP_CONFIG`: a GitHub repository (`owner/name` or `owner/name@<branch or commit>`) to install into `~/.config/mise`, which must be absent or empty, and run `mise bootstrap` for. Downloads as a tarball first (so no pre-installed `git` is needed), runs `mise bootstrap` for the global config alone, and then replaces `~/.config/mise` with a real `git` checkout if `git` is available (either installed by your global config or already on the machine).
- `MISE_SETUP_PROJECT`: a GitHub repository (`owner/name` or `owner/name@<branch or commit>`) to download into the current folder, which must be empty, and run `mise bootstrap` for that project alone (isolated from any global or parent `mise.toml`).
- `GITHUB_TOKEN`: a GitHub token for a private `MISE_SETUP_CONFIG` or `MISE_SETUP_PROJECT`. With it, downloads use GitHub's API and the `MISE_SETUP_CONFIG` `git clone` authenticates in memory (never writing the token into `.git/config`); without it, downloads use GitHub's archive URL, which has no unauthenticated API rate limit.

Any other environment variables set before the command pass straight through to `mise bootstrap` — so if your config needs a secret key during bootstrap (such as `FNOX_AGE_KEY` or `SOPS_AGE_KEY`), setting that tool's own environment variable before `sh` or `iex` works automatically.

Both `MISE_SETUP_CONFIG` and `MISE_SETUP_PROJECT` can be passed in the same command: global config installs and bootstraps first, and the project bootstraps on its own afterward.

## Examples

### 1. Personal computer (install mise + global config)

The typical setup on a new machine: install mise, wire up your shells, and bootstrap your global config into `~/.config/mise` (omit `GITHUB_TOKEN` for a public repository):

macOS, Linux, and Windows in Git Bash:

```sh
curl -fsSL https://raw.githubusercontent.com/omergoktas/mise-setup/master/setup.sh | \
  MISE_SETUP_CONFIG=omergoktas/mise-config GITHUB_TOKEN=ghp_... sh
```

Windows, in PowerShell:

```powershell
$env:MISE_SETUP_CONFIG = 'omergoktas/mise-config'
$env:GITHUB_TOKEN = 'ghp_...'
irm https://raw.githubusercontent.com/omergoktas/mise-setup/master/setup.ps1 | iex
```

### 2. Single project / ephemeral environment (no global config)

When you only want to pull and bootstrap one project in a fresh, empty folder — for example in a throwaway container, build box, or automated runner — without setting up a permanent global config:

macOS, Linux, and Windows in Git Bash:

```sh
mkdir my-project && cd my-project
curl -fsSL https://raw.githubusercontent.com/omergoktas/mise-setup/master/setup.sh | \
  MISE_SETUP_PROJECT=owner/my-project@main GITHUB_TOKEN=ghp_... sh
```

Windows, in PowerShell:

```powershell
mkdir my-project; cd my-project
$env:MISE_SETUP_PROJECT = 'owner/my-project@main'
$env:GITHUB_TOKEN = 'ghp_...'
irm https://raw.githubusercontent.com/omergoktas/mise-setup/master/setup.ps1 | iex
```

In a GitHub Actions workflow, use `mise-setup` as an action at a release, such as `v1.0.0`, never at `master`. A tag can be moved, so for the strictest pin name the release's full commit SHA instead, with the tag as a comment, `omergoktas/mise-setup@<commit> # v1.0.0`, as linters such as zizmor ask. It runs `setup.sh`, or `setup.ps1` on Windows, with the step's environment variables: it installs a pinned mise version, fetches the commit under test, bootstraps it, and exposes mise to subsequent steps via `GITHUB_PATH` and `GITHUB_ENV`. It works in job containers too:

```yaml
env:
  MISE_VERSION: '2026.11.10'
  MISE_SETUP_PROJECT: ${{ github.repository }}@${{ github.sha }}

jobs:
  build:
    runs-on: ubuntu-24.04
    steps:
      - uses: omergoktas/mise-setup@v1.0.0
        env:
          GITHUB_TOKEN: ${{ github.token }}
      - run: mise run build
```

## Locations

Unlike mise's own install scripts and per-OS defaults, `mise-setup` installs into one fixed layout on macOS, Linux, and Windows so every machine uses the same paths (`MISE_INSTALL_PATH` and install-time overrides for these folders are not supported):

| What | mise-setup (all platforms) | Upstream mise default |
| --- | --- | --- |
| `mise` binary (`mise.exe` + `mise-shim.exe` on Windows) | `~/.local/bin/mise` (`~\.local\bin\mise.exe`) | `~/.local/bin/mise` via `mise.run` (configurable with `MISE_INSTALL_PATH`); varies by Windows installer |
| Data / installed tools (`MISE_DATA_DIR`) | `~/.local/share/mise` (`~\.local\share\mise`) | `~/.local/share/mise` on macOS/Linux; `%LOCALAPPDATA%\mise` on Windows |
| Cache (`MISE_CACHE_DIR`) | `~/.cache/mise` (`~\.cache\mise`) | `~/Library/Caches/mise` on macOS; `~/.cache/mise` on Linux; `%TEMP%\mise` on Windows |
| Shims (`MISE_SHIMS_DIR`) | `~/.local/share/mise/bin` (`~\.local\share\mise\bin`) | `<MISE_DATA_DIR>/shims` |
| State (left at default) | `~/.local/state/mise` (`~\.local\state\mise`) | `~/.local/state/mise` on all platforms |
| Config (left at default) | `~/.config/mise` (`~\.config\mise`) | `~/.config/mise` on all platforms |

Why `bin` instead of `shims`: tools that look for sibling executables in a `bin` folder next to a program they find on `PATH` find mise's shims there. Because `MISE_SHIMS_DIR` is set in the environment, it outranks any `shims_dir` setting in a mise config file. On macOS and Linux, the shell startup files write `${VAR:-default}`, so a one-off runtime override (such as in a test) still works.

## What it does

1. Downloads mise from its GitHub release and verifies its SHA-256 against the release's `SHASUMS256.txt`: the `.tar.gz` on macOS and Linux where `tar` and `gzip` are installed, the plain binary where they are not, and the `.zip` on Windows. On macOS and Linux it needs only `curl`, `sha256sum` or `shasum`, and standard POSIX utilities, so it runs in bare containers too. On a Mac with Apple silicon it installs the native ARM64 build even from a shell running under Rosetta. Every download is retried up to three more times, and a connection that does not answer within 30 seconds counts as failed.
2. Sets `MISE_DATA_DIR`, `MISE_CACHE_DIR`, and `MISE_SHIMS_DIR` to the fixed folders in [Locations](#locations).
3. Makes shells load mise. An interactive terminal gets mise's activation, which puts the current folder's tool directories on `PATH`, loads `[env]`, and updates on every `cd`. Every other shell (such as one an app or editor spawns without a terminal) gets mise's shims, which resolve tool versions per directory:
   - macOS: the folder variables in `~/.zshenv`, the shims in `~/.zprofile`, and activation in `~/.zshrc`, and the same bash files as on Linux, for programs that run bash, such as Claude Code. Programs launched from the Dock read none of these files, and non-interactive SSH commands read `~/.zshenv` alone.
   - Linux: the folder variables and an SSH/shims block at the top of `~/.bashrc`, an activation block at the bottom of `~/.bashrc`, and the folder variables at the top and a login block at the bottom of the first existing file among `~/.bash_profile`, `~/.bash_login`, and `~/.profile` (or a new `~/.bash_profile`). On Arch and Arch-based distros, non-interactive SSH commands read no startup file because bash is built without `SSH_SOURCE_BASHRC`; invoke `~/.local/bin/mise` directly or wrap in `bash -lc`.
   - Windows: sets the three folder variables and prepends `~\.local\bin` and `~\.local\share\mise\bin` to the user `Path`, sets PowerShell's `CurrentUser` execution policy to `RemoteSigned`, adds activation to `$PROFILE`, and adds interactive activation to `~\.bashrc`. Git for Windows creates a `~\.bash_profile` loading `~\.bashrc` when none exists. Non-shell programs search the system `Path` (such as `System32`) before the user `Path`.
4. Inside GitHub Actions (`GITHUB_ACTIONS=true`), writes the same folders and environment variables to `GITHUB_PATH` and `GITHUB_ENV` for later steps. Nowhere else.
5. With `MISE_SETUP_CONFIG`, downloads the config repository archive into `~/.config/mise`, runs `mise bootstrap --yes` for that global config alone, and replaces `~/.config/mise` with a `git` checkout if `git` is available afterward.
6. With `MISE_SETUP_PROJECT`, downloads the project archive into the current empty folder and runs `mise bootstrap --yes` for that project alone, isolated from global and parent `mise.toml` files.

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
| `bash -lc` or `bash -ic`, such as the shell Claude Code runs | **Activation** or **Shims**, from `~/.bash_profile` and `~/.bashrc` |
| Plain `bash -c` script | **No mise** (bash reads no file) |

### Windows

| Use case | Gets |
| --- | --- |
| PowerShell window | **Activation** (mise ahead of `System32`) |
| Git Bash window (`bash -l -i`) and interactive bash reading `~\.bashrc` | **Activation** (Git for Windows creates `~\.bash_profile` if no profile file exists; a pre-existing `~\.profile` that does not load `~\.bashrc` skips it) |
| GUI apps, `cmd.exe`, non-interactive bash (`bash -c`, `bash -l -c`), non-interactive SSH commands | **Shims** (from the user `Path`, behind the system `Path` such as `System32`) |

## License

MIT; see [LICENSE](LICENSE).
