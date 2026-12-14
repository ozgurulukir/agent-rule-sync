# frozen_string_literal: true

require_relative 'encoding_defaults'
require 'pathname'
require 'yaml'
require 'fileutils'
require 'open3'
require_relative 'common'

module Rulepack
  module Bump
    module_function

    # Same scoped seam every backend honors: run(options, paths:, ui:) opens
    # the given scopes and runs unscoped inside them — a consumer passing
    # ui: must not trip Ruby 4's unknown-keyword ArgumentError.
    def run(options = {}, paths: nil, ui: nil)
      if ui
        Rulepack::Common.with_ui(ui) { run(options, paths: paths) }
      elsif paths
        Rulepack::Common.with_paths(paths) { run_unscoped(options) }
      else
        run_unscoped(options)
      end
    end

    # Returns a Rulepack::Result:
    #   status: :failure if any upstream check errored or the post-apply
    #   rebuild failed, :partial if any package changed upstream, else
    #   :success (→ exit 1/1/0 via the CLI's unified rule).
    #   data: { bump: { packages:, summary: } } for --format json/yaml.
    #   With --apply, each applied package's entry additionally carries
    #   applied_version and version_source (:pkgver_func | :date_fallback |
    #   :date_default, plus fallback_reason for fallbacks) — a fabricated
    #   date must be distinguishable from a real upstream version.
    #   messages: the human report (verbatim former print_report output)
    #   plus the rebuild's narration; a failed rebuild also surfaces its
    #   errors (with the build-index recovery guidance) in errors.
    # options come from the CLI spine's single CliParser parse (--apply,
    # package_name positional).
    def run_unscoped(options = {})
      packages = discover_git_packages

      if packages.empty?
        return Rulepack::Result.new(status: :success, messages: ['No git-sourced packages found.'])
      end

      if options[:package_name]
        pkg_name = options[:package_name].to_sym
        unless packages.key?(pkg_name)
          return Rulepack::Result.new(status: :failure, errors: ["Package '#{pkg_name}' is not a git-sourced package."])
        end
        packages = { pkg_name => packages[pkg_name] }
      end

      results = check_upstream(packages)
      messages = build_report_messages(results)

      # nil when there was nothing to apply, otherwise the rebuild Result.
      rebuild_result = options[:apply] ? apply_changes(results, packages) : nil

      changed = results.count { |_, r| r[:status] == :changed }
      current = results.count { |_, r| r[:status] == :current }
      unknown = results.count { |_, r| r[:status] == :unknown }
      errors = results.count { |_, r| r[:status] == :error }

      status = if errors.positive? || rebuild_result&.failure?
                 :failure
               elsif changed.positive?
                 :partial
               else
                 :success
               end

      Rulepack::Result.new(
        status: status,
        data: {
          bump: {
            packages: results,
            summary: { changed: changed, current: current, unknown: unknown, errors: errors },
            applied: options[:apply]
          }
        },
        errors: rebuild_result ? rebuild_result.errors : [],
        messages: messages + (rebuild_result ? rebuild_result.messages : [])
      )
    end

    def discover_git_packages
      result = {}

      Rulepack::PackageResolver.all_pkgbuilds(namespaces: :tracked).each do |pkgbuild_path|
        raw = pkgbuild_path.read
        pkg = YAML.safe_load(raw, permitted_classes: [Symbol, Pathname], symbolize_names: true) || {}
        pkgname = pkg[:pkgname]
        next unless pkgname

        sources = pkg[:source]
        next unless sources.is_a?(Array) && !sources.empty?

        src = sources.first
        next unless src[:type] == 'git'

        result[pkgname.to_sym] = {
          url: src[:url],
          ref: src[:ref] || 'main',
          path: src[:path],
          depth: src[:depth],
          pkgver: pkg[:pkgver],
          pkgver_func: pkg[:pkgver_func],
          pkgbuild_path: pkgbuild_path,
          pkg_data: pkg
        }
      end

      result
    end

    def check_upstream(packages)
      results = {}
      packages.each do |pkgname, info|
        results[pkgname] = Rulepack::Common.spin("Checking upstream for #{pkgname}...") do
          check_single(pkgname, info)
        end
      end
      results
    end

    def check_single(pkgname, info)
      cached_commit = cached_commit_for(pkgname)

      remote_result = fetch_remote_head(info[:url], info[:ref])
      if remote_result[:error]
        return { status: :error, message: remote_result[:error], cached: cached_commit }
      end

      remote_commit = remote_result[:commit]

      if cached_commit.nil?
        { status: :unknown, remote: remote_commit, cached: nil,
          message: 'No cached commit (build required)' }
      elsif cached_commit == remote_commit
        { status: :current, remote: remote_commit, cached: cached_commit,
          message: 'Up to date' }
      else
        { status: :changed, remote: remote_commit, cached: cached_commit,
          message: "New upstream: #{cached_commit[0..7]} → #{remote_commit[0..7]}" }
      end
    rescue StandardError => e
      { status: :error, message: e.message, cached: nil }
    end

    def cached_commit_for(pkgname)
      index = Rulepack::BuildIndex.load_or_nil
      return nil unless index

      pkg = index.dig(:packages, pkgname.to_sym) || index.dig(:packages, pkgname.to_s)
      return nil unless pkg

      pkg[:source_sha256] || pkg.dig(:checksums, :source)
    end

    def fetch_remote_head(url, ref)
      if Rulepack::Common.git_available?
        fetch_remote_head_git(url, ref)
      else
        fetch_remote_head_http(url, ref)
      end
    end

    def fetch_remote_head_git(url, ref)
      if url.to_s.match?(/\A[a-zA-Z][a-zA-Z0-9+.\-]*::/) || url.to_s.start_with?('-')
        return { error: "Forbidden git transport in URL: #{url}" }
      end

      stdout, stderr, status = Open3.capture3('git', 'ls-remote', '--', url, ref)
      unless status.success?
        return { error: "git ls-remote failed: #{stderr.strip}" }
      end

      # ls-remote pattern-matches: 'main' also matches refs/heads/*/main
      # (e.g. changeset-release/main) and HEAD. Pick the exact ref line.
      wanted_ref = ref.to_s.start_with?('refs/') ? ref.to_s : "refs/heads/#{ref}"
      commit = nil
      stdout.each_line do |line|
        sha, remote_ref = line.strip.split("\t")
        if remote_ref == wanted_ref || remote_ref == ref.to_s
          commit = sha
          break
        end
      end
      commit ||= stdout.strip.split("\t").first if stdout.strip.lines.count == 1
      if commit && commit.match?(/^[0-9a-f]{40}$/i)
        { commit: commit }
      else
        { error: "No matching ref '#{ref}' in #{url}" }
      end
    rescue StandardError => e
      { error: e.message }
    end

    def fetch_remote_head_http(url, ref)
      clean_url = url.sub(/\.git$/, '')
      # The HTTP fallback speaks the GitHub API only — a GitLab URL must not
      # be sent there (it would query a nonsense GitHub repo).
      if clean_url =~ %r{gitlab\.com/([^/]+)/([^/]+)}
        return { error: "Cannot check remote HEAD without git for GitLab URL: #{url}. Install git." }
      end
      unless clean_url =~ %r{github\.com/([^/]+)/([^/]+)}
        return { error: "Cannot check remote HEAD without git for non-GitHub/GitLab URL: #{url}" }
      end

      owner = $1
      repo = $2
      api_url = "https://api.github.com/repos/#{owner}/#{repo}/commits/#{ref}"

      begin
        require 'json'
        content = Rulepack::Common.fetch_with_redirects(api_url)
        data = JSON.parse(content)
        sha = data['sha']
        if sha && sha.match?(/^[0-9a-f]{40}$/i)
          { commit: sha }
        else
          { error: "Could not parse commit SHA from API response for #{url}" }
        end
      rescue StandardError => e
        { error: "HTTP fallback failed: #{e.message}" }
      end
    end

    def build_report_messages(results)
      msgs = ["\n📦 Upstream Version Check", '━' * 60]

      results.each do |pkgname, r|
        label = case r[:status]
                when :current then "\e[32m[CURRENT]\e[0m"
                when :changed then "\e[33m[CHANGED]\e[0m"
                when :unknown then "\e[36m[UNKNOWN]\e[0m"
                when :error   then "\e[31m[ERROR]\e[0m"
                end
        msgs << "  #{label} #{pkgname} — #{r[:message]}"
        if r[:remote]
          msgs << "           remote: #{r[:remote][0..11]}"
          msgs << "           cached: #{r[:cached] ? r[:cached][0..11] : 'none'}"
        end
      end

      changed = results.count { |_, r| r[:status] == :changed }
      current = results.count { |_, r| r[:status] == :current }
      errors = results.count { |_, r| r[:status] == :error }
      unknown = results.count { |_, r| r[:status] == :unknown }

      msgs << ''
      msgs << "  Summary: #{changed} changed, #{current} current, #{unknown} unknown, #{errors} error(s)"
      msgs
    end

    def apply_changes(results, packages)
      changed = results.select { |_, r| r[:status] == :changed }
      if changed.empty?
        Rulepack::Emitter.emit(:progress, message: "\n  No changes to apply.")
        return
      end

      Rulepack::Emitter.emit(:progress, message: "\n🔨 Applying upstream changes...")

      changed.each do |pkgname, result|
        info = packages[pkgname]
        new_ver, version_source, fallback_reason, fallback_detail = compute_new_version(info)
        written = update_pkgbuild(info, new_ver)
        invalidate_cache(pkgname, info, result)

        # Provenance rides the Result: a fabricated date must be
        # distinguishable from a version the upstream script produced, and
        # `written` separates "version decided" from "PKGBUILD actually
        # changed" (update_pkgbuild skips an identical version).
        result[:applied_version] = new_ver
        result[:version_source] = version_source
        result[:fallback_reason] = fallback_reason if fallback_reason
        result[:written] = written

        unchanged = written ? '' : ' (pkgbuild unchanged)'
        case version_source
        when :date_fallback, :date_default
          detail = fallback_detail ? ": #{fallback_detail}" : ''
          reason = case fallback_reason
                   when :script_failed then "pkgver_func failed#{detail}"
                   when :empty_output  then 'pkgver_func produced no output'
                   else                     'no pkgver_func declared'
                   end
          Rulepack::Emitter.emit(:progress, message: "  ⚠ #{pkgname}: pkgver set to date fallback '#{new_ver}' (#{reason})#{unchanged}")
        else
          Rulepack::Emitter.emit(:progress, message: "  ✓ #{pkgname}: pkgver updated to '#{new_ver}'#{unchanged}")
        end
      end

      Rulepack::Emitter.emit(:progress, message: "\n  Rebuilding changed packages...")
      invoke_build
    end
    # Returns [version, version_source, fallback_reason, fallback_detail].
    # version_source: :pkgver_func (the script produced it), :date_fallback
    # (the script failed or produced nothing), :date_default (no
    # pkgver_func declared). The provenance rides the Result so a
    # fabricated date is distinguishable from a real upstream version.
    def compute_new_version(info)
      if info[:pkgver_func]
        run_pkgver_func(info)
      else
        [date_based_version, :date_default, nil, nil]
      end
    end

    # Shell execution mirrors BuildPerPkg.run_pkgver_shell (P-J): `sh -c`
    # with a pinned locale, so pipes/||/redirects in pkgver_func behave the
    # same at bump time as at build time. capture3 keeps stdout clean — a
    # script chattering on stderr must not leak into the version.
    def run_pkgver_func(info)
      Dir.mktmpdir('rulepack-bump-') do |tmp|
        Rulepack::Common.fetch_git_source(info[:url], info[:ref], tmp, depth: info[:depth] || 1)
        stdout, stderr, status = Dir.chdir(tmp) do
          Open3.capture3({ 'LC_ALL' => 'C.UTF-8' }, 'sh', '-c', info[:pkgver_func])
        end
        unless status.success?
          return [date_based_version, :date_fallback, :script_failed, stderr.strip]
        end
        ver = stdout.force_encoding(Encoding::UTF_8).scrub.strip
        ver.empty? ? [date_based_version, :date_fallback, :empty_output, nil] : [ver, :pkgver_func, nil, nil]
      end
    rescue StandardError => e
      [date_based_version, :date_fallback, :script_failed, "#{e.class}: #{e.message}"]
    end

    def date_based_version
      Time.now.utc.strftime('%Y.%m.%d')
    end

    # Patches pkgver/pkgrel in the descriptor in place, line by line, so
    # comments, quoting, and every other line survive byte-for-byte (a
    # whole-file YAML dump would destroy them). Returns true when the file
    # was written, false when the version was already current (no write).
    def update_pkgbuild(info, new_ver)
      path = info[:pkgbuild_path]
      raw = path.read
      pkg = YAML.safe_load(raw, permitted_classes: [Symbol, Pathname], symbolize_names: true) || {}

      old_ver = pkg[:pkgver]
      return false if old_ver == new_ver

      lines = raw.lines
      pkgver_idx = lines.index { |line| line.match?(/\Apkgver:/) }
      if pkgver_idx
        lines[pkgver_idx] = replace_pkgver_line(lines[pkgver_idx], new_ver)
      else
        pkgver_idx = lines.index { |line| line.match?(/\Apkgname:/) } || -1
        if pkgver_idx >= 0 && !lines[pkgver_idx].end_with?("\n")
          lines[pkgver_idx] = "#{lines[pkgver_idx]}\n"
        end
        lines.insert(pkgver_idx + 1, "pkgver: #{new_ver}\n")
        pkgver_idx += 1
      end

      pkgrel_idx = lines.index { |line| line.match?(/\Apkgrel:/) }
      if pkgrel_idx
        lines[pkgrel_idx] = "pkgrel: 1#{trailing_newline(lines[pkgrel_idx])}"
      else
        # The pkgver line may be the last line without a trailing newline.
        lines[pkgver_idx] = "#{lines[pkgver_idx]}\n" unless lines[pkgver_idx].end_with?("\n")
        lines.insert(pkgver_idx + 1, "pkgrel: 1\n")
      end

      path.write(lines.join)
      Rulepack::Common.log "  Updated #{path.basename}: #{old_ver} → #{new_ver}"
      true
    end

    # Rewrites one `pkgver:` line with new_ver, preserving the original
    # quoting style (single, double, or none) and any trailing comment.
    def replace_pkgver_line(line, new_ver)
      newline = trailing_newline(line)
      body = line.chomp
      match = body.match(/\A(pkgver:[ \t]*)(.*)\z/)
      return "pkgver: #{new_ver}#{newline}" unless match

      prefix = match[1]
      rest = match[2]
      if rest.start_with?("'") || rest.start_with?('"')
        quote = rest[0]
        closing = rest.index(quote, 1)
        return "pkgver: #{new_ver}#{newline}" unless closing

        "#{prefix}#{quote}#{new_ver}#{quote}#{rest[(closing + 1)..]}#{newline}"
      elsif rest.start_with?('#')
        "#{prefix}#{new_ver} #{rest}#{newline}"
      else
        token_end = rest.index(/[ \t]/) || rest.length
        "#{prefix}#{new_ver}#{rest[token_end..]}#{newline}"
      end
    end

    def trailing_newline(line)
      return "\r\n" if line.end_with?("\r\n")
      return "\n" if line.end_with?("\n")

      ''
    end

    def invalidate_cache(pkgname, info, result)
      cached = cached_commit_for(pkgname)
      return unless cached

      cache_dir = Rulepack::Common.cache_dir(cached)
      if cache_dir.exist?
        FileUtils.rm_rf(cache_dir)
        Rulepack::Common.log "  Invalidated cache for #{pkgname} (#{cached[0..7]})"
      end

      return unless result[:remote]

      path_hash = Digest::SHA256.hexdigest((info[:path] || '.').to_s)[0..7]
      cache_key = "#{result[:remote]}-#{path_hash}"
      new_cache = Rulepack::Common.cache_dir(cache_key)
      FileUtils.rm_rf(new_cache) if new_cache.exist?
    end

    # Rebuild after applying version bumps. Build.run wipes build/ and only
    # writes the new index at the very end, so a failed rebuild would leave
    # no build index at all and stale/missing artifacts behind it — back up
    # both the index and the whole build_dir first and restore both on
    # failure, whether that failure is a failure Result or a raised
    # exception. Returns the BuildAll Result either way; exceptions are
    # recovered around, then re-raised — never suppressed.
    def invoke_build
      backup_path = Rulepack::BuildIndex.backup
      build_dir = Rulepack::Common.build_dir
      build_backup_path = backup_build_dir(build_dir)

      result = Rulepack::BuildAll.run

      if result.failure?
        restored_index = backup_path ? Rulepack::BuildIndex.restore(backup_path) : false
        restored_dir = restore_build_dir(build_dir, build_backup_path)
        FileUtils.rm_f(backup_path) if backup_path
        FileUtils.rm_rf(build_backup_path) if build_backup_path
        guidance = rebuild_restore_guidance(restored_index, restored_dir)
        return Rulepack::Result.new(
          status: :failure,
          data: result.data,
          errors: result.errors + [guidance],
          messages: result.messages + ["Rebuild failed. #{guidance}"],
          view: :build
        )
      end

      FileUtils.rm_rf(build_backup_path) if build_backup_path
      Rulepack::BuildIndex.cleanup_backups
      result
    rescue StandardError
      begin
        Rulepack::BuildIndex.restore(backup_path) if backup_path
        restore_build_dir(build_dir, build_backup_path)
      rescue StandardError => restore_error
        # The original exception must win — a failed restore is reported,
        # never allowed to mask it.
        Rulepack::Common.log_warn "  ⚠ Could not fully restore build/ after failed rebuild: #{restore_error.message}"
      ensure
        FileUtils.rm_f(backup_path) if backup_path
        FileUtils.rm_rf(build_backup_path) if build_backup_path
      end
      raise
    end

    # Copies the whole build_dir to a sibling backup dir (next to build/,
    # NOT inside it — Build.run wipes build/ at rebuild start, which would
    # destroy an inside backup before it could be restored; same reasoning
    # as BuildIndex.backup anchoring at the scoped root). Returns the backup
    # Pathname, or nil when there is no build_dir to back up.
    def backup_build_dir(build_dir)
      return nil unless build_dir&.exist?

      backup_path = build_dir.parent.join("#{build_dir.basename}.backup.#{Process.pid}")
      FileUtils.rm_rf(backup_path) if backup_path.exist?
      FileUtils.cp_r(build_dir, backup_path)
      backup_path
    end

    # Replaces build_dir with its backup copy. Returns true when a backup
    # existed and was restored, false when there was nothing to restore.
    def restore_build_dir(build_dir, backup_path)
      return false unless build_dir && backup_path&.exist?

      FileUtils.rm_rf(build_dir)
      FileUtils.cp_r(backup_path, build_dir)
      true
    end

    def rebuild_restore_guidance(restored_index, restored_dir)
      if restored_index && restored_dir
        'build/index.yaml and build/ artifacts restored from backup — run `rulepack build` to verify or regenerate them.'
      elsif restored_index
        'build/index.yaml restored from backup; no build/ artifacts backup existed — run `rulepack build` to recover.'
      elsif restored_dir
        'build/ artifacts restored from backup, but no build index backup existed — run `rulepack build` to regenerate build/index.yaml.'
      else
        'no build index backup existed — run `rulepack build` to regenerate build/index.yaml.'
      end
    end
  end
end

