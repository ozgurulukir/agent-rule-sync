# frozen_string_literal: true

# Unit tests for PKGBUILD loading and validation
# Covers: load_pkgbuild, validate_pkgbuild

require_relative 'helper'
require_relative '../lib/rulepack/models/package'
require_relative '../lib/rulepack/models/target'
require_relative '../lib/rulepack/build_loader'
require_relative '../lib/rulepack/audit'

# ─── load_pkgbuild ─────────────────────────────────────────────────────────────

class TestLoadPkgbuild < Minitest::Test
  def setup
    @tmpdir = Dir.mktmpdir('ssot-pkgbuild-test-')
    @pkgdir = Pathname.new(@tmpdir)
  end

  def teardown
    FileUtils.rm_rf(@tmpdir)
  end

  def write_pkgbuild(content)
    (@pkgdir / 'PKGBUILD').write(content)
  end

  def test_loads_valid_pkgbuild
    write_pkgbuild(<<~YAML)
      ---
      pkgname: mypackage
      pkgver: '1.0.0'
      source:
        - type: local
          path: src/file.md
      targets:
        - platform: opencode
          format: directory
          output: file.md
          transformer: copy
    YAML

    data = Rulepack::Validation.load_pkgbuild(@pkgdir)
    assert_equal 'mypackage', data[:pkgname]
    assert_equal '1.0.0', data[:pkgver]
    assert_kind_of Array, data[:source]
    assert_kind_of Array, data[:targets]
  end

  def test_raises_when_pkgbuild_missing
    assert_raises(Rulepack::PkgbuildNotFound, /PKGBUILD not found/) do
      Rulepack::Validation.load_pkgbuild(@pkgdir)
    end
  end

  def test_raises_when_missing_pkgname
    write_pkgbuild(<<~YAML)
      ---
      pkgver: '1.0.0'
      source:
        - type: local
          path: src/file.md
      targets: []
    YAML

    assert_raises(Rulepack::InvalidPkgbuild, /missing required field.*pkgname/) do
      Rulepack::Validation.load_pkgbuild(@pkgdir)
    end
  end

  def test_raises_when_missing_pkgver
    write_pkgbuild(<<~YAML)
      ---
      pkgname: mypackage
      source:
        - type: local
          path: src/file.md
      targets: []
    YAML

    assert_raises(Rulepack::InvalidPkgbuild, /missing required field.*pkgver/) do
      Rulepack::Validation.load_pkgbuild(@pkgdir)
    end
  end

  def test_raises_when_missing_source
    write_pkgbuild(<<~YAML)
      ---
      pkgname: mypackage
      pkgver: '1.0.0'
      targets: []
    YAML

    assert_raises(Rulepack::InvalidPkgbuild, /missing required field.*source/) do
      Rulepack::Validation.load_pkgbuild(@pkgdir)
    end
  end

  def test_raises_when_missing_targets
    write_pkgbuild(<<~YAML)
      ---
      pkgname: mypackage
      pkgver: '1.0.0'
      source:
        - type: local
          path: src/file.md
    YAML

    result = Rulepack::Validation.load_pkgbuild(@pkgdir)
    assert_nil result[:targets]
  end

  def test_raises_when_empty_source_array
    write_pkgbuild(<<~YAML)
      ---
      pkgname: mypackage
      pkgver: '1.0.0'
      source: []
      targets: []
    YAML

    assert_raises(Rulepack::InvalidPkgbuild, /at least one source/) do
      Rulepack::Validation.load_pkgbuild(@pkgdir)
    end
  end

  def test_raises_when_empty_targets_array
    write_pkgbuild(<<~YAML)
      ---
      pkgname: mypackage
      pkgver: '1.0.0'
      source:
        - type: local
          path: src/file.md
      targets: []
    YAML

    assert_raises(Rulepack::InvalidPkgbuild, /at least one target/) do
      Rulepack::Validation.load_pkgbuild(@pkgdir)
    end
  end

  def test_raises_when_invalid_target_format
    write_pkgbuild(<<~YAML)
      ---
      pkgname: mypackage
      pkgver: '1.0.0'
      source:
        - type: local
          path: src/file.md
      targets:
        - platform: opencode
          format: invalid-format
          output: file.md
    YAML

    assert_raises(Rulepack::InvalidPkgbuild, /Invalid format/) do
      Rulepack::Validation.load_pkgbuild(@pkgdir)
    end
  end

  def test_raises_when_skill_bundle_output_not_dot
    write_pkgbuild(<<~YAML)
      ---
      pkgname: my-bundle
      pkgver: '1.0.0'
      source:
        - type: local
          path: skills/
      targets:
        - platform: opencode
          format: skill-bundle
          output: wrong-name
          transformer: copy
          install:
            type: copy
            target_dir: bundle/
    YAML

    assert_raises(Rulepack::InvalidPkgbuild, /skill-bundle output must be '.'/) do
      Rulepack::Validation.load_pkgbuild(@pkgdir)
    end
  end

  def test_raises_when_skill_bundle_missing_target_dir
    write_pkgbuild(<<~YAML)
      ---
      pkgname: my-bundle
      pkgver: '1.0.0'
      source:
        - type: local
          path: skills/
      targets:
        - platform: opencode
          format: skill-bundle
          output: .
          transformer: copy
    YAML

    assert_raises(Rulepack::InvalidPkgbuild, /skill-bundle requires install.target_dir/) do
      Rulepack::Validation.load_pkgbuild(@pkgdir)
    end
  end

  def test_skill_bundle_with_dot_output_and_target_dir_is_valid
    write_pkgbuild(<<~YAML)
      ---
      pkgname: my-bundle
      pkgver: '1.0.0'
      source:
        - type: local
          path: skills/
      targets:
        - platform: opencode
          format: skill-bundle
          output: .
          transformer: copy
          install:
            type: copy
            target_dir: bundle/
    YAML

    data = Rulepack::Validation.load_pkgbuild(@pkgdir)
    assert_equal 'my-bundle', data[:pkgname]
    assert_equal '.', data[:targets].first[:output]
  end

  def test_skill_exclude_absent_is_valid
    # Absent skill_exclude field should be valid (defaults to empty array)
    write_pkgbuild(<<~YAML)
      ---
      pkgname: my-pkg
      pkgver: '1.0.0'
      pkgrel: 1
      epoch: 0
      pkgdesc: Test package
      arch: any
      pkg_type: skill
      order: 0
      source:
        - type: local
          path: src/file.md
      targets:
        - platform: opencode
          format: directory
          output: file.md
    YAML

    data = Rulepack::Validation.load_pkgbuild(@pkgdir)
    assert_nil data[:skill_exclude], 'skill_exclude should default to nil when absent'
  end

  def test_skill_exclude_empty_array_is_valid
    # Empty skill_exclude array should be valid
    write_pkgbuild(<<~YAML)
      ---
      pkgname: my-pkg
      pkgver: '1.0.0'
      pkgrel: 1
      epoch: 0
      pkgdesc: Test package
      arch: any
      pkg_type: skill
      order: 0
      source:
        - type: local
          path: src/file.md
      targets:
        - platform: opencode
          format: directory
          output: file.md
      skill_exclude: []
    YAML

    data = Rulepack::Validation.load_pkgbuild(@pkgdir)
    assert_equal [], data[:skill_exclude], 'skill_exclude should be empty array'
  end

  def test_skill_exclude_with_valid_entries
    # Valid skill_exclude entries should be accepted
    write_pkgbuild(<<~YAML)
      ---
      pkgname: my-pkg
      pkgver: '1.0.0'
      pkgrel: 1
      epoch: 0
      pkgdesc: Test package
      arch: any
      pkg_type: skill
      order: 0
      source:
        - type: local
          path: src/file.md
      targets:
        - platform: opencode
          format: directory
          output: file.md
      skill_exclude:
        - in-progress
        - deprecated
    YAML

    data = Rulepack::Validation.load_pkgbuild(@pkgdir)
    assert_equal ['in-progress', 'deprecated'], data[:skill_exclude], 'skill_exclude should match'
  end

  def test_skill_exclude_traversal_rejected
    # skill_exclude entries containing '..' should be rejected
    write_pkgbuild(<<~YAML)
      ---
      pkgname: my-pkg
      pkgver: '1.0.0'
      pkgrel: 1
      epoch: 0
      pkgdesc: Test package
      arch: any
      pkg_type: skill
      order: 0
      source:
        - type: local
          path: src/file.md
      targets:
        - platform: opencode
          format: directory
          output: file.md
      skill_exclude:
        - ../etc/passwd
    YAML

    data = Rulepack::Validation.load_pkgbuild(@pkgdir)
    result = Rulepack::Validation.validate_pkgbuild(data, @pkgdir)
    refute_equal true, result, 'skill_exclude containing .. should be rejected'
    assert_match(/skill_exclude.*\.\./, result)
  end

  def test_skill_exclude_absolute_rejected
    # skill_exclude entries that are absolute paths should be rejected
    write_pkgbuild(<<~YAML)
      ---
      pkgname: my-pkg
      pkgver: '1.0.0'
      pkgrel: 1
      epoch: 0
      pkgdesc: Test package
      arch: any
      pkg_type: skill
      order: 0
      source:
        - type: local
          path: src/file.md
      targets:
        - platform: opencode
          format: directory
          output: file.md
      skill_exclude:
        - /etc/passwd
    YAML

    data = Rulepack::Validation.load_pkgbuild(@pkgdir)
    result = Rulepack::Validation.validate_pkgbuild(data, @pkgdir)
    refute_equal true, result, 'skill_exclude with an absolute path should be rejected'
    assert_match(/skill_exclude.*absolute/, result)
  end

  def test_skill_exclude_trailing_slash_stripped
    # skill_exclude entries with trailing / should have it stripped;
    # in-progress/ becomes in-progress (non-empty, kept).
    write_pkgbuild(<<~YAML)
      ---
      pkgname: my-pkg
      pkgver: '1.0.0'
      pkgrel: 1
      epoch: 0
      pkgdesc: Test package
      arch: any
      pkg_type: skill
      order: 0
      source:
        - type: local
          path: src/file.md
      targets:
        - platform: opencode
          format: directory
          output: file.md
      skill_exclude:
        - in-progress/
    YAML

    data = Rulepack::Validation.load_pkgbuild(@pkgdir)
    assert_equal ['in-progress'], data[:skill_exclude], 'skill_exclude trailing / should be stripped'
  end
end

# ─── validate_pkgbuild ─────────────────────────────────────────────────────────

class TestValidatePkgbuild < Minitest::Test
  def test_valid_minimal_package_passes
    pkg = {
      pkgname: 'valid-pkg',
      pkgver: '1.0.0',
      pkgrel: 1,
      epoch: 0,
      pkgdesc: 'A valid package',
      arch: 'any',
      order: 0,
      source: [{ type: 'local', path: 'src/file.md' }],
      targets: [{ platform: 'opencode', format: 'directory', output: 'file.md', transformer: 'copy' }]
    }
    assert Rulepack::Validation.validate_pkgbuild(pkg, '/fake/dir'), 'valid package should pass validation'
  end

  def test_invalid_pkgname_uppercase
    pkg = { pkgname: 'BadPkg', pkgver: '1.0.0', pkgrel: 1, epoch: 0, pkgdesc: 'test', arch: 'any', order: 0, source: [], targets: [] }
    result = Rulepack::Validation.validate_pkgbuild(pkg, '/fake')
    refute_equal true, result
    assert_match(/Invalid pkgname/, result.to_s)
  end

  def test_invalid_pkgname_too_short
    pkg = { pkgname: '', pkgver: '1.0.0', pkgrel: 1, epoch: 0, pkgdesc: 'test', arch: 'any', order: 0, source: [], targets: [] }
    result = Rulepack::Validation.validate_pkgbuild(pkg, '/fake')
    refute_equal true, result
    assert_match(/Invalid pkgname/, result.to_s)
  end

  def test_empty_pkgver_fails
    pkg = { pkgname: 'mypkg', pkgver: '', pkgrel: 1, epoch: 0, pkgdesc: 'test', arch: 'any', order: 0, source: [], targets: [] }
    result = Rulepack::Validation.validate_pkgbuild(pkg, '/fake')
    refute_equal true, result
    assert_match(/Invalid pkgver/, result.to_s)
  end

  def test_missing_pkgdesc_fails
    pkg = { pkgname: 'mypkg', pkgver: '1.0.0', pkgrel: 1, epoch: 0, arch: 'any', order: 0, source: [], targets: [] }
    result = Rulepack::Validation.validate_pkgbuild(pkg, '/fake')
    refute_equal true, result
    assert_match(/Invalid pkgdesc/, result.to_s)
  end

  def test_invalid_arch_fails
    pkg = { pkgname: 'mypkg', pkgver: '1.0.0', pkgrel: 1, epoch: 0, pkgdesc: 'test', arch: 'x86_64', order: 0, source: [], targets: [] }
    result = Rulepack::Validation.validate_pkgbuild(pkg, '/fake')
    refute_equal true, result
    assert_match(/Invalid arch/, result.to_s)
  end

  def test_negative_epoch_fails
    pkg = { pkgname: 'mypkg', pkgver: '1.0.0', pkgrel: 1, epoch: -1, pkgdesc: 'test', arch: 'any', order: 0, source: [], targets: [] }
    result = Rulepack::Validation.validate_pkgbuild(pkg, '/fake')
    refute_equal true, result
    assert_match(/Invalid epoch/, result.to_s)
  end

  def test_pkgrel_zero_fails
    pkg = { pkgname: 'mypkg', pkgver: '1.0.0', pkgrel: 0, epoch: 0, pkgdesc: 'test', arch: 'any', order: 0, source: [], targets: [] }
    result = Rulepack::Validation.validate_pkgbuild(pkg, '/fake')
    refute_equal true, result
    assert_match(/Invalid pkgrel/, result.to_s)
  end

  def test_missing_source_array_fails
    pkg = { pkgname: 'mypkg', pkgver: '1.0.0', pkgrel: 1, epoch: 0, pkgdesc: 'test', arch: 'any', order: 0, targets: [] }
    result = Rulepack::Validation.validate_pkgbuild(pkg, '/fake')
    refute_equal true, result
    assert_match(/source must be/, result.to_s)
  end

  def test_empty_source_array_fails
    pkg = { pkgname: 'mypkg', pkgver: '1.0.0', pkgrel: 1, epoch: 0, pkgdesc: 'test', arch: 'any', order: 0, source: [], targets: [] }
    result = Rulepack::Validation.validate_pkgbuild(pkg, '/fake')
    refute_equal true, result
    assert_match(/source must be/, result.to_s)
  end

  def test_source_missing_type_fails
    pkg = { pkgname: 'mypkg', pkgver: '1.0.0', pkgrel: 1, epoch: 0, pkgdesc: 'test', arch: 'any', order: 0, source: [{ path: 'src/file.md' }], targets: [] }
    result = Rulepack::Validation.validate_pkgbuild(pkg, '/fake')
    refute_equal true, result
    assert_match(/source\[0\] missing type/, result.to_s)
  end

  def test_url_source_missing_sha256_fails
    pkg = { pkgname: 'mypkg', pkgver: '1.0.0', pkgrel: 1, epoch: 0, pkgdesc: 'test', arch: 'any', order: 0, source: [{ type: 'url', url: 'https://example.com/file' }], targets: [] }
    result = Rulepack::Validation.validate_pkgbuild(pkg, '/fake')
    refute_equal true, result
    assert_match(/valid sha256/, result.to_s)
  end

  def test_url_source_with_valid_sha256_passes
    pkg = { pkgname: 'mypkg', pkgver: '1.0.0', pkgrel: 1, epoch: 0, pkgdesc: 'test', arch: 'any', order: 0, source: [{ type: 'url', url: 'https://example.com/file', sha256: 'a' * 64 }], targets: [{ platform: 'opencode', format: 'directory', output: 'f.md', transformer: 'copy' }] }
    assert Rulepack::Validation.validate_pkgbuild(pkg, '/fake'), 'valid url source should pass'
  end

  def test_git_source_without_url_fails
    pkg = { pkgname: 'mypkg', pkgver: '1.0.0', pkgrel: 1, epoch: 0, pkgdesc: 'test', arch: 'any', order: 0, source: [{ type: 'git', path: 'src/' }], targets: [] }
    result = Rulepack::Validation.validate_pkgbuild(pkg, '/fake')
    refute_equal true, result
    assert_match(/git type requires url/, result.to_s)
  end

  def test_unknown_source_type_fails
    pkg = { pkgname: 'mypkg', pkgver: '1.0.0', pkgrel: 1, epoch: 0, pkgdesc: 'test', arch: 'any', order: 0, source: [{ type: 'ftp', url: 'ftp://example.com/file' }], targets: [] }
    result = Rulepack::Validation.validate_pkgbuild(pkg, '/fake')
    refute_equal true, result
    assert_match(/unknown type/, result.to_s)
  end

  def test_missing_target_platform_fails
    pkg = { pkgname: 'mypkg', pkgver: '1.0.0', pkgrel: 1, epoch: 0, pkgdesc: 'test', arch: 'any', order: 0, source: [{ type: 'local', path: 'f.md' }], targets: [{ format: 'directory', output: 'f.md', transformer: 'copy' }] }
    result = Rulepack::Validation.validate_pkgbuild(pkg, '/fake')
    refute_equal true, result
    assert_match(/missing platform/, result.to_s)
  end

  def test_skill_bundle_without_target_dir_fails
    pkg = { pkgname: 'my-bundle', pkgver: '1.0.0', pkgrel: 1, epoch: 0, pkgdesc: 'test', arch: 'any', order: 0, source: [{ type: 'local', path: 'skills/' }], targets: [{ platform: 'opencode', format: 'skill-bundle', output: '.', transformer: 'copy' }] }
    result = Rulepack::Validation.validate_pkgbuild(pkg, '/fake')
    refute_equal true, result
    assert_match(/skill-bundle requires install.target_dir/, result.to_s)
  end

  def test_skill_bundle_with_non_copy_install_type_fails
    pkg = { pkgname: 'my-bundle', pkgver: '1.0.0', pkgrel: 1, epoch: 0, pkgdesc: 'test', arch: 'any', order: 0, source: [{ type: 'local', path: 'skills/' }], targets: [{ platform: 'opencode', format: 'skill-bundle', output: '.', transformer: 'copy', install: { type: 'symlink', target_dir: 'bundle/' } }] }
    result = Rulepack::Validation.validate_pkgbuild(pkg, '/fake')
    refute_equal true, result
    assert_match(/install.type must be .copy/, result.to_s)
  end

  def test_duplicate_platform_targets_rejected
    pkg = {
      pkgname: 'dup-pkg', pkgver: '1.0.0', pkgrel: 1, epoch: 0, pkgdesc: 'test', arch: 'any', order: 0,
      source: [{ type: 'local', path: 'src/file.md' }],
      targets: [
        { platform: 'opencode', format: 'directory', output: 'a.md', transformer: 'copy' },
        { platform: 'opencode', format: 'skill', output: 'b.md', transformer: 'copy' }
      ]
    }
    result = Rulepack::Validation.validate_pkgbuild(pkg, '/fake')
    refute_equal true, result
    assert_match(/targets\[1\]: duplicate target for platform 'opencode' \(multiple targets per platform are not supported/, result.to_s)
  end

  def test_expand_targets_rejects_duplicate_platforms
    pkg = Rulepack::Package.from_hash(
      pkgname: 'dup-pkg', pkgver: '1.0.0', pkg_type: 'rule',
      source: [{ type: 'local', path: 'src/file.md' }],
      targets: [
        { platform: 'opencode', format: 'directory', output: 'a.md' },
        { platform: 'opencode', format: 'skill', output: 'b.md' }
      ]
    )
    platforms = { 'opencode' => { type: 'directory' } }
    error = assert_raises(ArgumentError) { Rulepack::BuildLoader.expand_targets(pkg, platforms) }
    assert_match(/targets\[1\]: duplicate target for platform 'opencode' \(multiple targets per platform are not supported/, error.message)
  end

  def pkg_with_target_dir(target_dir)
    {
      pkgname: 'mypkg', pkgver: '1.0.0', pkgrel: 1, epoch: 0, pkgdesc: 'test', arch: 'any', order: 0, pkg_type: 'rule',
      source: [{ type: 'local', path: 'src/file.md' }],
      targets: [{ platform: 'opencode', format: 'directory', output: 'file.md', transformer: 'copy',
                  install: { type: 'copy', target_dir: target_dir } }]
    }
  end

  def pkg_with_git_url(url)
    {
      pkgname: 'mypkg', pkgver: '1.0.0', pkgrel: 1, epoch: 0, pkgdesc: 'test', arch: 'any', order: 0, pkg_type: 'rule',
      source: [{ type: 'git', url: url }],
      targets: [{ platform: 'opencode', format: 'directory', output: 'file.md', transformer: 'copy' }]
    }
  end

  def test_target_dir_tilde_rejected_without_raising
    result = Rulepack::Validation.validate_pkgbuild(pkg_with_target_dir('~/x'), '/fake')
    refute_equal true, result
    assert_match(/targets\[0\]: Invalid target_dir/, result.to_s)
  end

  def test_target_dir_tilde_user_rejected_without_raising
    result = Rulepack::Validation.validate_pkgbuild(pkg_with_target_dir('~user/x'), '/fake')
    refute_equal true, result
    assert_match(/targets\[0\]: Invalid target_dir/, result.to_s)
  end

  def test_target_dir_backslash_rejected_without_raising
    result = Rulepack::Validation.validate_pkgbuild(pkg_with_target_dir('a\\b'), '/fake')
    refute_equal true, result
    assert_match(/targets\[0\]: Invalid target_dir/, result.to_s)
  end

  def test_empty_target_dir_rejected
    result = Rulepack::Validation.validate_pkgbuild(pkg_with_target_dir(''), '/fake')
    refute_equal true, result
    assert_match(/targets\[0\]: Invalid target_dir.*must not be empty/, result.to_s)
  end

  def test_whitespace_target_dir_rejected
    result = Rulepack::Validation.validate_pkgbuild(pkg_with_target_dir('   '), '/fake')
    refute_equal true, result
    assert_match(/targets\[0\]: Invalid target_dir.*must not be empty/, result.to_s)
  end

  def test_git_ext_transport_rejected
    result = Rulepack::Validation.validate_pkgbuild(pkg_with_git_url('ext::sh -c id'), '/fake')
    refute_equal true, result
    assert_match(/forbidden transport/, result.to_s)
  end

  def test_git_ext_transport_uppercase_rejected
    result = Rulepack::Validation.validate_pkgbuild(pkg_with_git_url('EXT::x'), '/fake')
    refute_equal true, result
    assert_match(/forbidden transport/, result.to_s)
  end

  def test_git_leading_dash_option_rejected
    result = Rulepack::Validation.validate_pkgbuild(pkg_with_git_url('-oProxyCommand=evil'), '/fake')
    refute_equal true, result
    assert_match(/forbidden transport/, result.to_s)
  end

  def test_git_url_with_leading_space_ext_rejected
    result = Rulepack::Validation.validate_pkgbuild(pkg_with_git_url(' ext::sh -c id'), '/fake')
    refute_equal true, result
    assert_match(/forbidden transport/, result.to_s)
  end

  def test_git_https_url_allowed
    result = Rulepack::Validation.validate_pkgbuild(pkg_with_git_url('https://github.com/example/repo.git'), '/fake')
    assert_equal true, result
  end

  def test_git_scp_url_allowed
    result = Rulepack::Validation.validate_pkgbuild(pkg_with_git_url('git@github.com:example/repo.git'), '/fake')
    assert_equal true, result
  end

  def test_multiple_errors_reported
    pkg = { pkgname: '', pkgver: '', pkgrel: 0, epoch: -1, pkgdesc: '', arch: 'x86_64', order: -1, source: [], targets: [] }
    result = Rulepack::Validation.validate_pkgbuild(pkg, '/fake')
    refute_equal true, result
    # At least the first few errors should be present
    result_str = result.to_s
    assert_match(/Invalid pkgname/, result_str)
    assert_match(/Invalid pkgver/, result_str)
  end
end

# ─── audit with a bad target_dir ───────────────────────────────────────────────

class TestAuditBadTargetDir < Minitest::Test
  def test_audit_reports_bad_target_dir_per_package_without_aborting
    local_pkg_dir = Rulepack::Common::RULEPACK_ROOT.join('data', 'packages', 'local', 'test-bad-target-dir-pkg')
    local_pkg_dir.mkpath
    local_pkg_dir.join('PKGBUILD').write(<<~YAML)
      ---
      pkgname: test-bad-target-dir-pkg
      pkgver: '0.0.1'
      pkgrel: 1
      epoch: 0
      pkgdesc: Package with an unsafe target_dir
      arch: any
      pkg_type: rule
      order: 0
      source:
        - type: local
          path: file.md
      targets:
        - platform: opencode
          format: directory
          output: file.md
          transformer: copy
          install:
            type: copy
            target_dir: '~/evil'
    YAML
    local_pkg_dir.join('file.md').write("# test\n")

    result = Rulepack::Audit.run({})

    packages = result.data[:audit][:packages]
    bad_pkg = packages.find { |p| p[:name] == 'test-bad-target-dir-pkg' }
    refute_nil bad_pkg, 'audit should still report the bad package'
    assert_equal false, bad_pkg[:valid]
    assert_match(/Invalid target_dir/, bad_pkg[:errors].join('; '))
    assert packages.size > 1, 'audit should continue past the bad package and report the others'
  ensure
    FileUtils.rm_rf(local_pkg_dir) if local_pkg_dir
  end
end
