---
name: terminal-and-font-preferences
description: "User's terminal stack (Ghostty, zsh + antidote, starship) and font preference (Monaspace Argon; finds narrow fonts like JetBrains Mono and Operator Mono uncomfortable)"
metadata: 
  node_type: memory
  type: user
  originSessionId: 11bda67e-8894-4fda-92cc-3e8bb813ebeb
  modified: 2026-09-05T13:01:01.814Z
---

Terminal stack on the personal Mac, set up 2026-09-05:
- Ghostty 1.3.x, config at ~/.config/ghostty/config. Chose to stay on Ghostty over cmux (vertical tabs) after reviewing it.
- zsh with antidote (static bundle, antidote itself not sourced per shell), plugins: zsh-completions, zsh-syntax-highlighting. Starship prompt configured to mirror old Spaceship setup (time first, "in" dir prefix, no repo truncation).
- No WakaTime shell plugin, per WakaTime's own advice against terminal plugins.

Fonts: prefers wider monospace faces. Monaspace Argon at 14 (Radon as italic, ligatures via ss01-ss09) won an A/B/C test against JetBrains Mono and Operator Mono Lig, both felt too narrow. Argon is also the work-editor font. Owns a licensed Operator Mono + Lig build.

**How to apply:** when suggesting fonts, lead with wide humanist faces (Monaspace, Source Code Pro family); don't re-pitch JetBrains Mono or Operator Mono.

macOS key repeat: KeyRepeat=2, InitialKeyRepeat=15 (set 2026-09-05, confirmed comfortable). Ghostty titlebar tabs and window-save-state confirmed working. zsh cursor lag resolved with zsh-syntax-highlighting kept; no swap to fast-syntax-highlighting needed.
