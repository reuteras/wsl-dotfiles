# wsl-dotfiles

<img src="assets/logo.png" alt="wsl-dotfiles icon" width="96">

Dotfiles for my wsl usage.

## Install

On Windows:

```bash
cd ~\Documents\workspace
git clone --config core.autocrlf=false git@github.com:reuteras/wsl-dotfiles.git
```

In the Debian shell:

```bash
/mnt/c/Users/$USER/Documents/workspace/wsl-dotfiles/wsl_debian_setup.sh
```

## Testing

Commands for wsl:

```bash
wsl --unregister Debian
wsl --install debian
wsl --set-default debian
```

## Sync with dotfiles

`zshrc`, `fzf.zsh`, `starship.toml`, `tmux.conf`, `tmux/` and `nvim/` are
shared with the `dotfiles` repo (checked out next to this one). To bring
over changes made there:

```bash
git -C ../dotfiles pull
./check-dotfiles-sync.sh -n   # see what would change
./check-dotfiles-sync.sh      # apply, asking per file
```

The script does a three-way merge against the `dotfiles` commit stored in
`.dotfiles-sync-base`, so changes made only here are kept. When the same
lines changed on both sides, it reports a conflict and leaves the file
alone. Commit `.dotfiles-sync-base` together with the synced files.
`-l` shows where this repo differs from `dotfiles`. Use it to find changes
worth sending back.

The script has tests, which CI runs for every pull request. Run them on Linux
with `bats tests/`.
