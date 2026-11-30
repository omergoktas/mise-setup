# mise-setup

Two scripts that install [mise](https://mise.jdx.dev) on a new machine and make every shell and program on it find mise and the tools it installs.

## Install

On macOS and Linux, in a terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/omergoktas/mise-setup/main/install.sh | sh
```

On Windows, in Windows PowerShell 5.1 or PowerShell 7:

```powershell
irm https://raw.githubusercontent.com/omergoktas/mise-setup/main/install.ps1 | iex
```

Each script is safe to run again: it installs nothing that is already there and adds no line twice. Open a new terminal afterwards.

CI should name a tag of this repository, such as `v1.0.0`, in place of `main`, so a later change to the scripts cannot change its builds:

```sh
curl -fsSL https://raw.githubusercontent.com/omergoktas/mise-setup/v1.0.0/install.sh | MISE_VERSION=2026.11.10 MISE_INSTALL_PATH=/usr/local/bin/mise sh
```

## Variables

Both scripts read two environment variables:

- `MISE_VERSION`: the mise release to install, such as `2026.11.10` or `v2026.11.10`. Without it, the scripts install the newest release on GitHub. With it, they also go back to that release when a newer one is installed.
- `MISE_INSTALL_PATH`: where the mise program goes. The default is `~/.local/bin/mise`, and `~\.local\bin\mise.exe` on Windows.

## How mise is installed

The scripts download mise from its release on GitHub and check the download against the release's `SHASUMS256.txt`. They stop when the checksum does not match, and on a system or processor that mise has no program for.

- `install.sh` downloads mise's plain program for macOS or Linux, on AMD64 or ARM64, for glibc or musl. It needs only `curl`, `sha256sum` or `shasum`, `grep`, `sed` and the basic commands every system has, so it also runs in a bare Rocky Linux container. It needs no `tar`, `gzip` or `zstd`.
- `install.ps1` downloads mise's zip file for Windows, unpacks it with PowerShell's `Expand-Archive`, and puts `mise.exe` and `mise-shim.exe` side by side, since mise makes its shims from `mise-shim.exe`.

## What the scripts write

Every line goes into its file only once, on a line of its own, even when the file does not end with a newline. Two variables, `MISE_DATA_DIR` as `~/.local/share/mise` and `MISE_CACHE_DIR` as `~/.cache/mise`, make mise keep its tools and its cache in the same folders on every system. mise reads both before any config file, so a mise config file cannot set them.

### macOS

The shell is zsh.

- `~/.zshrc`: mise's activation, `eval "$(<mise> activate zsh)"`, for terminals, as mise's own `https://mise.run/zsh` writes it, after an empty line. A `.zshrc` that has the line from `https://mise.run/zsh` already keeps it alone.
- `~/.zshenv`, which every zsh reads first, scripts included: the two folder variables.
- `~/.zprofile`, which programs started from the Dock, such as the Claude app, read: `eval "$(~/.local/bin/mise activate zsh --shims)"`, which puts mise's shims on `PATH`.

### Linux

The shell is bash.

- `~/.bashrc`: mise's activation, for interactive shells alone, at the end of the file: `if [[ $- == *i* ]]; then eval "$(~/.local/bin/mise activate bash)"; fi`. Some systems, such as Fedora, load `.bashrc` in every login bash, even one that is not interactive, and the activation belongs only in the shell you type into.
- The profile file a login bash reads, the first of `~/.bash_profile`, `~/.bash_login` and `~/.profile` that exists, `~/.profile` on Ubuntu: the two folder variables and the shims line, `eval "$(~/.local/bin/mise activate bash --shims)"`. A desktop session and an SSH login read it.
- When none of the three exists, a new `~/.bash_profile` with the two folder variables, the shims line and a line that loads `~/.bashrc`. A login bash reads that file before the other two, so a profile file added later cannot hide it.

With `MISE_INSTALL_PATH` set, the lines name that path in place of `~/.local/bin/mise`.

### Windows

- The user environment: `MISE_DATA_DIR` as `~\.local\share\mise` and `MISE_CACHE_DIR` as `~\.cache\mise`, which every program started afterwards gets, and this PowerShell window too.
- The user `Path`: mise's folder, `~\.local\bin`, and mise's shims folder, `~\.local\share\mise\bin`, at the front, so every program finds mise and its tools.
- The execution policy of the current user: `RemoteSigned`, so PowerShell runs your own profile, which Windows' default policy refuses.
- `$PROFILE`, the profile of the PowerShell that runs the script: `$env:MISE_PWSH_CHPWD_WARNING = 0; (& mise activate pwsh) | Out-String | Invoke-Expression`. The variable turns off the warning that Windows PowerShell 5.1 prints because it lacks the hook mise uses when the folder changes. Windows PowerShell 5.1 and PowerShell 7 keep separate profiles, so run the script in each one you use.
- `~\.niubashrc`, the file niubash, a native bash for Windows, reads where bash reads `~/.bashrc`: mise's activation for interactive shells alone, `if [[ $- == *i* ]]; then eval "$(mise activate bash)"; fi`.
- `~\.bash_profile`, which a login niubash reads: `[ -f ~/.niubashrc ] && . ~/.niubashrc`. niubash needs no shims line, since it gets the shims from the user `Path`.

## License

MIT; see [LICENSE](LICENSE). Parts of both scripts come from mise's own install scripts, which are MIT-licensed too.
