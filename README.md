# mise-setup

Installs [mise](https://mise.jdx.dev) on a computer or in a GitHub Actions job, makes the shells find it, and can download and bootstrap a project and a global mise config.

## How It Differs From jdx/mise-action

[jdx/mise-action](https://github.com/jdx/mise-action) is the GitHub action of mise's own maintainer. mise-setup differs in five ways:

- **One setup for computers and CI.** The same two scripts, `setup.sh` and `setup.ps1`, set up a developer's computer and a CI job, with mise's folders at the same places on macOS, Linux and Windows. mise-action works in GitHub Actions alone.
- **It fetches the code itself.** By default the action downloads the job's own commit as GitHub's archive and runs `mise bootstrap` in it, so a job needs no `actions/checkout` and no git. jdx/mise-action downloads no code: a job runs `actions/checkout` before it, and it works in that checkout.
- **The bootstrap sees the project alone.** `mise bootstrap` runs with no global or parent `mise.toml` in sight, as on a new machine.
- **No Node.js and no cache.** The action runs a POSIX shell script, or the PowerShell script on Windows, which needs only `curl` and a few standard programs, so it runs in bare job containers too. It keeps no cache: every job downloads mise and the tools anew, where mise-action caches them with GitHub's cache.
- **Five inputs.** mise-action v5.6.0 has 39, for things such as writing a `mise.toml`, installing plugins and exporting mise's `[env]` to later steps. mise-setup hands later steps mise's folders alone, and they reach the tools through mise's shims.

## GitHub Actions

```yaml
steps:
  - uses: omergoktas/mise-setup@v2.0.0
    with: { version: '2026.12.2' }

  - run: mise run build
```

Pin a release, never `master`. For the strictest pin, name the release's full commit with its tag as a comment, `omergoktas/mise-setup@<commit> # v2.0.0`.

| Input | Default | What it does |
| --- | --- | --- |
| `version` | The newest release at least `minimum-release-age` old | The mise release to install, such as `2026.12.2` |
| `minimum-release-age` | `24h` | How old the newest release must be, as a number with `s`, `m`, `h`, `d` or `w`; not together with `version` |
| `config` | None | A repository to install into `~/.config/mise`, which must be absent or empty, and bootstrap |
| `project` | The job's own commit | A repository to download into the job's workspace, which must be empty, and bootstrap; `''` downloads nothing |
| `github-token` | The job's own token | The token for downloads, which `mise bootstrap` also gets; `''` downloads public repositories without one |

- **Repositories** are written `owner/name` or `https://github.com/owner/name`, optionally with `@` and a branch, tag or commit, such as `owner/name@v1.2.0`. They must be on github.com.
- **The download is an archive, not a checkout.** It has no `.git` folder, no submodules and no Git LFS files. A job that needs them checks the repository out with `actions/checkout`, sets `project: ''`, and runs `mise bootstrap --yes` itself.
- **Only the inputs** set the action's options: the matching variables of the command line in the workflow's `env` have no effect on it. Every other variable reaches `mise bootstrap`, such as `FNOX_AGE_KEY` for a config's secrets, or mise's own `MISE_MINIMUM_RELEASE_AGE` for the tools it installs.
- **`mise bootstrap` runs the repositories' own code** with the token, so name only repositories you trust.

## A Computer

macOS, Linux, and Git Bash on Windows:

```sh
curl -fsSL https://raw.githubusercontent.com/omergoktas/mise-setup/master/setup.sh | sh
```

Windows PowerShell:

```powershell
irm https://raw.githubusercontent.com/omergoktas/mise-setup/master/setup.ps1 | iex
```

It needs no sudo or administrator rights, and running it again changes nothing that is already in place. Open a new terminal afterward. Environment variables set before the command choose what it does:

- `MISE_VERSION`: the mise release to install.
- `MISE_SETUP_MINIMUM_RELEASE_AGE`: how old the newest release must be, instead of `MISE_VERSION`; `24h` by default.
- `MISE_SETUP_CONFIG`: a repository to install into `~/.config/mise` and bootstrap. It becomes a git checkout when git is there afterward, such as one the config itself installs.
- `MISE_SETUP_PROJECT`: a repository to download into the current folder, which must be empty, and bootstrap.
- `GITHUB_TOKEN`: a token for private repositories. It stays in memory and is never written to `.git/config`.

```sh
curl -fsSL https://raw.githubusercontent.com/omergoktas/mise-setup/master/setup.sh | MISE_SETUP_CONFIG=omergoktas/mise-config sh
```

```powershell
$env:MISE_SETUP_CONFIG = 'omergoktas/mise-config'
irm https://raw.githubusercontent.com/omergoktas/mise-setup/master/setup.ps1 | iex
```

In Git Bash, `setup.sh` hands the whole job to `setup.ps1`, the copy beside it or, when piped from a URL, the one on `master`.

## What It Sets Up

- mise in `~/.local/bin`, checked against its release's `SHASUMS256.txt`, its tools in `~/.local/share/mise`, its cache in `~/.cache/mise` and its shims in `~/.local/share/mise/bin`, on every system.
- A terminal gets mise's activation, and every other shell or app that reads the startup files gets mise's shims: on macOS in `~/.zshenv`, `~/.zprofile` and `~/.zshrc`, and the bash files as on Linux; on Linux in `~/.bashrc` and the bash profile; on Windows in the user environment and `Path`, the PowerShell profile and `~\.bashrc`.
- In a GitHub Actions job, the same folders and variables also go into `GITHUB_PATH` and `GITHUB_ENV`, for the job's later steps.

## License

MIT; see [LICENSE](LICENSE).
