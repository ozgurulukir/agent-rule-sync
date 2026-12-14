# frozen_string_literal: true

require_relative 'helper'
require_relative '../lib/rulepack/verify'
require 'digest'
require 'yaml'

class TestVerifyCheck < Minitest::Test
  def test_check_returns_result
    result = Rulepack::Verify.check({ target: 'opencode' })
    assert result.success? || result.partial?
    assert result.data.key?(:ok)
    assert result.data.key?(:drift)
    assert result.data.key?(:orphans)
    assert result.data.key?(:platforms)
  end

  # ─── Orphan-only status ──────────────────────────────────────────────────────
  # Orphans are manual items, not drift: an orphan-only verify is :success
  # (data still reports the orphans); genuine drift stays :partial.

  def sandbox_paths_with_pkg(content:, orphan: false)
    tmpdir = Dir.mktmpdir('rulepack-verify-check-')
    root = Pathname.new(tmpdir)
    build_dir = root.join('build')
    install_dir = root.join('install')
    build_dir.mkpath
    install_dir.mkpath

    registry_dir = root.join('data', 'registry')
    registry_dir.mkpath
    (registry_dir / 'platforms.yaml').write({
      opencode: {
        display_name: 'OpenCode (sandbox)',
        type: 'directory',
        scope: 'user',
        base_path: install_dir.to_s,
        rules_dir: 'rules',
        skills_dir: 'skills'
      }
    }.to_yaml)

    checksum = Digest::SHA256.hexdigest(content)
    targets = [{ platform: 'opencode', format: 'directory', output: 'test-rule.md', checksum: checksum }]
    index = {
      version: 3.0,
      generated: Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ'),
      packages: {
        'test-pkg' => {
          pkgname: 'test-pkg', pkgver: '1.0.0', targets: targets,
          installed: [{ platform: 'opencode', version: '1.0.0', output: 'test-rule.md', checksum: checksum,
                        installed_at: Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ'), pkgrel: 1, epoch: 0 }]
        }
      }
    }
    (install_dir / 'index.yaml').write(index.to_yaml)

    installed_file = install_dir.join('rules', 'test-rule.md')
    installed_file.parent.mkpath
    installed_file.write(content)
    install_dir.join('rules', 'manual-skill.md').write("# manual\n") if orphan

    [Rulepack::Paths.new(root: root, build_dir: build_dir, index_yaml_path: install_dir.join('index.yaml')), tmpdir]
  end

  def test_orphan_only_verify_is_success_with_orphans_reported
    paths, tmpdir = sandbox_paths_with_pkg(content: "# good\n", orphan: true)
    result = Rulepack::Verify.check({ target: 'opencode' }, paths: paths)
    assert result.success?, "orphan-only verify should succeed, got #{result.status}"
    assert_equal 0, result.data[:drift]
    assert_equal 1, result.data[:ok]
    assert_equal 1, result.data[:orphans], 'orphan must still be reported in data'
    assert_equal 1, result.data[:platforms].first[:orphans].size
  ensure
    FileUtils.rm_rf(tmpdir) if tmpdir
  end

  def test_drift_verify_is_partial_even_with_orphans
    paths, tmpdir = sandbox_paths_with_pkg(content: "# drifted\n", orphan: true)
    # Corrupt the recorded checksum so the on-disk content counts as drift.
    index = Rulepack::IO.load_yaml(paths.index_yaml_path)
    index[:packages][:'test-pkg'][:installed].first[:checksum] = Digest::SHA256.hexdigest("# original\n")
    paths.index_yaml_path.write(index.to_yaml)

    result = Rulepack::Verify.check({ target: 'opencode' }, paths: paths)
    assert result.partial?, "drift verify should be partial, got #{result.status}"
    assert_equal 1, result.data[:drift]
    assert_equal 1, result.data[:orphans]
  ensure
    FileUtils.rm_rf(tmpdir) if tmpdir
  end

  def test_check_with_no_index
    # Temporarily override index path to a non-existent location
    paths = Rulepack::Paths.new(root: Pathname.new('/tmp/rulepack-no-index-xyz'))
    result = Rulepack::Common.with_paths(paths) { Rulepack::Verify.check({ target: 'opencode' }) }
    assert result.failure?
    assert_match(/Installed index not found/, result.errors.first)
  end
end
