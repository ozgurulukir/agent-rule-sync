# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'pathname'
require_relative 'transaction'
require_relative 'tui_selector'
require_relative 'skill_bundle_lazy'

module Rulepack
  module SkillBundle
    module_function

    def install_skill_bundle(pkgname, pkgdata, target, ctx, installer_inst)
      dry_run = ctx.dry_run
      select_list = ctx.select_list
      quiet = ctx.quiet
      platform_id = ctx.platform_id
      platform_cfg = ctx.platform_cfg
      base_path = ctx.base_path
      index = ctx.index
      installed_this_run = ctx.installed_this_run
      install_cfg = target[:install] || {}
      Rulepack::Common.log "  ⤷ #{pkgname} (skill-bundle) → #{install_cfg[:target_dir]} [copy]" unless quiet

      build_src_dir = Rulepack::Common.build_dir.join(platform_id, pkgname.to_s)

      # ADR-2026-07-29: source-centric build. Build phase no longer creates
      # build/<plat>/<pkg>/. Materialize lazily from pkgdata[:source_dir].
      unless build_src_dir.exist? && build_src_dir.directory?
        if dry_run
          source_dir = pkgdata[:source_dir]
          if source_dir && Pathname.new(source_dir).directory?
            # Compute sub-skills for dry-run reporting (pure, no writes).
            sub_skills = Rulepack::Common.skill_bundle_sub_skills(
              source_dir, skill_exclude: pkgdata[:skill_exclude] || []
            )
            sub_skills.each do |ss|
              unless quiet
                Rulepack::Common.log "    [DRY-RUN] Would copy sub-skill: #{ss['path']}"
              end
            end
          else
            Rulepack::Common.log "    [DRY-RUN] Would materialize #{pkgname} from source for #{platform_id}" unless quiet
          end
          return false
        end

        source_dir = pkgdata[:source_dir]
        source_sha = pkgdata[:source_sha256]
        unless source_dir && source_sha
          msg = "Skill-bundle #{pkgname} lacks source_dir/source_sha256 in the build index — stale build? Run `rulepack build`."
          Rulepack::Common.log_error msg
          Rulepack::InstallExecute.record_failure(ctx, pkgname.to_s, :missing_source_material, msg)
          return false
        end

        # pkg_index shim — SkillBundleLazy expects a hash with :source_dir,
        # :source_sha256, :pkgdesc, :tags. pkgdata already has these.
        platforms = Rulepack::Common.load_platform_registry
        build_src_dir = Rulepack::SkillBundleLazy.ensure_materialized!(
          pkgname, pkgdata, platform_id, target, platforms
        )
      end

      manifest = load_skill_bundle_manifest(build_src_dir)
      sub_skills = manifest&.dig('sub_skills') || []
      warn_large_bundle(build_src_dir, sub_skills) unless select_list

      selected = select_sub_skills(sub_skills, select_list, pkgname)
      unless selected
        Rulepack::InstallExecute.record_failure(ctx, pkgname.to_s, :selection_failed,
                                                "No sub-skills selected for #{pkgname} (check --select names)")
        return false
      end

      skills_dir_name = platform_cfg[:skills_dir]
      unless skills_dir_name
        if %w[skill import].include?(platform_cfg[:type].to_s)
          installer_inst.record_installation(index, pkgname, platform_id, pkgdata, '.', nil, format: 'skill-bundle') unless dry_run
          Rulepack::Common.log "  ✓ Installed: #{pkgname}" unless quiet
          installed_this_run << pkgname
          return true
        end
        Rulepack::Common.log "  ⊘ platform '#{platform_id}' does not support skill-bundles, skipping" unless quiet
        return false
      end

      target_dir_str = (install_cfg[:target_dir] || '').to_s
      if target_dir_str.strip.empty? || Pathname.new(target_dir_str).absolute? || target_dir_str.split('/').include?('..')
        msg = "Invalid skill-bundle target_dir '#{target_dir_str}' for #{pkgname}: path traversal not allowed"
        Rulepack::Common.log_error msg
        Rulepack::InstallExecute.record_failure(ctx, pkgname.to_s, :invalid_target_dir, msg)
        return false
      end

      dest_dir = base_path.join(skills_dir_name).join(target_dir_str)

      if dry_run
        selected.each do |ss|
          unless quiet
            Rulepack::Common.log "    [DRY-RUN] Would copy sub-skill: #{ss['path']} → #{dest_dir.join(ss['path'])}"
          end
        end
      else
        copy_result = copy_sub_skills(build_src_dir, dest_dir, selected, pkgname,
                                      ctx, quiet: quiet)
        return false unless copy_result
        if copy_result == :ignored
          Rulepack::InstallExecute.record_failure(ctx, pkgname.to_s, :collision_skipped,
                                                  "Collision at #{dest_dir}; skipped (--on-collision ignore)")
          return false
        end

        write_selected_manifest(dest_dir, manifest, pkgname, platform_id, selected)
      end

      installer_inst.record_installation(index, pkgname, platform_id, pkgdata, '.', nil, format: 'skill-bundle') unless dry_run
      Rulepack::Common.log "  ✓ Installed: #{pkgname}" unless quiet
      installed_this_run << pkgname
      true
    end

    def load_skill_bundle_manifest(build_src_dir)
      manifest_path = build_src_dir.join('manifest.json')
      manifest_path.exist? ? JSON.parse(manifest_path.read) : nil
    rescue JSON::ParserError => e
      Rulepack::Common.log_warn "  ⚠ Invalid manifest.json: #{e.message}"
      nil
    end

    def warn_large_bundle(build_src_dir, _sub_skills)
      manifest_path = build_src_dir.join('manifest.json')
      return unless manifest_path.exist?

      m = JSON.parse(manifest_path.read)
      sub_count = m['sub_skills']&.size.to_i
      if sub_count > 50
        Rulepack::Common.log_warn "  ⚠ #{sub_count} sub-skills. Use --select <names> to install specific ones."
      end
    rescue JSON::ParserError
      # ignore
    end

    def select_sub_skills(sub_skills, select_list, pkgname)
      if select_list == :interactive
        Rulepack::TuiSelector.prompt_sub_skill_selection(sub_skills, pkgname)
      elsif select_list && select_list.is_a?(Array)
        return nil if select_list.empty?

        selected = sub_skills.select { |ss| select_list.include?(ss['name']) }
        if selected.empty?
          selected_s = select_list.join(',')
          Rulepack::Common.log_warn "  ⚠ --select #{selected_s}: no match in #{pkgname}"
          return nil
        end
        selected
      elsif Rulepack::Common.ui.interactive? && sub_skills.size.between?(2, 150)
        Rulepack::TuiSelector.prompt_sub_skill_selection(sub_skills, pkgname)
      else
        sub_skills
      end
    end

    def copy_sub_skills(build_src_dir, dest_dir, selected, pkgname, ctx, quiet: false)
      strategy = ctx.collision_strategy || 'interactive'
      if dest_dir.exist?
        effective_strategy = strategy
        if effective_strategy == 'interactive'
          effective_strategy = Rulepack::Common.interactive_collision_prompt(dest_dir)
        end
        case effective_strategy
        when 'overwrite', 'append' # append for directory bundle is treated as overwrite/merge
          backup_path = Rulepack::Common.backup_file(dest_dir)
          Rulepack::Transaction.record_journal(ctx, { action: :replace_dir, path: dest_dir, backup: backup_path })
          FileUtils.rm_rf(dest_dir)
          Rulepack::Common.log "    ✓ Replaced existing directory: #{dest_dir} (with backup)" unless quiet
        when 'ignore'
          Rulepack::Common.log "    ⚠ Collision: #{dest_dir} exists, skipping" unless quiet
          return :ignored
        else # stop
          Rulepack::Common.log_error "Collision detected: #{dest_dir} exists. Use --on-collision to proceed."
          raise Rulepack::StateError, "Collision at #{dest_dir}"
        end
      else
        Rulepack::Transaction.record_journal(ctx, { action: :create_dir, path: dest_dir })
      end
      FileUtils.mkpath(dest_dir)

      dest_root = dest_dir.expand_path.to_s
      src_root = build_src_dir.expand_path.to_s
      selected.each do |ss|
        if ss['path'] == '.'
          files = ss['files'] || {}
          files.each_key do |rel_path|
            src_file = build_src_dir.join(rel_path)
            dst_file = dest_dir.join(rel_path)
            # Manifest paths are data: a tampered manifest must not be
            # able to read/write outside the bundle/destination trees.
            unless src_file.expand_path.to_s.start_with?(src_root + File::SEPARATOR) &&
                   dst_file.expand_path.to_s.start_with?(dest_root + File::SEPARATOR)
              raise Rulepack::StateError, "Skill-bundle path traversal in manifest entry: #{rel_path}"
            end
            FileUtils.mkpath(dst_file.parent)
            FileUtils.cp(src_file, dst_file)
          end
          Rulepack::Common.log "    ✓ Copied sub-skill: . (#{files.size} file(s))" unless quiet
      else
        src_sub = build_src_dir.join(ss['path'])
        dst_sub = dest_dir.join(ss['path'])
        unless src_sub.expand_path.to_s.start_with?(src_root + File::SEPARATOR) &&
               dst_sub.expand_path.to_s.start_with?(dest_root + File::SEPARATOR)
          raise Rulepack::StateError, "Skill-bundle path traversal in manifest entry: #{ss['path']}"
        end
        FileUtils.mkpath(dst_sub.parent)
        FileUtils.cp_r(src_sub, dst_sub)
        # Strip any symlinks the source tree carried in (cp_r preserves them).
        Rulepack::Security.strip_symlinks_in_tree(dst_sub, log_prefix: '⚠') if defined?(Rulepack::Security)
        Rulepack::Common.log "    ✓ Copied sub-skill: #{ss['path']}" unless quiet
      end
      end
      :copied
    rescue StandardError => e
      msg = "Failed to install skill-bundle #{pkgname}: #{e.message}"
      Rulepack::Common.log_error msg
      Rulepack::InstallExecute.record_failure(ctx, pkgname.to_s, :skill_bundle_copy_failed, msg)
      false
    end

    def write_selected_manifest(dest_dir, manifest, pkgname, platform_id, selected)
      selected_manifest = {
        generated_at: manifest&.dig('generated_at') || Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ'),
        pkgname: pkgname.to_s,
        platform: platform_id.to_s,
        source_sha256: manifest&.dig('source_sha256'),
        sub_skills: selected
      }
      dest_dir.join('manifest.json').write(JSON.pretty_generate(selected_manifest))
    end

    # Deterministic content hash for a local source directory: sort files by
    # path, concatenate relative-path + content, hash. Mirrors the read_source
    # logic in source.rb for directories. Used as a fallback when build_index
    # lacks :source_sha256 (legacy entries, or local sources where pkgver_func
    # isn't set so no commit hash is recorded).
    def compute_local_source_sha(source_dir_str)
      source_dir = Pathname.new(source_dir_str)
      return nil unless source_dir.directory?

      require 'digest'
      sorted = source_dir.find.to_a.sort_by(&:to_s).select(&:file?)
      content = sorted.map { |f| "#{f.relative_path_from(source_dir)}\0#{f.read}" }.join
      Digest::SHA256.hexdigest(content)
    end
  end
end
