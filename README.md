# mise-setup

Installs [mise](https://mise.jdx.dev) on a new machine, sets up the shell to use it, and can download a project and bootstrap it too.

## Use

macOS, Linux, and Windows in Git Bash:

```sh
curl -fsSL https://raw.githubusercontent.com/omergoktas/mise-setup/main/setup.sh | sh
```

Windows, in PowerShell:

```powershell
irm https://raw.githubusercontent.com/omergoktas/mise-setup/main/setup.ps1 | iex
```

On Windows both set the machine up the same way: in Git Bash, `setup.sh` installs mise, then runs `setup.ps1` for Windows' own part. No sudo or administrator rights are needed. Running it again changes nothing that is already in place. Open a new terminal afterwards.

## Options

Set any of these before the command, such as `MISE_VERSION=2026.11.10 sh` in place of `sh`, or `$env:MISE_VERSION = '2026.11.10'` first on Windows:

- `MISE_VERSION`: the mise release to install. The newest one by default.
- `MISE_INSTALL_PATH`: where mise goes. `~/.local/bin/mise` by default.
- `MISE_SETUP_PROJECT`: a GitHub repository to download into the current folder, which must be empty, and to run `mise bootstrap` in, such as `omergoktas/Yastik`, or `omergoktas/Yastik@<branch or commit>`.
- `GITHUB_TOKEN`: a GitHub token, for a private `MISE_SETUP_PROJECT`. With it the project comes through GitHub's API; without it, from the website's archive, which has no limit on requests without a token.

A CI job, for example, installs a fixed mise and downloads the commit it builds:

```sh
curl -fsSL https://raw.githubusercontent.com/omergoktas/mise-setup/main/setup.sh | MISE_VERSION=2026.11.10 MISE_SETUP_PROJECT="$GITHUB_REPOSITORY@$GITHUB_SHA" sh
```

## What it does

1. Downloads mise from its GitHub release and checks it against the release's checksums. It needs only `curl` and the basic commands every system has, so it also runs in a bare container.
2. Sets `MISE_DATA_DIR` to `~/.local/share/mise` and `MISE_CACHE_DIR` to `~/.cache/mise`, so mise uses the same folders on every system.
3. Makes the shell load mise:
   - macOS: `~/.zshenv`, `~/.zprofile` and `~/.zshrc`.
   - Linux: `~/.bashrc`, for interactive shells, and the profile file a login bash reads.
   - Windows: the user `Path`, the PowerShell profile, and niubash's `~\.niubashrc` and `~\.bash_profile`.
4. With `MISE_SETUP_PROJECT`, downloads the project with mise itself, so no git is needed, and runs `mise bootstrap` in it.

## License

MIT; see [LICENSE](LICENSE).
