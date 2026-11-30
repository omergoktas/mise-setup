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
- `MISE_INSTALL_PATH`: where mise goes. `~/.local/bin/mise` by default.
- `MISE_SETUP_PROJECT`: a GitHub repository to download into the current folder, which must be empty, and to run `mise bootstrap` in, written `owner/name`, or `owner/name@<branch or commit>`.
- `GITHUB_TOKEN`: a GitHub token, for a private `MISE_SETUP_PROJECT`. With it the project comes through GitHub's API; without it, from the website's archive, which has no limit on requests without a token.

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

## What it does

1. Downloads mise from its GitHub release and checks it against the release's checksums. It needs only `curl` and the basic commands every system has, so it also runs in a bare container.
2. Sets `MISE_DATA_DIR` to `~/.local/share/mise` and `MISE_CACHE_DIR` to `~/.cache/mise`, so mise uses the same folders on every system.
3. Makes the shell load mise:
   - macOS: `~/.zshenv`, `~/.zprofile` and `~/.zshrc`.
   - Linux: `~/.bashrc`, for interactive shells, and the profile file a login bash reads.
   - Windows: the user `Path`, the PowerShell profile, and niubash's `~\.niubashrc` and `~\.bash_profile`.
4. In a GitHub Actions job, also puts the same folders and variables into the files GitHub reads between steps, `GITHUB_PATH` and `GITHUB_ENV`, so the job's later steps find mise. Nowhere else.
5. With `MISE_SETUP_PROJECT`, downloads the project with mise itself, so no git is needed, and runs `mise bootstrap` in it.

## License

MIT; see [LICENSE](LICENSE).
