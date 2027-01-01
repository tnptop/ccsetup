# Zed on macOS

This folder is standalone. Use a checkout of `ccsetup/zed` or an extracted copy of just this folder. The parent `install.sh` is not involved. Tested against Zed 1.33 settings. Requires Python 3.9+ and Zed. Quit Zed before applying.

```sh
python3 install.py --dry-run
python3 install.py --apply
```

- If needed, the installer uses Homebrew to install the `font-monaspace` cask. If your company manages fonts or you don't use Homebrew, install Monaspace Argon via Font Book and pass `--skip-font`.
- Open Zed. Zed downloads Lucide Icons, HTML and Emmet via `auto_install_extensions` on startup. Allow time for this and restart if necessary. The installer respects explicit `false` entries. If downloads are restricted, use your approved extension source. Select **Lucide Night** and **Rex — Charcoal Atelier** if necessary. Rex itself is not required.
- The installer never signs in, starts servers, installs models or changes the work Mac's agent permissions, network grants, model, shell, diagnostics reporting or update policy. It disables usage metrics, edit-prediction training collection and blanket workspace trust. Work policy takes precedence: review `settings.json` before applying.

## What changes

Shared settings win at matching keys in `~/.config/zed/settings.json`. Other keys, including machine-specific settings nested in `agent`, are retained. Shared keybindings win for matching keys in the last identical context in `keymap.json`; other bindings are preserved. Existing conflicting bindings in different contexts may still take precedence. The custom theme file is copied to `themes/rex-charcoal-atelier.json`. No symlinks or ongoing sync. Reapply after updating the shared files. Running twice with no changes does not rewrite the configuration.

The preview lists file-level actions, not setting values. Changed files are written as standard JSON: comments and trailing commas do not carry over. Invalid JSONC, duplicate keys and symlinked targets stop installation. Quit Zed first to avoid concurrent changes.

**Restore:** the installer prints a private backup directory under `~/.config/zed-backups/`. With Zed quit, copy the saved files back to the corresponding locations under `~/.config/zed/`. `created.txt` lists files that did not exist before; remove only those you no longer want. This does not uninstall fonts or extensions. Never share the backups.

## Shortcuts

Use consecutive keys in Vim Normal mode. `Space e` explorer, `Space f f` or `Space Space` files, `Space s g` or `Space /` search, `Space g g` Git, `Space w` save, `Space q` or `Space b d` close, `Space v` split right, `Space s h` split down, `Space c a` actions, `Space c r` rename. `j k` exits Insert mode.

## Maintenance

Edit the portable files here, not a wholesale export of your local settings. Never copy agent permissions, local endpoints, credentials, user paths or session data into this folder. Run `python3 test_install.py` on macOS. Tests use disposable home directories and skip Homebrew. The shared files are plain copies; use your normal Git review workflow for this folder only.
