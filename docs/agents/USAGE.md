# Usage Guide

How to use the Rulepack system: installation, workflows, commands, and common tasks.

---

## Quick Start

```bash
# 1. Build all packages (fetch + translate + schema engine + transform)
bin/rulepack build

# 2. Install to a platform
bin/rulepack install --target opencode              # user-level
bin/rulepack install --target cursor --project .    # project-level (from project root)

# 3. Verify
bin/rulepack verify --target opencode
```

---

## Installation

### User-Level Platforms

Global installation to home directory or system paths. No `--project` flag needed.

```bash
# OpenCode (rules as symlinks)
bin/rulepack install --target opencode

# Oh My Pi
bin/rulepack install --target oh-my-pi

# Skill agents (vendor skill file)
bin/rulepack install --target crush
bin/rulepack install --target goose
bin/rulepack install --target droid

# Import agents (inject @import lines)
bin/rulepack install --target qwen-code

# Gemini CLI (rules appended to GEMINI.md)
bin/rulepack install --target gemini-cli

# Antigravity (skill-bundle)
bin/rulepack install --target antigravity

# Agents
bin/rulepack install --target agents
```

### Project-Level Platforms

Per-project installation. Run from project root or use `--project PATH`:

```bash
cd /path/to/your/project

# Install to current project (--project optional when run from project root)
bin/rulepack install --target cursor
bin/rulepack install --target windsurf
bin/rulepack install --target github-copilot
bin/rulepack install --target claude-code
bin/rulepack install --target codex

# Or specify explicit project path
bin/rulepack install --target cursor --project /path/to/project
```

**Important**: Uninstall for project-level platforms also requires `--project` to locate files.

---

## Workflows

### Full Cycle (Clean Rebuild)

```bash
# Clean build artifacts, rebuild everything, reinstall
rm -rf build/
bin/rulepack build
bin/rulepack install --target opencode
```

### Development Cycle

```bash
# 1. Edit package source
vim data/packages/<namespace>/<pkgname>/src/00-memory.md

# 2. Rebuild (only changed packages)
bin/rulepack build

# 3. Reinstall affected platforms
bin/rulepack install --target opencode
bin/rulepack install --target cursor --project .

# 4. Verify
bin/rulepack show memory
bin/rulepack verify --target opencode
```

### Multi-Platform Install

```bash
# Install to all user-level platforms
for p in opencode oh-my-pi crush goose droid gemini-cli qwen-code antigravity agents; do
  bin/rulepack install --target $p
done
```

### Dry-Run Preview

Always preview changes before installing:

```bash
bin/rulepack install --target opencode --dry-run
bin/rulepack uninstall --target cursor --project . --dry-run
```

### Install with --rules-to

Choose how rules land on the platform (`--rules-to` accepts `rules_dir` or `rules_file`):

```bash
# (Default) rules_dir — individual symlinked/copied files in the rules directory
bin/rulepack install --target oh-my-pi --rules-to rules_dir

# rules_file — append rules into the platform's single rules file (e.g. AGENTS.md)
bin/rulepack install --target oh-my-pi --rules-to rules_file
```

### Appending to AGENTS.md / GEMINI.md without overwriting

Some platforms read a single rules file (e.g. `AGENTS.md`, `GEMINI.md`). Rulepack can append rules safely using marker-boundary blocks instead of replacing the whole file:

```bash
# Append all rules to the platform rules file
bin/rulepack install --target opencode --rules-to rules_file

# Append a single package without touching the rest of the file
bin/rulepack install memory --target opencode --rules-to rules_file

# Same behavior when a collision occurs on an existing file
bin/rulepack install --target opencode --on-collision append
```

Rulepack wraps each package like this:

```markdown
<!-- rulepack:memory start -->
... rule content ...
<!-- rulepack:memory end -->
```

Re-installing replaces only that package’s block; uninstalling splices it out. Your own content outside the markers is preserved.

### Install with --select

For skill-bundle packages, select specific sub-skills:

```bash
# Interactive selection (TUI)
bin/rulepack install antigravity-skills --target opencode --select

# Non-interactive: specify sub-skills by name
bin/rulepack install antigravity-skills --target opencode --select auth,sql
```

### Surgical install / uninstall

Install or remove individual packages without touching the rest of the platform:

```bash
# Install a single package
bin/rulepack install memory -t opencode
bin/rulepack install memory -t cursor --project .

# Uninstall a single package
bin/rulepack uninstall memory -t opencode
bin/rulepack uninstall memory -t cursor --project .
```

### Install with --on-collision

Control what happens when a file already exists:

```bash
# Default: stop and report
bin/rulepack install --target opencode --on-collision stop

# Skip conflicting files and continue
bin/rulepack install --target opencode --on-collision ignore

# Replace files, generating a surgical backup
bin/rulepack install --target opencode --on-collision overwrite

# Append rules using marker boundary blocks
bin/rulepack install --target opencode --on-collision append
```

---

## Commands

### build

Build all packages from source.

```bash
bin/rulepack build              # Build all
bin/rulepack build --timing     # Build with timing output
```

**Output**: `build/<platform>/` artifacts, `build/index.yaml`, `build/catalog.json`

### install

Install packages to a target platform.

```bash
bin/rulepack install [package] --target <platform|all> [options]

Options:
  --dry-run                Show what would be installed (no changes)
  --check                  Verify installed state matches index (exit 0 if OK)
  --project PATH           Project root for project-level platforms
  --force                  Allow downgrades (overrides version check)
  --needed                 Skip already-installed packages
  --select <names>         Comma-separated sub-skill names for skill-bundle
  --on-collision <mode>    Collision handling: stop|ignore|overwrite|append
  --rules-to <rules_dir|rules_file>  Rules install mode (files dir, or append)
  --locked                 Enforce the lockfile (fail on unpinned versions)
```

**Examples**:
```bash
# Install all packages to user-level platform
bin/rulepack install --target opencode

# Install to project-level platform
bin/rulepack install --target cursor --project .

# Preview changes
bin/rulepack install --target opencode --dry-run

# Install only specific sub-skills from a skill-bundle
bin/rulepack install antigravity-skills --target opencode --select auth,sql

# Force downgrade
bin/rulepack install --target opencode --force
```

**Upgrades & Downgrades**:
- Re-installing automatically upgrades if the candidate version is newer (higher epoch → pkgver → pkgrel).
- Downgrades are blocked by default to prevent accidental rollbacks.
- Use `--force` to allow a downgrade.

### uninstall

Remove packages from a platform.

```bash
bin/rulepack uninstall [package] --target <platform|all> [options]

Options:
  --dry-run        Show what would be removed (no changes)
  --project PATH   Project root for project-level platforms
```

### Pacman-Style Shortcuts

The aliases replace the command word (`-S` install · `-R` uninstall · `-Qk` verify · `-F` fix · `-Q` query):

```bash
bin/rulepack -S --target opencode              # Install (same as: install --target opencode)
bin/rulepack -R --target opencode              # Uninstall (same as: uninstall --target opencode)
bin/rulepack -Qk --target opencode             # Verify (same as: verify --target opencode)
bin/rulepack -F --target opencode              # Fix (same as: fix --target opencode)
bin/rulepack -Q ls                             # Query (same as: query ls)
```

### query / list / show / search

Inspect the package database.

```bash
# List all packages
bin/rulepack list
bin/rulepack query ls

# Show package details
bin/rulepack show memory

# Search by tag
bin/rulepack search security

# List installed packages on a platform
bin/rulepack query installed opencode

# List available platforms
bin/rulepack platforms
```

### verify

Comprehensive index-disk reconciliation:

```bash
bin/rulepack verify --target opencode
bin/rulepack -Qk --target opencode
```

Detects drift between index and actual disk state, reports orphans and mismatches.

### fix

Automated repair of drift:

```bash
bin/rulepack fix --target opencode
bin/rulepack -F --target opencode
bin/rulepack fix --target opencode --auto    # Non-interactive
```

Clears broken records, reinstalls missing packages, removes orphans.

### audit

Audit PKGBUILD descriptors for schema compliance:

```bash
bin/rulepack audit               # Basic audit
bin/rulepack audit --strict       # Strict mode (partial platform coverage fails)
bin/rulepack audit --format json  # Machine-readable output
```

### lock

Pin packages for reproducible installs. The lockfile (`rulepack.lock`) anchors to the working directory:

```bash
bin/rulepack lock                          # Show lockfile status
bin/rulepack lock memory shell             # Pin packages (version + source hash from build/index.yaml)
bin/rulepack lock --remove memory          # Unpin a package
bin/rulepack install --locked -t opencode  # Only install pinned, matching versions
```

With `--locked`, a package whose version or source hash does not match its pin — or that is not pinned at all — is skipped and reported as a failure (`exit 1`), dry-runs included.

---

## Uninstall

Uninstall removes packages from a platform and cleans up:

```bash
# User-level
bin/rulepack uninstall --target opencode
bin/rulepack uninstall --target goose

# Project-level (must specify project)
cd /my/project
bin/rulepack uninstall --target cursor --project .
```

**What gets removed:**
- **directory**: symlinks/files from `rules_dir`/`skills_dir`
- **import**: `@import` lines are NOT automatically removed (manual edit required — future enhancement)
- **skill**: vendor skill file deleted; index cleaned
- **agent**: agent directory removed; index cleaned

**Idempotent**: Safe to run multiple times; missing artifacts are ignored.

---

## Adding a New Package

### 1. Create Package Directory

```bash
mkdir -p data/packages/my-rule/src
```

### 2. Write Source File

`data/packages/my-rule/src/00-my-rule.md`:
```markdown
# My Rule

Some content here.
```

### 3. Write PKGBUILD

`data/packages/my-rule/PKGBUILD`:
```yaml
---
pkgname: my-rule
pkgver: '1.0.0'
pkgdesc: My custom rule
arch: any
pkg_type: rule
order: 0

source:
  - type: local
    path: src/00-my-rule.md

targets:
  - platform: opencode
    format: directory
    output: 00-my-rule.md
    install:
      type: symlink
```

> **Note**: `targets:` is optional — omitted or partial entries are auto-expanded to all 14 platforms from the registry and `pkg_type`. See [Reference](REFERENCE.md) for the full target schema.

### 4. Build

```bash
bin/rulepack build
```

### 5. Install

```bash
bin/rulepack install --target opencode
```

### 6. Verify

```bash
bin/rulepack show my-rule
bin/rulepack verify --target opencode
```

---

## Troubleshooting

### "No build index found"

```bash
bin/rulepack build
```

### "Platform not found"

```bash
bin/rulepack platforms
```

Ensure the platform ID matches exactly (e.g., `opencode`, not `OpenCode`).

### "PKGBUILD not found"

Check that `data/packages/<name>/PKGBUILD` exists. Run `bin/rulepack build` from repo root.

### "Path traversal not allowed"

Custom transformer or source paths must resolve within the repository root.

### "Checksum mismatch"

Run `bin/rulepack build` to rebuild.

### "No target for platform, skipping"

The package has no target defined for the requested platform. Check the PKGBUILD `targets:` section.

---

## Logs

All operations log to `build/install.log`. Check logs for detailed error messages.

---

## Output Formats & Exit Codes

All Result-producing commands accept `--format text|json|yaml|jsonl` (including the local commands — status, catalog, remote, lock, init-hooks — which previously printed plain text only):

- `text` — human-readable (default). Narration streams live via events; the Result renders through the Reporter.
- `json` / `yaml` — the full Result envelope (`status`, `data`, `errors`, `messages`).
- `jsonl` — one JSON object per event plus a final `{"event":"result",...}` line. Ideal for piping into `jq`.

Text output is byte-stable: each command declares which renderer prints its Result data (`Result#view`), so nothing is inferred from data shape. `rulepack outdated [platform]` now also accepts the platform as a positional argument, matching its documented usage.

**Exit codes (uniform across all commands):**

| Code | Meaning |
|---|---|
| `0` | Success |
| `1` | Partial (drift found, some packages/platforms failed, outdated packages exist, upstream changes available) **or** outright failure |

So `rulepack verify` exits 1 when drift exists, `rulepack outdated` exits 1 when updates exist, and `rulepack build` exits 1 if any package failed — script-friendly and consistent.

**Headless/automation flags:**

- `--yes` / `--noconfirm` — auto-confirm every prompt (uninstall confirmation, fix orphan removal, install collisions resolve as overwrite). Per-command equivalents still work: `--auto` (fix), `--force` (uninstall).
- `--quiet` / `-q` — silent on success in text mode (errors and failures still render). Machine formats (`json`/`yaml`/`jsonl`) keep their envelope.
- Parser errors (invalid `--format`, missing option values) honor the requested `--format` instead of always printing plain text to stderr.
- `help --format json` emits only the envelope, not the text help.
- `build --dry-run` is rejected: build rewrites `build/`, so the flag would be a silent no-op. Use `install`/`uninstall --dry-run` to preview deployment.
- Prompts never fire in pipes or when `CI` is set, even on a tty; the TUI sub-skill selector installs everything when non-interactive (use `--select <names>` to choose).

---

## See Also

- [Architecture](ARCHITECTURE.md) — System design
- [Platforms](PLATFORMS.md) — Platform reference
- [Reference](REFERENCE.md) — PKGBUILD schema, index format
- [Transforms](TRANSFORMS.md) — Transformer/translator docs
