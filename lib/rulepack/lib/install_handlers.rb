# frozen_string_literal: true

require 'json'
require 'yaml'
require 'fileutils'
require_relative 'transaction'

module Rulepack
  module InstallHandlers
    module_function

    # Returns false when the target was NOT installed (unknown install type,
    # collision skipped via --on-collision ignore) so the caller can keep the
    # package out of the installed set and the index. Any other outcome —
    # including dry-run previews — returns true.
    def perform_file_install(built_path, install_path, content, content_sha256, install_type, platform_cfg, output,
                             pkgname, ctx)
      performed = case install_type
                  when 'symlink'
                    if ctx.dry_run
                      Rulepack::Common.log "    [DRY-RUN] Would symlink: #{built_path} → #{install_path}" unless ctx.quiet
                    else
                      do_symlink(built_path, install_path, pkgname, ctx)
                    end
                  when 'copy'
                    if ctx.dry_run
                      Rulepack::Common.log "    [DRY-RUN] Would copy: #{built_path} → #{install_path}" unless ctx.quiet
                    else
                      do_copy(built_path, install_path, content_sha256, pkgname, ctx)
                    end
                  when 'inject', 'append'
                    if ctx.dry_run
                      Rulepack::Common.log "    [DRY-RUN] Would #{install_type}: #{output} → #{install_path}" unless ctx.quiet
                    else
                      do_inject_append(install_path, content, install_type, platform_cfg, output, pkgname, ctx)
                    end
                  when 'json_merge'
                    if ctx.dry_run
                      Rulepack::Common.log "    [DRY-RUN] Would json_merge: #{built_path} → #{install_path}" unless ctx.quiet
                    else
                      do_json_merge(built_path, install_path, pkgname, ctx)
                    end
                  when 'yaml_merge'
                    if ctx.dry_run
                      Rulepack::Common.log "    [DRY-RUN] Would yaml_merge: #{built_path} → #{install_path}" unless ctx.quiet
                    else
                      do_yaml_merge(built_path, install_path, pkgname, ctx)
                    end
                  when 'structured_inject'
                    if ctx.dry_run
                      Rulepack::Common.log "    [DRY-RUN] Would structured_inject: #{output} → #{install_path}" unless ctx.quiet
                    else
                      do_structured_inject(install_path, platform_cfg, output, pkgname, ctx)
                    end
                  else
                    msg = "Unknown install type: #{install_type}. Valid types: symlink, copy, inject, append, json_merge, yaml_merge, structured_inject."
                    Rulepack::Common.log_error msg
                    Rulepack::InstallExecute.record_failure(ctx, pkgname.to_s, :unknown_install_type, msg)
                    false
                  end
      performed != false
    end

    def do_symlink(built_path, install_path, pkgname, ctx)
      strategy = ctx.collision_strategy || 'interactive'
      if install_path.symlink?
        if install_path.readlink == built_path.relative_path_from(install_path.parent)
          Rulepack::Common.log '    ↺ Already symlinked'
          return
        end
      end

      if install_path.exist? || install_path.symlink?
        effective_strategy = strategy
        if effective_strategy == 'interactive'
          effective_strategy = Rulepack::Common.interactive_collision_prompt(install_path)
        end
        case effective_strategy
        when 'overwrite', 'append' # append doesn't make sense for symlinks, treat as overwrite
          backup_path = Rulepack::Common.backup_file(install_path) if install_path.file? && !install_path.symlink?
          # A symlink being replaced has no file backup; journal its target
          # so rollback can recreate the original link instead of silently
          # leaving the new one in place.
          link_target = install_path.readlink.to_s if install_path.symlink?
          Rulepack::Transaction.record_journal(ctx, { action: :replace_file, path: install_path, backup: backup_path, symlink_target: link_target })
          FileUtils.rm_f(install_path)
          target_rel = built_path.realpath.relative_path_from(install_path.parent.realpath)
          FileUtils.ln_s(target_rel, install_path)
          Rulepack::Common.log "    ✓ Replaced symlink (strategy: #{strategy})"
        when 'ignore'
          Rulepack::Common.log "    ⚠ Collision: #{install_path} exists, skipping"
          Rulepack::InstallExecute.record_failure(ctx, pkgname.to_s, :collision_skipped,
                                                  "Collision at #{install_path}; skipped (--on-collision ignore)")
          return false
        else # stop
          Rulepack::Common.log_error "Collision detected: #{install_path} exists. Use --on-collision to proceed."
          raise Rulepack::StateError, "Collision at #{install_path}"
        end
      else
        Rulepack::Transaction.record_journal(ctx, { action: :create_file, path: install_path })
        target_rel = built_path.realpath.relative_path_from(install_path.parent.realpath)
        FileUtils.ln_s(target_rel, install_path)
        Rulepack::Common.log '    ✓ Symlinked'
      end
    rescue StandardError => e
      Rulepack::Common.log_error "Symlink failed: #{e.message}"
      raise e
    end

    def do_copy(built_path, install_path, content_sha256, pkgname, ctx)
      strategy = ctx.collision_strategy || 'interactive'
      if install_path.exist?
        return Rulepack::Common.log '    ↺ Already up-to-date' if Rulepack::Validation.verify_checksum(install_path, content_sha256, pkgname)

        effective_strategy = strategy
        if effective_strategy == 'interactive'
          effective_strategy = Rulepack::Common.interactive_collision_prompt(install_path)
        end
        case effective_strategy
        when 'append'
          backup_path = Rulepack::Common.backup_file(install_path)
          Rulepack::Transaction.record_journal(ctx, { action: :modify_file, path: install_path, backup: backup_path })
          result = Rulepack::IO.update_marked_content(install_path, pkgname, built_path.read)
          Rulepack::Common.log "    ✓ #{result.capitalize} (marker-based append with backup)"
        when 'overwrite'
          backup_path = Rulepack::Common.backup_file(install_path)
          link_target = install_path.readlink.to_s if install_path.symlink?
          Rulepack::Transaction.record_journal(ctx, { action: :replace_file, path: install_path, backup: backup_path, symlink_target: link_target })
          # Never cp onto a symlink: FileUtils.cp follows it and would
          # overwrite the content-addressed store file it points at.
          FileUtils.rm_f(install_path) if install_path.symlink?
          FileUtils.cp(built_path, install_path)
          Rulepack::Common.log '    ✓ Updated (with backup)'
        when 'ignore'
          Rulepack::Common.log "    ⚠ Collision: #{install_path} exists, skipping"
          Rulepack::InstallExecute.record_failure(ctx, pkgname.to_s, :collision_skipped,
                                                  "Collision at #{install_path}; skipped (--on-collision ignore)")
          return false
        else # stop
          Rulepack::Common.log_error "Collision detected: #{install_path} exists. Use --on-collision to proceed."
          raise Rulepack::StateError, "Collision at #{install_path}"
        end
      else
        Rulepack::Transaction.record_journal(ctx, { action: :create_file, path: install_path })
        FileUtils.cp(built_path, install_path)
        Rulepack::Common.log '    ✓ Copied'
      end
    rescue StandardError => e
      Rulepack::Common.log_error "Copy failed: #{e.message}"
      raise e
    end

    def do_inject_append(install_path, content, install_type, platform_cfg, output, pkgname, ctx)
      strategy = ctx.collision_strategy || 'interactive'
      if install_type == 'append' || strategy == 'append'
        if content_already_present?(install_path, content)
          Rulepack::Common.log '    ↺ Already present (skipping duplicate append)'
        else
          backup_path = nil
          if install_path.exist?
            backup_path = Rulepack::Common.backup_file(install_path)
            Rulepack::Transaction.record_journal(ctx, { action: :modify_file, path: install_path, backup: backup_path })
          else
            Rulepack::Transaction.record_journal(ctx, { action: :create_file, path: install_path })
          end
          result = Rulepack::IO.update_marked_content(install_path, pkgname, content)
          Rulepack::Common.log "    ✓ #{result.capitalize} (with backup)"
        end
      elsif install_type == 'inject'
        directive = platform_cfg[:rule_install]&.[](:directive) || '@import'
        import_line = "#{directive} \"#{output}\"\n"
        if install_path.exist?
          existing = install_path.read
          if existing.start_with?(import_line)
            Rulepack::Common.log '    ↺ Already injected'
          else
            effective_strategy = strategy
            if effective_strategy == 'interactive'
              effective_strategy = Rulepack::Common.interactive_collision_prompt(install_path)
            end
            case effective_strategy
            when 'overwrite', 'append'
              backup_path = Rulepack::Common.backup_file(install_path)
              Rulepack::Transaction.record_journal(ctx, { action: :modify_file, path: install_path, backup: backup_path })
              Rulepack::IO.atomic_write(install_path, import_line + existing)
              Rulepack::Common.log "    ✓ Injected (with backup, strategy: #{strategy})"
            when 'ignore'
              Rulepack::Common.log "    ⚠ Collision: #{install_path} exists, skipping"
              Rulepack::InstallExecute.record_failure(ctx, pkgname.to_s, :collision_skipped,
                                                      "Collision at #{install_path}; skipped (--on-collision ignore)")
              return false
            else # stop
              Rulepack::Common.log_error "Collision detected: #{install_path} exists. Use --on-collision to proceed."
              raise Rulepack::StateError, "Collision at #{install_path}"
            end
          end
        else
          Rulepack::Transaction.record_journal(ctx, { action: :create_file, path: install_path })
          Rulepack::IO.atomic_write(install_path, import_line)
          Rulepack::Common.log '    ✓ Injected (created config)'
        end
      end
    rescue StandardError => e
      Rulepack::Common.log_error "Install failed (#{install_type}): #{e.message}"
      raise e
    end

    def content_already_present?(path, content)
      return false unless path.exist?

      path.read.include?(content)
    end

    def do_json_merge(built_path, install_path, pkgname, ctx)
      new_data = begin
        JSON.parse(built_path.read)
      rescue StandardError => e
        raise Rulepack::StateError, "Failed to parse built JSON for #{pkgname}: #{e.message}"
      end

      existing = if install_path.exist?
                   backup_path = Rulepack::Common.backup_file(install_path)
                   Rulepack::Transaction.record_journal(ctx, { action: :modify_file, path: install_path, backup: backup_path })
                   begin
                     JSON.parse(install_path.read)
                   rescue StandardError => e
                      raise Rulepack::StateError, "Failed to parse existing JSON at #{install_path}: #{e.message}"
                   end
                 else
                   Rulepack::Transaction.record_journal(ctx, { action: :create_file, path: install_path })
                   {}
                 end

      merged = Rulepack::IO.deep_merge(existing, new_data)
      Rulepack::IO.atomic_write(install_path, JSON.pretty_generate(merged) + "\n")
      Rulepack::Common.log '    ✓ JSON merged'
    rescue StandardError => e
      Rulepack::Common.log_error "JSON merge failed: #{e.message}"
      raise e
    end

    def do_yaml_merge(built_path, install_path, pkgname, ctx)
      new_data = begin
        YAML.safe_load(built_path.read, permitted_classes: [Symbol], symbolize_names: true) || {}
      rescue StandardError => e
        raise Rulepack::StateError, "Failed to parse built YAML for #{pkgname}: #{e.message}"
      end

      existing = if install_path.exist?
                   backup_path = Rulepack::Common.backup_file(install_path)
                   Rulepack::Transaction.record_journal(ctx, { action: :modify_file, path: install_path, backup: backup_path })
                   begin
                     YAML.safe_load(install_path.read, permitted_classes: [Symbol], symbolize_names: true) || {}
                   rescue StandardError => e
                      raise Rulepack::StateError, "Failed to parse existing YAML at #{install_path}: #{e.message}"
                   end
                 else
                   Rulepack::Transaction.record_journal(ctx, { action: :create_file, path: install_path })
                   {}
                 end

      merged = Rulepack::IO.deep_merge(existing, new_data)
      Rulepack::IO.atomic_write(install_path, YAML.dump(merged).sub(/\A---\n/, ''))
      Rulepack::Common.log '    ✓ YAML merged'
    rescue StandardError => e
      Rulepack::Common.log_error "YAML merge failed: #{e.message}"
      raise e
    end

    def do_structured_inject(install_path, platform_cfg, output, pkgname, ctx)
      rule_inst = platform_cfg[:rule_install] || {}
      directive = rule_inst[:directive] || '@import'
      key = (rule_inst[:inject_key] || 'imports').to_sym
      format = rule_inst[:format] || (install_path.extname == '.json' ? 'json' : 'yaml')

      entry_to_add = "#{directive} \"#{output}\""

      if install_path.exist?
        backup_path = Rulepack::Common.backup_file(install_path)
        Rulepack::Transaction.record_journal(ctx, { action: :modify_file, path: install_path, backup: backup_path })
      else
        Rulepack::Transaction.record_journal(ctx, { action: :create_file, path: install_path })
      end

      if format == 'json'
        data = install_path.exist? ? JSON.parse(install_path.read) : {}
        data[key.to_s] ||= []
        unless data[key.to_s].include?(entry_to_add)
          data[key.to_s] << entry_to_add
        end
        Rulepack::IO.atomic_write(install_path, JSON.pretty_generate(data) + "\n")
      else
        data = install_path.exist? ? (YAML.safe_load(install_path.read, permitted_classes: [Symbol], symbolize_names: true) || {}) : {}
        data[key] ||= []
        data_key_arr = Array(data[key])
        unless data_key_arr.include?(entry_to_add)
          data_key_arr << entry_to_add
          data[key] = data_key_arr
        end
        Rulepack::IO.atomic_write(install_path, YAML.dump(data).sub(/\A---\n/, ''))
      end
      Rulepack::Common.log '    ✓ Structured inject complete'
    rescue StandardError => e
      Rulepack::Common.log_error "Structured inject failed: #{e.message}"
      raise e
    end
  end
end
