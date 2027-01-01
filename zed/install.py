#!/usr/bin/env python3
"""Install only the portable Zed settings. Preview unless --apply is supplied."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime

SOURCE = Path(__file__).resolve().parent
CONFIG = Path.home() / '.config' / 'zed'
THEME = 'themes/rex-charcoal-atelier.json'


def unique_keys(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f'Duplicate JSON key {key!r}; resolve it before installing')
        result[key] = value
    return result


def parse_config(text):
    # Match strings first so URLs, escaped quotes and literal commas survive JSONC cleanup.
    string = r'"(?:[^"\\]|\\.)*"'
    text = re.sub(string + r'|//[^\r\n]*|/\*[\s\S]*?\*/',
                  lambda m: m[0] if m[0].startswith('"') else ' ', text)
    text = re.sub(string + r'|,(?=\s*[}\]])', lambda m: '' if m[0] == ',' else m[0], text)
    return json.loads(text, object_pairs_hook=unique_keys)


def merge(local, shared):
    if isinstance(local, dict) and isinstance(shared, dict):
        result = local.copy()
        for key, value in shared.items():
            result[key] = merge(local.get(key), value)
        return result
    return shared


def combine(name, local, shared):
    if name == 'settings.json':
        if not isinstance(local, dict):
            raise ValueError('Expected a settings object')
        # Never re-enable extensions explicitly disabled on a managed machine.
        disabled = local.get('auto_install_extensions') or {}
        for extension in shared['auto_install_extensions']:
            if disabled.get(extension) is False:
                shared['auto_install_extensions'][extension] = False
        return merge(local, shared)
    if name == 'keymap.json':
        if not isinstance(local, list):
            raise ValueError('Expected a list of keymaps')
        # Keep unrelated bindings and replace only matching keys in the same context.
        result = list(local)
        for group in shared:
            for i in reversed(range(len(result))):
                if result[i].get('context') == group['context']:
                    result[i] = merge(result[i], group)
                    break
            else:
                result.append(group)
        return result
    return shared


def plan():
    changes = {}
    for name in ('settings.json', 'keymap.json', THEME):
        path = CONFIG / name
        if path.is_symlink() or path.parent.is_symlink() or CONFIG.is_symlink():
            raise ValueError(f'Refusing to replace a symlink: {path}')
        old = path.read_bytes() if path.exists() else None
        shared = json.loads((SOURCE / name).read_text(encoding='utf-8'), object_pairs_hook=unique_keys)
        local = parse_config(old.decode('utf-8-sig')) if old is not None else None
        updated = combine(name, local, shared) if old is not None else shared
        if local == updated:
            print('Unchanged:', path)
            continue
        print('Update:' if old is not None else 'Create:', path)
        changes[name] = old, (json.dumps(updated, indent=2, ensure_ascii=False) + '\n').encode()
    return changes


def install(changes):
    if not changes:
        return
    root = CONFIG.parent / 'zed-backups'
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    backup = Path(tempfile.mkdtemp(prefix=datetime.now().strftime('%Y%m%d-%H%M%S-'), dir=root))
    print('Backup:', backup)
    created = []
    for name, (old, _) in changes.items():
        if old is None:
            created.append(name)
        else:
            target = backup / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(old)
    (backup / 'created.txt').write_text(''.join(name + '\n' for name in created))
    for name, (old, new) in changes.items():
        path = CONFIG / name
        path.parent.mkdir(parents=True, exist_ok=True)
        if path.is_symlink() or (path.read_bytes() if path.exists() else None) != old:
            raise ValueError(f'{path} changed during installation. Check the backup and retry.')
        with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as temp:
            temp.write(new)
        os.replace(temp.name, path)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--apply', action='store_true', help='install after reviewing the preview')
    mode.add_argument('--dry-run', action='store_true', help='preview only (default)')
    parser.add_argument('--skip-font', action='store_true', help='manage Monaspace separately')
    args = parser.parse_args()
    if sys.platform != 'darwin':
        parser.error('This setup targets macOS.')
    changes = plan()
    folders = [Path.home() / 'Library/Fonts', Path('/Library/Fonts')]
    if not args.skip_font and not any(list(folder.glob('MonaspaceArgon*')) for folder in folders):
        print('Font: brew install --cask font-monaspace')
        if args.apply:
            if not shutil.which('brew'):
                parser.error('Install Homebrew or install Monaspace Argon manually and use --skip-font.')
            subprocess.run(['brew', 'install', '--cask', 'font-monaspace'], check=True)
    if not args.apply:
        print('Preview only. Quit Zed before applying. Changed JSONC files are reformatted without comments.')
        return
    install(changes)
    print('Open Zed to install enabled extensions. Restart after installation if needed.')


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(str(exc))
