# frozen_string_literal: true

require_relative 'encoding_defaults'
require_relative 'common'
require_relative 'lockfile'
require_relative 'build_index'

module Rulepack
  # Lock — the `rulepack lock` backend.
  #
  #   rulepack lock                  # read-only status report
  #   rulepack lock <pkg>...         # pin (pkgname, version, source_sha256)
  #                                  # from build/index.yaml and write the file
  #   rulepack lock --remove <pkg>.. # unpin
  #
  # The lockfile anchors to the working directory by design.
  module Lock
    module_function

    def run(options = {}, paths: nil, ui: nil, lockfile: nil)
      if ui
        Rulepack::Common.with_ui(ui) { run(options, paths: paths, lockfile: lockfile) }
      elsif paths
        Rulepack::Common.with_paths(paths) { run_unscoped(options, lockfile) }
      else
        run_unscoped(options, lockfile)
      end
    end

    def run_unscoped(options = {}, lockfile = nil)
      lockfile ||= Rulepack::Lockfile.new
      packages = Array(options[:positional]).map(&:to_s)
      return status_report(lockfile) if packages.empty?

      build_index = Rulepack::BuildIndex.load_or_nil
      unless build_index
        return Rulepack::Result.new(
          status: :failure,
          messages: ['❌ No build index found. Run `rulepack build` first.']
        )
      end

      remove_mode = options.fetch(:remove, false)
      entries_before = lockfile.entries
      changed = []
      missing = []
      packages.each do |pkgname|
        pkg = build_index[:packages][pkgname] || build_index[:packages][pkgname.to_sym]
        if pkg.nil?
          missing << "Package '#{pkgname}' not found in build index."
          next
        end
        if remove_mode
          lockfile.remove(pkgname)
          changed << "🔓 Unpinned #{pkgname}"
        else
          # File-based packages carry their content hash only in
          # checksums[:source] (source_sha256 stays nil) — mirror
          # Bump.cached_commit_for, and refuse to pin a hash-less entry.
          source_sha256 = source_sha_for(pkg)
          if source_sha256.nil? || source_sha256.to_s.strip.empty?
            missing << "Package '#{pkgname}' has no source hash in build index; cannot pin."
            next
          end

          lockfile.add(pkgname, version: pkg[:pkgver], source_sha256: source_sha256,
                               pkgrel: pkg[:pkgrel], epoch: pkg[:epoch])
          changed << "📌 Pinned #{pkgname} #{pkg[:pkgver]}"
        end
      end

      # Skip the write when the operation was a no-op (idempotent re-pin,
      # removing a package that was never pinned) — don't churn the stamp.
      lockfile.write! unless changed.empty? || lockfile.entries == entries_before

      changed.each { |line| Rulepack::Common.log line }
      missing.each { |message| Rulepack::Common.log_error message }

      Rulepack::Result.new(
        status: missing.empty? ? :success : :failure,
        view: :lock,
        data: { entries: lockfile.entries },
        messages: changed,
        errors: missing
      )
    rescue StandardError => e
      Rulepack::Result.new(status: :failure, messages: ["❌ Error: #{e.message}"])
    end

    # Build-index entries are symbol-keyed after the YAML round-trip, but
    # tolerate string keys (and mixed checksums keys) defensively.
    def source_sha_for(pkg)
      candidates = [
        pkg[:source_sha256], pkg['source_sha256'],
        pkg.dig(:checksums, :source), pkg.dig(:checksums, 'source'),
        pkg.dig('checksums', :source), pkg.dig('checksums', 'source')
      ]
      candidates.find { |sha| !sha.to_s.strip.empty? }
    end

    def status_report(lockfile)
      Rulepack::Result.new(
        status: :success,
        view: :lock,
        data: { entries: lockfile.entries }
      )
    end
  end
end
