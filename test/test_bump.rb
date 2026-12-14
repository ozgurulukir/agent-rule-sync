# frozen_string_literal: true

require 'helper'
require 'rulepack/bump'
require 'rulepack/build_all'
require 'rulepack/cli_parser'

class TestBump < Minitest::Test
  def test_discover_git_packages_finds_real_packages
    packages = Rulepack::Bump.discover_git_packages
    assert packages.key?(:'vibe-security'), 'Expected vibe-security in git packages'
    assert packages.key?(:'antigravity-skills'), 'Expected antigravity-skills in git packages'
    assert packages.key?(:'cc-skills-golang'), 'Expected cc-skills-golang in git packages'
    assert packages.key?(:'ruby-update-signatures'), 'Expected ruby-update-signatures in git packages'
  end

  def test_discover_git_packages_structure
    packages = Rulepack::Bump.discover_git_packages
    pkg = packages[:'vibe-security']
    assert_instance_of Hash, pkg
    assert_equal 'https://github.com/raroque/vibe-security-skill.git', pkg[:url]
    assert_equal 'main', pkg[:ref]
    assert_equal 'vibe-security/SKILL.md', pkg[:path]
    assert_equal '0.1.0', pkg[:pkgver]
  end

  def test_discover_ignores_local_packages
    packages = Rulepack::Bump.discover_git_packages
    refute packages.key?(:'memory'), 'memory is local, should not appear'
    refute packages.key?(:'shell'), 'shell is local, should not appear'
    refute packages.key?(:'ast-grep'), 'ast-grep is local, should not appear'
  end

  def test_cached_commit_for_missing_index
    commit = Rulepack::Bump.cached_commit_for(:nonexistent)
    assert_nil commit
  end

  def test_cached_commit_for_checksums_source_fallback
    with_tmpdir do |dir|
      index_path = dir.join('build', 'index.yaml')
      index_path.parent.mkpath
      index_data = {
        version: 3.0,
        packages: {
          'skill-pkg': {
            pkgver: '1.0.0',
            checksums: { source: 'abc123def456' },
            targets: []
          }
        }
      }
      index_path.write(index_data.to_yaml)

      commit = Rulepack::Common.with_paths(build_index_path: index_path) do
        Rulepack::Bump.cached_commit_for(:'skill-pkg')
      end

      assert_equal 'abc123def456', commit
    end
  end

  def test_cached_commit_for_source_sha256_preferred
    with_tmpdir do |dir|
      index_path = dir.join('build', 'index.yaml')
      index_path.parent.mkpath
      index_data = {
        version: 3.0,
        packages: {
          'bundle-pkg': {
            pkgver: '1.0.0',
            source_sha256: 'prefer_this',
            checksums: { source: 'fallback_value' },
            targets: []
          }
        }
      }
      index_path.write(index_data.to_yaml)

      commit = Rulepack::Common.with_paths(build_index_path: index_path) do
        Rulepack::Bump.cached_commit_for(:'bundle-pkg')
      end

      assert_equal 'prefer_this', commit
    end
  end

  def test_date_based_version
    ver = Rulepack::Bump.date_based_version
    assert_match(/\A\d{4}\.\d{2}\.\d{2}\z/, ver)
  end

  def test_update_pkgbuild_preserves_comments_and_formatting
    with_tmpdir do |dir|
      content = <<~YAML
        ---
        # top comment
        pkgname: commented-pkg # trailing comment
        pkgver: '1.0.0'
        pkgrel: 3
        # standalone comment
        pkgdesc: "keep me"
        tags:
          - test # inline comment
      YAML
      pkgbuild = dir.join('commented-pkg', 'PKGBUILD')
      pkgbuild.parent.mkpath
      pkgbuild.write(content)

      written = Rulepack::Bump.update_pkgbuild({ pkgbuild_path: pkgbuild }, '2.0.0')

      assert_equal true, written
      expected = content.sub("pkgver: '1.0.0'", "pkgver: '2.0.0'").sub('pkgrel: 3', 'pkgrel: 1')
      assert_equal expected, pkgbuild.read,
                   'only the pkgver/pkgrel lines may change; comments and formatting survive byte-for-byte'
      parsed = YAML.safe_load(pkgbuild.read)
      assert_equal '2.0.0', parsed['pkgver']
      assert_equal 1, parsed['pkgrel']
    end
  end

  def test_update_pkgbuild_preserves_double_quoting_and_trailing_comment
    with_tmpdir do |dir|
      pkgbuild = dir.join('quoted-pkg', 'PKGBUILD')
      pkgbuild.parent.mkpath
      pkgbuild.write("pkgname: quoted-pkg\npkgver: \"1.0.0\" # pinned\npkgrel: 7\n")

      Rulepack::Bump.update_pkgbuild({ pkgbuild_path: pkgbuild }, '2.0.0')

      assert_includes pkgbuild.read, "pkgver: \"2.0.0\" # pinned\n"
      assert_includes pkgbuild.read, "pkgrel: 1\n"
    end
  end

  def test_update_pkgbuild_unquoted_stays_unquoted
    with_tmpdir do |dir|
      pkgbuild = dir.join('plain-pkg', 'PKGBUILD')
      pkgbuild.parent.mkpath
      pkgbuild.write("pkgname: plain-pkg\npkgver: 1.0.0\npkgrel: 2\n")

      Rulepack::Bump.update_pkgbuild({ pkgbuild_path: pkgbuild }, '2.0.0')

      assert_includes pkgbuild.read, "pkgver: 2.0.0\n"
      refute_includes pkgbuild.read, "pkgver: '2.0.0'"
    end
  end

  def test_update_pkgbuild_inserts_pkgrel_after_pkgver_when_absent
    with_tmpdir do |dir|
      pkgbuild = dir.join('norel-pkg', 'PKGBUILD')
      pkgbuild.parent.mkpath
      pkgbuild.write("pkgname: norel-pkg\npkgver: '0.1.0'\npkgdesc: no pkgrel here\n")

      Rulepack::Bump.update_pkgbuild({ pkgbuild_path: pkgbuild }, '0.2.0')

      lines = pkgbuild.read.lines
      pkgver_idx = lines.index { |line| line.start_with?('pkgver:') }
      assert_equal "pkgrel: 1\n", lines[pkgver_idx + 1],
                   'pkgrel must be inserted immediately after the pkgver line'
      parsed = YAML.safe_load(pkgbuild.read)
      assert_equal '0.2.0', parsed['pkgver']
      assert_equal 1, parsed['pkgrel']
      assert_equal 'no pkgrel here', parsed['pkgdesc']
    end
  end

  def test_invoke_build_restores_index_when_rebuild_fails
    with_tmpdir do |dir|
      index_path = dir.join('build', 'index.yaml')
      index_path.parent.mkpath
      index_path.write({ version: 3.0, packages: { 'pkg' => { source_sha256: 'keep' } } }.to_yaml)

      failure = Rulepack::Result.new(status: :failure, errors: ['build exploded'])
      result = Rulepack::Common.with_paths(Rulepack::Paths.new(root: dir, build_dir: dir.join('build'))) do
        Rulepack::BuildAll.stub(:run, failure) { Rulepack::Bump.invoke_build }
      end

      assert result.failure?, 'a failed rebuild must surface as a failure Result'
      assert_includes result.errors.join(' '), 'restored from backup'
      assert_includes result.errors.join(' '), 'rulepack build'
      assert index_path.exist?, 'the old build index must survive a failed rebuild'
      assert_includes index_path.read, 'keep'
    end
  end

  def test_invoke_build_backup_survives_the_build_dir_wipe
    with_tmpdir do |dir|
      index_path = dir.join('build', 'index.yaml')
      index_path.parent.mkpath
      index_path.write({ version: 3.0, packages: { 'pkg' => { source_sha256: 'keep' } } }.to_yaml)

      # Simulate what the real Build.run does on failure: wipe build/ (where
      # the index lived) before reporting failure. A backup stored inside
      # build/ could not survive this — regression guard for P-AR(c).
      wipe_and_fail = lambda do
        FileUtils.rm_rf(dir.join('build'))
        Rulepack::Result.new(status: :failure, errors: ['build exploded'])
      end
      result = Rulepack::Common.with_paths(Rulepack::Paths.new(root: dir, build_dir: dir.join('build'))) do
        Rulepack::BuildAll.stub(:run, wipe_and_fail) { Rulepack::Bump.invoke_build }
      end

      assert result.failure?
      assert_includes result.errors.join(' '), 'restored from backup'
      assert index_path.exist?, 'the index must be restored from a backup that survived the wipe'
      assert_includes index_path.read, 'keep'
    end
  end

  def test_invoke_build_re_raises_and_restores_when_rebuild_raises
    with_tmpdir do |dir|
      index_path = dir.join('build', 'index.yaml')
      index_path.parent.mkpath
      index_path.write({ version: 3.0, packages: { 'pkg' => { source_sha256: 'keep' } } }.to_yaml)

      Rulepack::Common.with_paths(Rulepack::Paths.new(root: dir, build_dir: dir.join('build'))) do
        Rulepack::BuildAll.stub(:run, lambda { raise RuntimeError, 'kaboom' }) do
          assert_raises(RuntimeError) { Rulepack::Bump.invoke_build }
        end
      end

      assert index_path.exist?, 'an exception mid-rebuild must still restore the old index'
      assert_includes index_path.read, 'keep'
    end
  end

  def test_invoke_build_without_prior_index_reports_build_guidance
    with_tmpdir do |dir|
      failure = Rulepack::Result.new(status: :failure, errors: ['build exploded'])
      result = Rulepack::Common.with_paths(Rulepack::Paths.new(root: dir, build_dir: dir.join('build'))) do
        Rulepack::BuildAll.stub(:run, failure) { Rulepack::Bump.invoke_build }
      end

      assert result.failure?
      assert_includes result.errors.join(' '), 'no build index backup existed'
    end
  end

  def test_invoke_build_returns_build_result_and_cleans_backups
    with_tmpdir do |dir|
      index_path = dir.join('build', 'index.yaml')
      index_path.parent.mkpath
      index_path.write({ version: 3.0, packages: {} }.to_yaml)

      success = Rulepack::Result.new(status: :success, data: { packages_built: 3 }, view: :build)
      result = Rulepack::Common.with_paths(Rulepack::Paths.new(root: dir, build_dir: dir.join('build'))) do
        Rulepack::BuildAll.stub(:run, success) { Rulepack::Bump.invoke_build }
      end

      assert result.success?
      assert_equal 3, result.data[:packages_built]
      assert index_path.exist?
      assert_empty Pathname.glob((dir / 'index.yaml.bak.*').to_s),
                   'backups must be cleaned up after a successful rebuild'
      assert_empty Pathname.glob((dir / 'build.backup.*').to_s),
                   'the build_dir backup must be cleaned up after a successful rebuild'
    end
  end

  def test_invoke_build_restores_build_dir_artifacts_when_rebuild_fails
    with_tmpdir do |dir|
      build_dir = dir.join('build')
      index_path = build_dir.join('index.yaml')
      index_path.parent.mkpath
      index_path.write({ version: 3.0, packages: { 'pkg' => { source_sha256: 'keep' } } }.to_yaml)
      artifact = build_dir.join('opencode', 'pkg', 'out.md')
      artifact.parent.mkpath
      artifact.write('old artifact')

      # Simulate the real Build.run wipe plus partial garbage, then failure.
      wipe_and_fail = lambda do
        FileUtils.rm_rf(build_dir)
        build_dir.mkpath
        build_dir.join('garbage.txt').write('garbage')
        Rulepack::Result.new(status: :failure, errors: ['build exploded'])
      end
      result = Rulepack::Common.with_paths(Rulepack::Paths.new(root: dir, build_dir: build_dir)) do
        Rulepack::BuildAll.stub(:run, wipe_and_fail) { Rulepack::Bump.invoke_build }
      end

      assert result.failure?
      assert_equal 'old artifact', artifact.read,
                   'build/ artifacts must be restored, not left wiped/stale, after a failed rebuild'
      refute build_dir.join('garbage.txt').exist?, 'partial rebuild output must not survive the restore'
      assert_includes index_path.read, 'keep'
      assert_empty Pathname.glob((dir / 'build.backup.*').to_s),
                   'the build_dir backup must be cleaned up after restoring it'
    end
  end

  def test_invoke_build_restores_build_dir_artifacts_when_rebuild_raises
    with_tmpdir do |dir|
      build_dir = dir.join('build')
      index_path = build_dir.join('index.yaml')
      index_path.parent.mkpath
      index_path.write({ version: 3.0, packages: { 'pkg' => { source_sha256: 'keep' } } }.to_yaml)
      artifact = build_dir.join('opencode', 'pkg', 'out.md')
      artifact.parent.mkpath
      artifact.write('old artifact')

      wipe_and_raise = lambda do
        FileUtils.rm_rf(build_dir)
        raise RuntimeError, 'kaboom'
      end
      Rulepack::Common.with_paths(Rulepack::Paths.new(root: dir, build_dir: build_dir)) do
        Rulepack::BuildAll.stub(:run, wipe_and_raise) do
          assert_raises(RuntimeError) { Rulepack::Bump.invoke_build }
        end
      end

      assert_equal 'old artifact', artifact.read,
                   'an exception mid-rebuild must still restore the old build/ artifacts'
      assert_includes index_path.read, 'keep'
      assert_empty Pathname.glob((dir / 'build.backup.*').to_s),
                   'the build_dir backup must be cleaned up after restoring it'
    end
  end

  def test_invoke_build_success_cleanup_failure_does_not_roll_back
    with_tmpdir do |dir|
      build_dir = dir.join('build')
      index_path = build_dir.join('index.yaml')
      index_path.parent.mkpath
      index_path.write({ version: 3.0, packages: { 'pkg' => { source_sha256: 'old' } } }.to_yaml)
      artifact = build_dir.join('opencode', 'pkg', 'out.md')
      artifact.parent.mkpath
      artifact.write('old artifact')

      succeed_and_rewrite = lambda do
        artifact.write('new artifact')
        index_path.write({ version: 3.0, packages: { 'pkg' => { source_sha256: 'new' } } }.to_yaml)
        Rulepack::Result.new(status: :success, data: { packages_built: 1 }, view: :build)
      end

      original_rm_rf = FileUtils.method(:rm_rf)
      failing_rm_rf = lambda do |path, *args, **kwargs|
        raise RuntimeError, 'rm exploded' if path.to_s.include?('build.backup.')

        original_rm_rf.call(path, *args, **kwargs)
      end

      result = nil
      Rulepack::Common.with_paths(Rulepack::Paths.new(root: dir, build_dir: build_dir)) do
        FileUtils.stub(:rm_rf, failing_rm_rf) do
          Rulepack::BuildAll.stub(:run, succeed_and_rewrite) { result = Rulepack::Bump.invoke_build }
        end
      end

      assert result.success?, 'a cleanup failure must not turn a successful rebuild into a failure'
      assert_equal 'new artifact', artifact.read,
                   'cleanup failure must not roll the new build back to the old backup'
      assert_includes index_path.read, 'new'
      refute_empty Pathname.glob((dir / 'build.backup.*').to_s),
                   'the undeletable backup stays behind (logged best-effort), it is not fatal'
    end
  end

  def test_invoke_build_restore_cp_failure_keeps_backup_and_returns_failure_result
    with_tmpdir do |dir|
      build_dir = dir.join('build')
      index_path = build_dir.join('index.yaml')
      index_path.parent.mkpath
      index_path.write({ version: 3.0, packages: { 'pkg' => { source_sha256: 'keep' } } }.to_yaml)
      artifact = build_dir.join('opencode', 'pkg', 'out.md')
      artifact.parent.mkpath
      artifact.write('old artifact')

      wipe_and_fail = lambda do
        FileUtils.rm_rf(build_dir)
        build_dir.mkpath
        build_dir.join('garbage.txt').write('garbage')
        Rulepack::Result.new(status: :failure, errors: ['build exploded'])
      end

      original_cp_r = FileUtils.method(:cp_r)
      failing_cp_r = lambda do |src, dst, *args, **kwargs|
        if dst.to_s.include?('restore-tmp')
          Pathname.new(dst.to_s).mkpath
          Pathname.new(dst.to_s).join('partial.txt').write('partial')
          raise RuntimeError, 'cp exploded'
        end

        original_cp_r.call(src, dst, *args, **kwargs)
      end

      result = nil
      Rulepack::Common.with_paths(Rulepack::Paths.new(root: dir, build_dir: build_dir)) do
        FileUtils.stub(:cp_r, failing_cp_r) do
          Rulepack::BuildAll.stub(:run, wipe_and_fail) { result = Rulepack::Bump.invoke_build }
        end
      end

      assert result.failure?, 'a failed restore must surface as a failure Result, not raise'
      backups = Pathname.glob((dir / 'build.backup.*').to_s)
      refute_empty backups, 'the backup must be kept when the restore copy fails'
      assert_includes result.errors.join(' '), 'backup kept at'
      assert_includes result.errors.join(' '), backups.first.to_s,
                      'guidance must name the kept backup path for manual recovery'
      assert_equal 'old artifact', backups.first.join('opencode', 'pkg', 'out.md').read
      assert build_dir.exist?, 'the current build/ must not be lost when the restore copy fails midway'
      assert_empty Pathname.glob((dir / 'build.restore-tmp.*').to_s),
                   'the partial restore temp dir must be cleaned up'
    end
  end

  def test_backup_build_dir_cp_failure_leaves_no_partial_backup
    with_tmpdir do |dir|
      build_dir = dir.join('build')
      build_dir.mkpath
      build_dir.join('out.md').write('old')

      failing_cp_r = lambda do |_src, dst, *_args, **_kwargs|
        Pathname.new(dst.to_s).mkpath
        Pathname.new(dst.to_s).join('partial.txt').write('partial')
        raise RuntimeError, 'cp exploded'
      end

      FileUtils.stub(:cp_r, failing_cp_r) do
        assert_raises(RuntimeError) { Rulepack::Bump.backup_build_dir(build_dir) }
      end

      assert_empty Pathname.glob((dir / 'build.backup.*').to_s),
                   'a failed backup copy must not leak a partial backup dir'
      assert_equal 'old', build_dir.join('out.md').read, 'the source build/ must be intact'

      first = Rulepack::Bump.backup_build_dir(build_dir)
      second = Rulepack::Bump.backup_build_dir(build_dir)
      refute_equal first.to_s, second.to_s, 'backup names must be unique beyond the pid (thread-safe)'
      FileUtils.rm_rf(first)
      FileUtils.rm_rf(second)
    end
  end

  def test_invoke_build_restores_and_re_raises_on_interrupt
    with_tmpdir do |dir|
      build_dir = dir.join('build')
      index_path = build_dir.join('index.yaml')
      index_path.parent.mkpath
      index_path.write({ version: 3.0, packages: { 'pkg' => { source_sha256: 'keep' } } }.to_yaml)
      artifact = build_dir.join('opencode', 'pkg', 'out.md')
      artifact.parent.mkpath
      artifact.write('old artifact')

      wipe_and_interrupt = lambda do
        FileUtils.rm_rf(build_dir)
        raise Interrupt
      end

      Rulepack::Common.with_paths(Rulepack::Paths.new(root: dir, build_dir: build_dir)) do
        Rulepack::BuildAll.stub(:run, wipe_and_interrupt) do
          assert_raises(Interrupt) { Rulepack::Bump.invoke_build }
        end
      end

      assert_equal 'old artifact', artifact.read,
                   'an Interrupt mid-rebuild must still restore the old build/ artifacts'
      assert_includes index_path.read, 'keep'
      assert_empty Pathname.glob((dir / 'build.backup.*').to_s),
                   'the build_dir backup must be cleaned up after restoring it'
    end
  end

  def test_invoke_build_without_prior_build_discards_partial_output_on_failure
    with_tmpdir do |dir|
      build_dir = dir.join('build')

      partial_and_fail = lambda do
        build_dir.mkpath
        build_dir.join('garbage.txt').write('garbage')
        build_dir.join('index.yaml').write('partial')
        Rulepack::Result.new(status: :failure, errors: ['build exploded'])
      end

      result = Rulepack::Common.with_paths(Rulepack::Paths.new(root: dir, build_dir: build_dir)) do
        Rulepack::BuildAll.stub(:run, partial_and_fail) { Rulepack::Bump.invoke_build }
      end

      assert result.failure?
      refute build_dir.exist?,
             'partial build/ output must be discarded when no prior build existed to restore'
      assert_includes result.errors.join(' '), 'no build index backup existed'
    end
  end

  def test_apply_with_failed_rebuild_downgrades_status_to_failure
    info = { url: 'https://example.git', ref: 'main', path: '.', depth: 1,
             pkgver: '0.1.0', pkgver_func: nil,
             pkgbuild_path: Pathname.new('dummy'), pkg_data: {} }
    upstream = { testpkg: { status: :changed, remote: 'a' * 40, cached: 'b' * 40, message: 'changed' } }
    rebuild = Rulepack::Result.new(status: :failure, errors: ['boom'])

    result = Rulepack::Bump.stub(:discover_git_packages, { testpkg: info }) do
      Rulepack::Bump.stub(:check_upstream, ->(_packages) { upstream }) do
        Rulepack::Bump.stub(:compute_new_version, ['9.9.9', :pkgver_func, nil, nil]) do
          Rulepack::Bump.stub(:update_pkgbuild, nil) do
            Rulepack::Bump.stub(:invalidate_cache, nil) do
              Rulepack::Bump.stub(:invoke_build, rebuild) do
                Rulepack::Bump.run_unscoped(apply: true)
              end
            end
          end
        end
      end
    end

    assert_equal :failure, result.status, 'a failed rebuild must fail the bump, not exit 0'
    assert_includes result.errors, 'boom'
    assert result.data[:bump][:applied]
  end

  def test_cli_parses_apply_flag
    opts = Rulepack::CliParser.parse(['--apply'])
    assert opts[:apply]
    assert_nil opts[:package_name]
  end

  def test_cli_parses_apply_with_package_positional
    opts = Rulepack::CliParser.parse(['--apply', 'vibe-security'])
    assert opts[:apply]
    assert_equal 'vibe-security', opts[:package_name]
  end

  def test_update_pkgbuild_string_keys
    with_tmpdir do |dir|
      pkgbuild = dir.join('test-pkg', 'PKGBUILD')
      pkgbuild.parent.mkpath
      pkgbuild.write({ 'pkgname' => 'test-pkg', 'pkgver' => '1.0.0', 'pkgrel' => 1 }.to_yaml)

      info = { pkgbuild_path: pkgbuild }
      written = Rulepack::Bump.update_pkgbuild(info, '2.0.0')

      raw = pkgbuild.read
      parsed = YAML.safe_load(raw)
      assert_equal '2.0.0', parsed['pkgver']
      assert_equal 1, parsed['pkgrel']
      assert_equal true, written, 'a real version change must report written: true'
      refute_match(/^:pkgver:/, raw, 'PKGBUILD must use string keys, not symbol keys')

      skipped = Rulepack::Bump.update_pkgbuild(info, '2.0.0')
      assert_equal false, skipped, 'an identical version must skip the write and report written: false'
    end
  end

  def test_update_pkgbuild_preserves_fields
    with_tmpdir do |dir|
      original = {
        'pkgname' => 'my-pkg',
        'pkgver' => '0.5.0',
        'pkgrel' => 3,
        'epoch' => 1,
        'pkgdesc' => 'A test package',
        'tags' => %w[test demo]
      }
      pkgbuild = dir.join('my-pkg', 'PKGBUILD')
      pkgbuild.parent.mkpath
      pkgbuild.write(original.to_yaml)

      info = { pkgbuild_path: pkgbuild }
      Rulepack::Bump.update_pkgbuild(info, '1.0.0')

      parsed = YAML.safe_load(pkgbuild.read)
      assert_equal 'my-pkg', parsed['pkgname']
      assert_equal '1.0.0', parsed['pkgver']
      assert_equal 1, parsed['pkgrel']
      assert_equal 1, parsed['epoch']
      assert_equal 'A test package', parsed['pkgdesc']
      assert_equal %w[test demo], parsed['tags']
    end
  end

  def test_update_pkgbuild_no_change_if_same_version
    with_tmpdir do |dir|
      pkgbuild = dir.join('test-pkg', 'PKGBUILD')
      pkgbuild.parent.mkpath
      original_content = { 'pkgname' => 'test-pkg', 'pkgver' => '1.0.0', 'pkgrel' => 5 }.to_yaml
      pkgbuild.write(original_content)

      info = { pkgbuild_path: pkgbuild }
      Rulepack::Bump.update_pkgbuild(info, '1.0.0')

      assert_equal original_content, pkgbuild.read, 'File should not change if version is same'
    end
  end

  def test_fetch_remote_head_git_uses_end_of_options_separator
    url = 'https://github.com/example/repo.git'
    ref = 'main'

    captured = nil
    Open3.stub :capture3, lambda { |*args| captured = args; ['', '', Struct.new(:success?).new(false)] } do
      Rulepack::Bump.fetch_remote_head_git(url, ref)
    end

    assert captured, 'Open3.capture3 was not called'
    dash_index = captured.index('--')
    url_index = captured.index(url)
    ref_index = captured.index(ref)

    assert dash_index, 'Expected -- separator in git ls-remote call'
    assert dash_index < url_index, 'Expected -- before url'
    assert dash_index < ref_index, 'Expected -- before ref'
  end

  def test_fetch_remote_head_git_picks_exact_ref_among_pattern_matches
    url = 'https://github.com/example/repo.git'
    stdout = +"3d5a03d8ecc901d08c33d3ec8387151eff543937\trefs/heads/changeset-release/main\n" \
             "dc4eb4d7e5e8c7a6720fb10d7823984ad11b49bf\trefs/heads/main\n"
    ok_status = Struct.new(:success?).new(true)
    result = nil
    Open3.stub :capture3, lambda { |*args| [stdout, '', ok_status] } do
      result = Rulepack::Bump.fetch_remote_head_git(url, 'main')
    end

    assert_equal 'dc4eb4d7e5e8c7a6720fb10d7823984ad11b49bf', result[:commit]
  end

  def test_fetch_remote_head_http_rejects_gitlab_without_calling_github_api
    called = false
    fetcher = lambda do |*_args|
      called = true
      '{}'
    end

    result = Rulepack::Common.stub(:fetch_with_redirects, fetcher) do
      Rulepack::Bump.fetch_remote_head_http('https://gitlab.com/example/repo.git', 'main')
    end

    refute called, 'a GitLab URL must never be sent to the GitHub API'
    assert_includes result[:error], 'GitLab'
    assert_includes result[:error], 'Install git'
  end

  # ─── Scoped seam (ui:/paths:) ────────────────────────────────────────────────

  def test_run_accepts_ui_and_paths_keywords
    # The seam contract every backend honors: run(options, paths:, ui:) must
    # open the given scopes, not raise unknown-keyword (Ruby 4).
    with_tmpdir do |dir|
      result = Rulepack::Bump.stub(:discover_git_packages, {}) do
        Rulepack::Bump.run({}, paths: Rulepack::Paths.for_root(dir), ui: Rulepack::UI::Null.new)
      end

      assert_instance_of Rulepack::Result, result
      assert result.success?, 'no git-sourced packages → success'
    end
  end

  # ─── Version provenance ──────────────────────────────────────────────────────

  def test_compute_new_version_without_pkgver_func_is_date_default
    ver, source, reason = Rulepack::Bump.compute_new_version({ pkgver_func: nil })

    assert_match(/\A\d{4}\.\d{2}\.\d{2}\z/, ver)
    assert_equal :date_default, source
    assert_nil reason
  end

  def test_run_pkgver_func_failure_yields_date_fallback_tuple
    info = { url: 'https://example.git', ref: 'main', path: '.', depth: 1,
             pkgver_func: 'echo boom >&2; exit 3' }

    Rulepack::Common.stub(:fetch_git_source, nil) do
      ver, source, reason, detail = Rulepack::Bump.run_pkgver_func(info)

      assert_match(/\A\d{4}\.\d{2}\.\d{2}\z/, ver)
      assert_equal :date_fallback, source
      assert_equal :script_failed, reason
      assert_includes detail, 'boom', 'detail must carry the script stderr, not a harness error'
    end
  end

  def test_run_pkgver_func_success_yields_script_version
    info = { url: 'https://example.git', ref: 'main', path: '.', depth: 1,
             pkgver_func: 'echo 2.3.4' }

    Rulepack::Common.stub(:fetch_git_source, nil) do
      result = Rulepack::Bump.run_pkgver_func(info)

      assert_equal ['2.3.4', :pkgver_func, nil, nil], result
    end
  end

  def test_run_pkgver_func_empty_output_yields_empty_output_fallback
    info = { url: 'https://example.git', ref: 'main', path: '.', depth: 1,
             pkgver_func: 'true' }

    Rulepack::Common.stub(:fetch_git_source, nil) do
      ver, source, reason = Rulepack::Bump.run_pkgver_func(info)

      assert_match(/\A\d{4}\.\d{2}\.\d{2}\z/, ver)
      assert_equal :date_fallback, source
      assert_equal :empty_output, reason
    end
  end

  def test_apply_records_pkgver_func_provenance_in_result_data
    info = { url: 'https://example.git', ref: 'main', path: '.', depth: 1,
             pkgver: '0.1.0', pkgver_func: 'echo 2.3.4',
             pkgbuild_path: Pathname.new('dummy'), pkg_data: {} }
    upstream = { testpkg: { status: :changed, remote: 'a' * 40, cached: 'b' * 40, message: 'changed' } }

    result = run_apply_stubbed(info, upstream, compute: ->(_info) { ['2.3.4', :pkgver_func, nil, nil] })

    entry = result.data[:bump][:packages][:testpkg]
    assert_equal '2.3.4', entry[:applied_version]
    assert_equal :pkgver_func, entry[:version_source]
    assert_equal true, entry[:written]
    refute entry.key?(:fallback_reason), 'a real script version is not a fallback'
  end

  def test_apply_records_date_fallback_provenance_in_result_data
    info = { url: 'https://example.git', ref: 'main', path: '.', depth: 1,
             pkgver: '0.1.0', pkgver_func: 'exit 1',
             pkgbuild_path: Pathname.new('dummy'), pkg_data: {} }
    upstream = { testpkg: { status: :changed, remote: 'a' * 40, cached: 'b' * 40, message: 'changed' } }

    result = run_apply_stubbed(info, upstream,
                               compute: ->(_info) { ['2026.10.04', :date_fallback, :script_failed, 'git exploded'] })

    entry = result.data[:bump][:packages][:testpkg]
    assert_equal '2026.10.04', entry[:applied_version]
    assert_equal :date_fallback, entry[:version_source]
    assert_equal :script_failed, entry[:fallback_reason]
    assert_equal true, entry[:written]
  end

  def run_apply_stubbed(info, upstream, compute:)
    Rulepack::Bump.stub(:discover_git_packages, { testpkg: info }) do
      Rulepack::Bump.stub(:check_upstream, ->(_packages) { upstream }) do
        Rulepack::Bump.stub(:compute_new_version, compute) do
          Rulepack::Bump.stub(:update_pkgbuild, true) do
            Rulepack::Bump.stub(:invalidate_cache, nil) do
              Rulepack::Bump.stub(:invoke_build, Rulepack::Result.new(status: :success)) do
                Rulepack::Bump.run_unscoped(apply: true)
              end
            end
          end
        end
      end
    end
  end
end
