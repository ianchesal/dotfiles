# gcloud

Install, update and uninstall tasks for the Google Cloud CLI (`gcloud`). There
are no dotfiles to deploy. The recipes in `just/gcloud.just` manage a
self-installed SDK, and `script/gcloud-sdk` does the install and uninstall work
(tests: `script/tests/gcloud-sdk.test.sh`).

## Installing

`just gcloud::install` does all of the following. It picks the archive for this
OS and chip (`darwin-arm`, `darwin-x86_64`, `linux-x86_64`, `linux-arm`; Linux
ARM64 is `linux-arm`, since Google publishes no `aarch64` archive), downloads
and extracts it in a scratch dir, then moves it into place, so a failed download
never leaves a half-built SDK behind. It is a no-op when `~/google-cloud-sdk`
already exists.

Use Google's official archive, not the Homebrew `gcloud-cli` cask. Extract it
to **`~/google-cloud-sdk`**, which is the first place the OMZ `gcloud` plugin
(`zinit snippet OMZP::gcloud` in `.zshrc`) looks. The plugin sources the SDK's
`path.zsh.inc` and `completion.zsh.inc` and exports `CLOUDSDK_HOME`, so no rc
edits are needed. The same path works on macOS and on the cloud workstation,
and it takes priority over any brew, apt or snap copy, because the plugin
stops at the first SDK it finds.

```sh
cd ~ && tar -xzf ~/Downloads/google-cloud-cli-<os>-<arch>.tar.gz
~/google-cloud-sdk/install.sh --quiet --path-update=false --command-completion=false
```

`--path-update=false --command-completion=false` keeps the installer from
editing `~/.zshrc`. With `ZDOTDIR` set, zsh never reads that file anyway.

An SDK installed anywhere else is skipped unless `CLOUDSDK_HOME` points at it
before `.zshrc` loads the plugin. A stale SDK in a location the plugin knows
(for example a leftover `/opt/homebrew/share/google-cloud-sdk` after the cask
is uninstalled) is only used when `~/google-cloud-sdk` is absent. `.zshrc`
drops an inherited `CLOUDSDK_HOME` that names a missing directory before the
plugin loads. Without that, a shell started from an old environment would
trust the dead path and find no gcloud.

## Notes

- The update task only runs against a self-managed SDK: it skips a
  system-installed `/usr/bin/gcloud` (that should be handled by the system
  package manager) and requires `CLOUDSDK_HOME` to point at an existing SDK
  directory.
- If no gcloud CLI is found, the task reports that and does nothing.

## Tasks

- `just gcloud::install` — install the official SDK into `~/google-cloud-sdk`
- `just gcloud::uninstall` — remove `~/google-cloud-sdk` after a y/N prompt
  (`FORCE=1` skips it; without a terminal it refuses). Keeps `~/.config/gcloud`,
  so logins survive a reinstall. It refuses to delete a directory that has no
  `bin/gcloud` and `install.sh`
- `just gcloud::update` — update gcloud command line components
