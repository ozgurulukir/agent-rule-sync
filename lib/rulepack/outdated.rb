# frozen_string_literal: true

require_relative 'encoding_defaults'
require 'pathname'
require_relative 'common'

module Rulepack
  module Outdated
    module_function

    # Returns a Rulepack::Result listing installed packages that are older than
    # the current build, plus packages available in the build but not installed.
    def run(options = {}, paths: nil)
      if paths
        Rulepack::Common.with_paths(paths) { run_unscoped(options) }
      else
        run_unscoped(options)
      end
    end

    def run_unscoped(options = {})
      target_arg = options[:target] || 'all'
      project_arg = options[:project_path]

      build_index = begin
        Rulepack::BuildIndex.load
      rescue Rulepack::BuildIndexNotFound => e
        return Rulepack::Result.new(status: :failure, errors: [e.message])
      end

      index = Rulepack::InstalledIndex.load_or_fresh
      registry = Rulepack::Common.load_platform_registry

      targets = resolve_targets(target_arg, registry, project_arg)
      unknown = targets.reject { |p| Rulepack::Common.lookup(registry, p) }
      unless unknown.empty?
        return Rulepack::Result.new(
          status: :failure,
          errors: ["Unknown target platform(s): #{unknown.join(', ')}"]
        )
      end

      if targets.empty?
        return Rulepack::Result.new(
          status: :success,
          view: :outdated,
          data: { outdated: [], available: [], targets: [] },
          messages: ['No targets to check.']
        )
      end

      outdated = []
      available = []

      build_index[:packages].each do |pkgname, pkgdata|
        build_ver = pkgdata[:pkgver]
        installed_pkg = index.dig(:packages, pkgname.to_sym) || index.dig(:packages, pkgname.to_s)
        installed_records = installed_pkg ? Array(installed_pkg[:installed]) : []

        # Only platforms the package actually targets can be "available";
        # nil (no target info recorded) keeps the legacy all-platforms list.
        pkg_target_platforms = targeted_platforms(pkgdata)

        targets.each do |platform_id|
          # Only platforms this package actually targets are relevant;
          # without target info (legacy fixtures) keep the old behavior.
          pkg_targets = pkgdata[:available_targets] || Array(pkgdata[:targets]).map { |t| t[:platform] }
          next if pkg_targets && !pkg_targets.empty? && !pkg_targets.map(&:to_s).include?(platform_id.to_s)

          record = installed_records.find { |r| r[:platform].to_s == platform_id.to_s }
          if record
            installed_ver = record[:version]
            # Use full version comparison (epoch + pkgver + pkgrel) so that
            # pkgrel bumps are also detected as outdated.
            cmp = Rulepack::Common.compare_versions(
              build_ver, installed_ver,
              epoch1: pkgdata[:epoch] || 0, epoch2: record[:epoch] || 0,
              pkgrel1: pkgdata[:pkgrel] || 1, pkgrel2: record[:pkgrel] || 1
            )
            if cmp.positive?
              outdated << {
                pkgname: pkgname.to_s,
                platform: platform_id.to_s,
                installed_version: installed_ver,
                build_version: build_ver
              }
            end
          else
            next if pkg_target_platforms && !pkg_target_platforms.include?(platform_id.to_s)

            available << {
              pkgname: pkgname.to_s,
              platform: platform_id.to_s,
              build_version: build_ver
            }
          end
        end
      end

      status = outdated.empty? ? :success : :partial
      messages = build_messages(targets, outdated, available)

      Rulepack::Result.new(
        status: status,
        view: :outdated,
        data: {
          targets: targets,
          outdated: outdated,
          available: available
        },
        messages: messages
      )
    end

    # Platforms this package targets, from the build record's targets
    # (falling back to available_targets); nil when neither is recorded.
    def targeted_platforms(pkgdata)
      targets = pkgdata[:targets]
      return targets.map { |t| t[:platform].to_s } if targets && !targets.empty?

      available = pkgdata[:available_targets]
      return Array(available).map(&:to_s) if available && !Array(available).empty?

      nil
    end

    def resolve_targets(target_arg, registry, project_arg)
      if target_arg.to_s.downcase == 'all'
        registry.keys.select do |p|
          cfg = registry[p]
          scope = cfg[:scope] || 'user'
          if scope == 'project'
            !project_arg.nil?
          else
            true
          end
        end.map(&:to_s)
      else
        target_arg.to_s.split(',').map(&:strip).reject(&:empty?)
      end
    end

    def build_messages(targets, outdated, available)
      messages = []
      messages << "📦 Outdated check for #{targets.size} platform(s): #{targets.join(', ')}"

      if outdated.empty?
        messages << '  ✓ All installed packages are up to date with the build index.'
      else
        messages << "  ⚠ #{outdated.size} installed package(s) are older than the build:"
        outdated.each do |o|
          messages << "    • #{o[:pkgname]} on #{o[:platform]}: #{o[:installed_version]} → #{o[:build_version]}"
        end
      end

      if available.any?
        messages << "  ⬇ #{available.size} package(s) available in build but not installed:"
        available.each { |a| messages << "    • #{a[:pkgname]} on #{a[:platform]} (#{a[:build_version]})" }
      end

      messages
    end
  end
end

