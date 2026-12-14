# Rulepack — PKGBUILD-based Agent Rule Manager

## An Elegant Tool For A More Civilized Age

Package-based rule management for AI coding agents, inspired by PKGBUILD/pacman.

> **For developers**: See [AGENTS.md](AGENTS.md) for architecture, creating packages, pipeline details, testing, and
> project status.

## What Is This?

A **PKGBUILD-inspired package manager** for agent rules and skills:

- **Package format**: Each rule/skill is a package with a `PKGBUILD` descriptor
- **Build pipeline**: 4-stage sequential pipeline (Fetch → Translate via Registry → Schema Engine → Transform via
  Registry) driven by platform defaults in `data/registry/platforms.yaml`
- **Multi-platform**: One source → multiple target platforms (OpenCode, Crush, Gemini CLI, etc.)
- **Change detection**: SHA256 checksums track source and built artifacts
- **Index database**: `data/index.yaml` tracks package state, versions, and installations

## Quick Start

```bash
# Build
bin/rulepack build                                 # Build for all registered platforms
bin/rulepack build -t opencode                     # Build only for a specific target platform
bin/rulepack build -t cursor,opencode              # Build for multiple target platforms
bin/rulepack build --timing                        # Build with stage timing breakdown

# Check upstream for new versions (git-sourced packages)
bin/rulepack bump                                  # Check all packages
bin/rulepack bump vibe-security                    # Check single package
bin/rulepack bump --apply                          # Auto-update PKGBUILDs + rebuild

# Install to a user-level platform (Zero Assumptions: target is mandatory)
bin/rulepack install --target opencode              # Install all built packages
bin/rulepack install memory --target opencode       # Install single package
bin/rulepack install memory -t opencode --dry-run   # Dry run preview
bin/rulepack install vibe-security -t opencode --select # Interactive sub-skill selection
bin/rulepack install -t opencode --on-collision overwrite # Handle existing target file collisions

# Pacman command shortcuts (-S install · -R uninstall · -Qk verify · -F fix · -Q query)
bin/rulepack -S --target opencode                    # Same as: install --target opencode
bin/rulepack -S memory -t opencode                   # Same as: install memory -t opencode

# Install to a project-level platform
bin/rulepack install --target cursor --project .    # Install to current project directory
bin/rulepack install memory -t cursor --project /path/to/project

# Global Sync (Install all packages to all user-level platforms)
bin/rulepack install --target all

# Rules installation mode (--rules-to)
bin/rulepack install -t opencode --rules-to rules_dir    # (Default) Symlinks rules to rules/ directory
bin/rulepack install -t opencode --rules-to rules_file   # Appends rules into AGENTS.md / GEMINI.md

# Verify installed packages and integrity (verify or -Qk)
bin/rulepack verify --target opencode               # Verify all packages on opencode
bin/rulepack -Qk memory -t opencode                  # Same as: verify memory -t opencode

# Repair drift (fix or -F)
bin/rulepack fix --target opencode                  # Repair any modified/missing files
bin/rulepack -F memory -t opencode                   # Same as: fix memory -t opencode

# Check for outdated installs or available upgrades
bin/rulepack outdated -t opencode                   # Compare installed versions to build index
bin/rulepack outdated -t opencode --format json     # Machine-readable output

# Audit package descriptors for integrity & platform coverage
bin/rulepack audit                                  # Audit all packages
bin/rulepack audit --strict                         # Strict audit (requires explicit platform targets)
bin/rulepack audit --target opencode                # Target-specific platform audit
bin/rulepack audit --format json                    # Machine-readable JSON output

# Uninstall from platforms (uninstall or -R)
bin/rulepack uninstall --target opencode            # Uninstall all packages from opencode
bin/rulepack -R memory -t cursor --project .           # Same as: uninstall memory -t cursor --project .

# Query database
bin/rulepack query show memory                      # Show package details
bin/rulepack query search security                  # Search packages by tag or keyword
bin/rulepack query installed opencode               # Show installed packages & orphan items

# Git pre-commit hook setup
bin/rulepack init-hooks                             # Run PKGBUILD audit automatically on commit
```

## Typical Workflow

### First-time setup

```bash
git clone https://github.com/ozgurulukir/agent-rule-sync.git
cd agent-rule-sync
bundle install
bin/rulepack build
```

### Daily user-level workflow

```bash
# 1. Build the current package set
bin/rulepack build

# 2. Preview what would be installed
bin/rulepack install --target opencode --dry-run

# 3. Install or refresh rules/skills on your platform(s)
bin/rulepack install --target opencode

# 4. Check what you have installed
bin/rulepack query installed opencode

# 5. Detect drift, missing files, or manual changes
bin/rulepack verify --target opencode

# 6. If anything drifted, repair it
bin/rulepack fix --target opencode

# 7. Check if newer package versions exist in the build
bin/rulepack outdated -t opencode
```

### Surgical installs

You don’t have to install everything. Pick exactly what you need:

```bash
# Install a single package
bin/rulepack install memory --target opencode

# Install only selected sub-skills from a skill bundle
bin/rulepack install antigravity-skills --target opencode --select llm-evaluation,prompt-engineer
```

### Project-level workflow

```bash
# Install rules/skills into the current project (e.g. Cursor, Windsurf, Claude Code)
bin/rulepack install --target cursor --project .
bin/rulepack verify --target cursor --project .
bin/rulepack fix --target cursor --project .
```

### Git-sourced packages

For packages that fetch from upstream git repos, periodically check for updates:

```bash
bin/rulepack bump              # See what's new
bin/rulepack bump --apply      # Update PKGBUILD versions and rebuild
```

### Validation

```bash
# Audit all PKGBUILD descriptors before committing
bin/rulepack audit --strict

# Install the pre-commit hook so this runs automatically
bin/rulepack init-hooks
```

### Uninstall

```bash
# Remove everything Rulepack installed from a platform
bin/rulepack uninstall --target opencode

# Remove a single package
bin/rulepack uninstall memory --target opencode
```

### Personal/local-only packages

Create your own private packages under `data/packages/local/`. This directory is ignored by Git, so your personal
rules/skills stay on your machine and are never pushed to the shared repository.

## Project Structure

```text
rulepack/
├── bin/rulepack              # CLI entry point
├── lib/rulepack/             # Library modules (77 .rb files)
│   ├── common.rb             # Explicit composition root (scoped Paths/UI contexts; no facade)
│   ├── installer.rb          # Installer orchestrator (split via InstallPlan + InstallExecute)
│   ├── cli_parser.rb         # Unified command-line argument parser
│   ├── build.rb              # Build orchestrator (delegates to loader/per-pkg/writer)
│   ├── build_loader.rb       # PKGBUILD discovery, loading, and validation
│   ├── build_per_pkg.rb      # Per-package fetch + pipeline + checksum loop
│   ├── build_writer.rb       # Writes build/index.yaml and build/catalog.json
│   ├── schema_engine.rb      # Centralized dynamic formatting and emoji/bullet normalizer
│   ├── schema_migration.rb   # data/index.yaml version-migration (idempotent while-loop, v1→v2→v3)
│   ├── cache.rb              # Build cache with LRU eviction and configurable MB limit
│   ├── verify.rb             # Verification/drift namespace
│   ├── fix.rb                # Drift self-healing namespace
│   ├── uninstaller.rb        # Surgical uninstallation namespace
│   ├── query.rb              # Frozen COMMANDS dispatch table; 10 cmds + 10 aliases via send()
│   ├── lib/                  # Decomposed installer components
│   │   ├── transaction.rb    # Backups, journals, and atomic rollbacks
│   │   ├── install_handlers.rb # Link/copy/marker append low-level handlers
│   │   ├── skill_bundle.rb   # Sub-skills selection, caching, and manifest audits
│   │   └── tui_selector.rb   # Multi-select terminal draws and keyboard prompts
│   └── ... (logging, backup, version, source, transform, validation,
│             platform, aggregate, translate, generate-catalog,
│             install CLI, uninstall CLI, fix CLI, outdated, reporter)
├── data/                     # Single Source of Truth (SSOT)
│   ├── packages/             # Package definitions (upstream/ = tracked shared · local/ = git-ignored personal)
│   ├── registry/platforms.yaml  # 14 platform configurations
│   ├── platforms/            # Format profiles (informational)
│   ├── translators/          # Custom translation layers (6 translators)
│   ├── transformers/         # Custom transform filters
│   └── index.yaml            # Master package database (schema v3.0)
├── build/                    # Build artifacts (generated)
├── test/                     # Test suite (minitest — `bundle exec rake summary` for live counts)
├── docs/agents/              # Developer reference (ARCHITECTURE, PLATFORMS, REFERENCE, TRANSFORMS)
├── Rakefile
├── README.md
└── AGENTS.md
```

## Supported Platforms (14 agents)

| Agent | Type | Scope | Config Location | Install Command |
|-------|------|-------|-----------------|-----------------|
| [OpenCode](docs/agents/platforms/opencode.md) | directory | user | `~/.config/opencode/rules/` or `AGENTS.md` | `bin/rulepack install --target opencode` |
| [Oh My Pi](docs/agents/platforms/oh-my-pi.md) | directory | user | `~/.omp/agent/rules/` or `AGENTS.md` | `bin/rulepack install --target oh-my-pi` |
| [Crush](docs/agents/platforms/crush.md) | skill | user | `~/.config/crush/crush.md` | `bin/rulepack install --target crush` |
| [Goose](docs/agents/platforms/goose.md) | skill | user | `~/.local/share/goose/goose.md` | `bin/rulepack install --target goose` |
| [Droid](docs/agents/platforms/droid.md) | skill | user | `~/.factory/AGENTS.md` | `bin/rulepack install --target droid` |
| [Gemini CLI](docs/agents/platforms/gemini-cli.md) | directory | user | `~/.gemini/GEMINI.md` | `bin/rulepack install --target gemini-cli` |
| [Qwen Code](docs/agents/platforms/qwen-code.md) | import | user | `~/.config/qwen/config.yaml` | `bin/rulepack install --target qwen-code` |
| [Cursor](docs/agents/platforms/cursor.md) | directory | project | `.cursor/rules/` | `bin/rulepack install --target cursor --project .` |
| [Windsurf](docs/agents/platforms/windsurf.md) | directory | project | `.windsurf/rules/` | `bin/rulepack install --target windsurf --project .` |
| [GitHub Copilot](docs/agents/platforms/github-copilot.md) | import | project | `.github/copilot-instructions.md` | `bin/rulepack install --target github-copilot --project .` |
| [Claude Code](docs/agents/platforms/claude-code.md) | directory | project | `.claude/rules/` | `bin/rulepack install --target claude-code --project .` |
| [Codex CLI](docs/agents/platforms/codex.md) | skill | project | `AGENTS.md` | `bin/rulepack install --target codex --project .` |
| [Antigravity](docs/agents/platforms/antigravity.md) | directory | user | `~/.gemini/GEMINI.md` | `bin/rulepack install --target antigravity` |
| [Agents](docs/agents/platforms/agents.md) | directory | user | `~/.agents/rules/` | `bin/rulepack install --target agents` |

**Scope**: `user` = global (home directory), `project` = per-project (requires `--project` flag)

**Agent support**: 5 platforms support `format: agent` packages via their `agents_dir` — OpenCode, Oh My Pi, Cursor,
Windsurf, Claude Code. See [AGENTS.md](AGENTS.md) and [docs/agents/REFERENCE.md](docs/agents/REFERENCE.md) for details.

## Agent Packages

Agent packages (`pkg_type: agent`) install custom agent definitions to platform-specific agent directories. The build
pipeline automatically translates agent files to each platform's expected format:

- **OpenCode**: YAML frontmatter injected via `agent_to_opencode.rb`
- **Cursor**: `agent.json` manifest generated from PKGBUILD `agent_config` field via `agent_to_cursor.rb`
- **Claude Code**: Section schema added via `agent_to_claude_code.rb`
- **Oh My Pi / Windsurf**: Plain markdown copied as-is (auto-discovered)

Example — install the Ruby type signature agent:

```bash
bin/rulepack build
bin/rulepack install ruby-update-signatures --target oh-my-pi
bin/rulepack install ruby-update-signatures --target opencode
bin/rulepack install ruby-update-signatures --target cursor --project /path/to/project
```

## Interactive Sub-skill Selection

When installing a skill-bundle with 2-150 sub-skills in a real terminal, Rulepack shows an interactive selection menu
(TUI):

```text
┌──────────────────────────────────────────────────────────┐
│  Rulepack Interactive Selector: cc-skills-golang          │
└──────────────────────────────────────────────────────────┘
  Use [↑/↓] (or j/k) to Navigate, [Space] to Toggle, [Enter] to Confirm
  Press [a] for All, [n] for None, [i] to Invert, [q] to Quit

▸ ⬢ [x] golang-benchmark  — golang-benchmark
  ⬢ [x] golang-cli — golang-cli
  ⬢ [x] golang-code-style — golang-code-style
```

- `Space` — Toggle individual sub-skills
- `a` — Select all
- `n` — Deselect all
- `i` — Invert selection
- `Enter` — Confirm and install selected sub-skills
- Only in a real TTY; pipes/CI skip the menu and install all sub-skills
- Use `--select <names>` to skip the menu entirely:

```bash
bin/rulepack install antigravity-skills --target opencode --select llm-evaluation,prompt-engineer
```

## Query Tool

```bash
# Top-level shortcuts
bin/rulepack list              # List all packages
bin/rulepack show <pkgname>    # Show package details
bin/rulepack search <tag>      # Search packages by tag
bin/rulepack platforms         # List available platforms

# Canonical query subcommand (full feature set)
bin/rulepack query list-packages              # List all packages with metadata
bin/rulepack query show <pkgname>             # Show detailed package info
bin/rulepack query search <keyword>           # Search packages by name/description/tags
bin/rulepack query installed crush                  # Show installed packages for a platform
bin/rulepack query orphans                    # List orphaned packages
bin/rulepack query provides <capability>      # Show packages providing a capability
```

## Validation & Auditing

```bash
bin/rulepack audit                            # Audit all PKGBUILD descriptors (highly recommended)
bin/rulepack audit --strict                   # Strict audit (warn/error on partial platform coverage)
bin/rulepack install --target opencode --dry-run       # Preview changes
bin/rulepack uninstall --target opencode --dry-run      # Preview removal
bin/rulepack install --check --target opencode        # Verify installed state
rm -rf build/ && bin/rulepack build            # Full rebuild
```

## Version Management & Upgrades

Packages use pacman-inspired versioning: `epoch:pkgver-pkgrel`.

- **epoch** (default 0): Overrides versioning scheme changes
- **pkgver** (string): Upstream version
- **pkgrel** (default 1): Package release increment

**Upgrade**: Automatic on re-install if newer version detected.
**Downgrade**: Blocked by default; use `--force` to allow.

## Git Pre-Commit Hook

Install the pre-commit hook to automatically run strict audits before every git commit:

```bash
bin/rulepack init-hooks
```

This ensures no broken package descriptors (`PKGBUILD`) or platform schema violations escape into your shared
repository.

## Local Registry Overrides

You can override target platform settings locally (e.g. custom installation paths for Cursor or Windsurf) without
modifying the shared `data/registry/platforms.yaml` file.

Create a file named `.rulepack.local.yaml` in your project root or `~/.config/rulepack/config.yaml` in your user home:

```yaml
platforms:
  cursor:
    base_path: "/my/custom/cursor-rules-directory"
```

This configuration will be merged automatically into the platforms registry at runtime.

## Git HTTP Fallback

If `git` is not installed on the system, or if a `git clone` fails due to network/firewall constraints, Rulepack
automatically falls back to an HTTP tarball download. It parses the Git URL, downloads the appropriate branch/ref as a
`.tar.gz` archive using Ruby's core HTTP client, and extracts it directly using standard library tools, maintaining a
seamless, zero-dependency environment.

## Environment Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `RULEPACK_MAX_REDIRECTS` | `3` | Maximum HTTP redirects for URL source fetches |
| `RULEPACK_READ_TIMEOUT` | `30` | HTTP read timeout in seconds |
| `RULEPACK_CACHE_DIR` | `cache` | Cache directory name under project root |
| `RULEPACK_GIT_DEPTH` | `1` | Git shallow clone depth |
| `RULEPACK_LOG_LEVEL` | `info` | Log level filtering (`error`, `warn`, `info`, `debug`) |
| `RULEPACK_CACHE_MAX_MB` | `500` | Source-cache size limit in MB (LRU eviction) |

## License

MIT
