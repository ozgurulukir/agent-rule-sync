# frozen_string_literal: true

# Install Plan — Decision-making and pre-execution logic for package installation.
#
# Extracted from installer.rb (P-A: split 822 LOC installer into focused modules).
# Responsibilities:
#   - Per-package install vs skip decision (version comparison, --needed, --select)
#   - Index record management (ensure_package_in_index, EXCLUDE_KEYS)
#   - Platform/path resolution helpers
#   - Vendor-skill presence check

require 'pathname'
require 'json'
require_relative 'common'

module Rulepack
  module InstallPlan
    module_function

    # ─── Platform / path resolution ────────────────────────────────────────────────

    def warn_prerequisites(platform_id, platform_cfg, quiet)
      missing = Rulepack::Common.check_prerequisites(platform_cfg)
      return if missing.empty?

      Rulepack::Common.log_warn "Platform #{platform_id} may require: #{missing.join(', ')}" unless quiet
    end

    def resolve_install_base_path(platform_cfg, project_arg)
      project_root = Rulepack::Common.project_root_for(platform_cfg, project_arg)
      project_root || Pathname.new(Rulepack::Path.expand_user_path(platform_cfg[:base_path]))
    end

    def filter_targets_for_platform(pkgdata, platform_id)
      pkgdata[:targets]&.select { |t| t[:platform] == platform_id } || []
    end

    # ─── Version comparison and install decision ───────────────────────────────────

    def should_install_or_upgrade?(pkgname, pkgdata, ctx)
      pkg_index = ctx.index[:packages][pkgname] || { installed: [] }
      existing_records = (pkg_index[:installed] || []).select { |r| r[:platform] == ctx.platform_id }
      return true if existing_records.empty?

      # Forced reinstall (fix path): decision-only bypass — no uninstall step,
      # install handlers replace content. Skips the version-compare entirely.
      if existing_records.any? && ctx.force_packages&.include?(pkgname.to_s)
        Rulepack::Common.log "  ↻ #{pkgname} forced reinstall" unless ctx.quiet
        return true
      end

      existing = existing_records.first
      cmp = Rulepack::Common.compare_versions(
        pkgdata[:pkgver], existing[:version],
        epoch1: pkgdata[:epoch] || 0, epoch2: existing[:epoch] || 0,
        pkgrel1: pkgdata[:pkgrel] || 1, pkgrel2: existing[:pkgrel] || 1
      )

      case cmp
      when 0
        if ctx.needed_mode
          unless ctx.quiet
            ver = Rulepack::Common.format_version(pkgdata[:epoch], pkgdata[:pkgver], pkgdata[:pkgrel])
            Rulepack::Common.log "  ↺ #{pkgname} #{ver} already installed (--needed)"
          end
          return false
        end

        targets = Array(pkgdata[:targets])
        has_skill_bundle = targets.any? { |t| t[:platform] == ctx.platform_id && t[:format] == 'skill-bundle' }
        if ctx.select_list && has_skill_bundle
          ver = Rulepack::Common.format_version(pkgdata[:epoch], pkgdata[:pkgver], pkgdata[:pkgrel])
          Rulepack::Common.log "  🔄 Re-installing #{pkgname} #{ver} (--select specified)"
          uninstall_single_package_from_index!(ctx.index, pkgname, ctx.platform_id, project_root: ctx.project_root, ctx: ctx) unless ctx.dry_run
          true
        elsif !ctx.select_list && has_skill_bundle
          # Same version + same source content already on disk: reinstalling
          # would uninstall/recreate the whole bundle for no change. The
          # installed manifest's source_sha256 (written at install time)
          # is the fingerprint; old manifests without it fall through to
          # the one-time reinstall below.
          if skill_bundle_up_to_date?(pkgdata, ctx)
            unless ctx.quiet
              ver = Rulepack::Common.format_version(pkgdata[:epoch], pkgdata[:pkgver], pkgdata[:pkgrel])
              Rulepack::Common.log "  ↺ #{pkgname} already installed (#{ver})"
            end
            return false
          end
          ver = Rulepack::Common.format_version(pkgdata[:epoch], pkgdata[:pkgver], pkgdata[:pkgrel])
          Rulepack::Common.log "  🔄 Restoring #{pkgname} #{ver} all sub-skills"
          uninstall_single_package_from_index!(ctx.index, pkgname, ctx.platform_id, project_root: ctx.project_root, ctx: ctx) unless ctx.dry_run
          true
        else
          unless ctx.quiet
            ver = Rulepack::Common.format_version(pkgdata[:epoch], pkgdata[:pkgver], pkgdata[:pkgrel])
            Rulepack::Common.log "  ↺ #{pkgname} already installed (#{ver})"
          end
          false
        end
      when 1
        unless ctx.quiet
          old_v = Rulepack::Common.format_version(existing[:epoch], existing[:version], existing[:pkgrel])
          new_v = Rulepack::Common.format_version(pkgdata[:epoch], pkgdata[:pkgver], pkgdata[:pkgrel])
          Rulepack::Common.log "  🔄 Upgrading #{pkgname} #{old_v} → #{new_v}"
        end
        uninstall_single_package_from_index!(ctx.index, pkgname, ctx.platform_id, project_root: ctx.project_root, ctx: ctx) unless ctx.dry_run
        true
      else
        handle_downgrade(pkgname, pkgdata, existing, ctx)
      end
    end

    # True when the installed skill-bundle manifest already carries the
    # candidate source_sha256. ctx.platform_cfg/base_path are set by
    # InstallExecute before should_install_or_upgrade? runs; every nil
    # (no cfg, no skills_dir, no target_dir, missing/unparseable manifest)
    # falls through to a reinstall.
    def skill_bundle_up_to_date?(pkgdata, ctx)
      candidate_sha = pkgdata[:source_sha256] || pkgdata['source_sha256'] ||
                      pkgdata.dig(:checksums, :source) || pkgdata.dig('checksums', 'source')
      return false if candidate_sha.nil? || candidate_sha.to_s.empty?
      return false unless ctx.platform_cfg && ctx.base_path

      skills_dir = ctx.platform_cfg[:skills_dir] || ctx.platform_cfg['skills_dir']
      return false if skills_dir.nil? || skills_dir.to_s.empty?

      target = Array(pkgdata[:targets]).find do |t|
        t[:platform].to_s == ctx.platform_id.to_s && t[:format].to_s == 'skill-bundle'
      end
      return false unless target

      target_dir = (target[:install] || {})[:target_dir] || (target[:install] || {})['target_dir']
      return false if target_dir.nil? || target_dir.to_s.empty?

      manifest_path = ctx.base_path.join(skills_dir.to_s, target_dir.to_s, 'manifest.json')
      return false unless manifest_path.exist?

      JSON.parse(manifest_path.read)['source_sha256'] == candidate_sha
    rescue StandardError
      false
    end

    def handle_downgrade(pkgname, pkgdata, existing, ctx)
      if ctx.force_mode
        unless ctx.quiet
          old_v = Rulepack::Common.format_version(existing[:epoch], existing[:version], existing[:pkgrel])
          new_v = Rulepack::Common.format_version(pkgdata[:epoch], pkgdata[:pkgver], pkgdata[:pkgrel])
          Rulepack::Common.log_warn "Downgrade forced for #{pkgname}: #{old_v} → #{new_v}"
        end
        uninstall_single_package_from_index!(ctx.index, pkgname, ctx.platform_id, project_root: ctx.project_root, ctx: ctx) unless ctx.dry_run
        true
      else
        old_v = Rulepack::Common.format_version(existing[:epoch], existing[:version], existing[:pkgrel])
        new_v = Rulepack::Common.format_version(pkgdata[:epoch], pkgdata[:pkgver], pkgdata[:pkgrel])
        unless ctx.quiet
          Rulepack::Common.log_error "Downgrade detected for #{pkgname}: installed #{old_v}, candidate #{new_v}"
          Rulepack::Common.log_error 'Use --force to allow downgrade'
        end
        # Recorded in dry-run too: a preview must not report success for a
        # package a real install would refuse to touch.
        Rulepack::InstallExecute.record_failure(
          ctx, pkgname.to_s, :downgrade_detected,
          "Downgrade detected for #{pkgname}: installed #{old_v}, candidate #{new_v}; use --force to allow downgrade"
        )
        false
      end
    end

    # ─── Index management ─────────────────────────────────────────────────────────

    EXCLUDE_KEYS = [:installed, :status, :source_dir, :source_sha256].freeze

    def ensure_package_in_index(index, pkgname, pkgdata, dry_run: false)
      return if dry_run
      pkg_index = index[:packages][pkgname] ||= {}
      pkg_index[:installed] ||= []
      pkg_index.merge!(pkgdata.reject { |k, _| EXCLUDE_KEYS.include?(k) })
    end

    # ─── Vendor skill presence check ──────────────────────────────────────────────

    def check_vendor_skill_present(platform_cfg, base_path)
      vendor_path = base_path.join(platform_cfg[:skill_file])
      unless vendor_path.exist?
        Rulepack::Common.log_error "Vendor skill missing: #{vendor_path}"
        raise Rulepack::StateError, 'Vendor skill missing'
      end
      Rulepack::Common.log "  ✓ Vendor skill present and readable: #{vendor_path}"
    end

    # ─── Uninstall helper ─────────────────────────────────────────────────────────

    def uninstall_single_package_from_index!(index, pkgname, platform_id, project_root: nil, ctx: nil)
      Rulepack::InstallHelpers.uninstall_packages(index, platform_id, dry_run: false,
                                                                   project_root: project_root,
                                                                   specific_packages: [pkgname],
                                                                   ctx: ctx).include?(pkgname)
    end

    # ─── Platform config helper ───────────────────────────────────────────────────

    def platform_cfg_for(platform_id)
      registry = Rulepack::Common.load_platform_registry
      Rulepack::Common.platform_config(platform_id, registry)
    rescue StandardError => e
      raise ArgumentError, "Unknown or misconfigured platform: #{platform_id} (#{e.class}: #{e.message})"
    end

    # ─── Project root helper ──────────────────────────────────────────────────────

    def project_root_for(platform_cfg, project_arg)
      Rulepack::Common.project_root_for(platform_cfg, project_arg)
    end
  end
end
